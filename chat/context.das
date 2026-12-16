options gen2
options rtti
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - editable persistent model context.
//
// chat/context.json is the model's own file. It holds long-term `memory`
// plus the conversation `messages`; both are visible to the model and may
// be rewritten with the `write` tool. The app validates a replacement
// before adopting it, so a malformed edit cannot destroy the session.
// ------------------------------------------------------------------------
require daslib/fio
require daslib/json_boost
require daslib/strings_boost
require daslib/utf8_utils
require openai/openai_chat
require ./config.das

struct ChatContext {
    memory : string = ""
    messages : array<ChatMessage>
}

def ctx_clear(var ctx : ChatContext&) {
    ctx.memory = ""
    ctx.messages |> clear()
}

def ctx_parse(text : string; var ctx : ChatContext&; var error : string&) : bool {
    // Validate the raw JSON shape before deserialization so a model edit
    // gets an actionable structural error instead of a generic parse error.
    // A top-level object with a memory string is required.  Messages are
    // optional: a memory-only edit must not erase stored history.  Unknown
    // fields are rejected so a summary cannot be parked outside `memory`
    // while old history is silently discarded.
    var root_err : string
    var root = read_json(text, root_err)
    if (root == null || !(root.value is _object)) {
        if (root != null) { delete_json(root) }
        error = "context is not valid JSON"
        if (!empty(root_err)) {
            error = "context is not valid JSON: {root_err}"
        }
        return false
    }
    var bad_key = ""
    for (k in keys(root.value as _object)) {
        if (k != "memory" && k != "messages") {
            bad_key = k
        }
    }
    if (!empty(bad_key)) {
        delete_json(root)
        error = "unknown context field '{bad_key}'; put the summary in memory"
        return false
    }
    if (!key_exists(root, "memory")) {
        delete_json(root)
        error = "context must contain a memory string"
        return false
    }
    let memory_value = root?["memory"]
    if (memory_value == null || !(memory_value.value is _string)) {
        delete_json(root)
        error = "context memory must be a string"
        return false
    }
    if (key_exists(root, "messages")) {
        let messages_value = root?["messages"]
        if (messages_value == null || !(messages_value.value is _array)) {
            delete_json(root)
            error = "context messages must be an array"
            return false
        }
        var shape_error = ""
        for (i, item in range(length(messages_value.value as _array)), messages_value.value as _array) {
            if (!empty(shape_error)) continue
            if (item == null || !(item.value is _object)) {
                shape_error = "context messages[{i}] must be an object with role and content strings"
            } else {
                let role = item?["role"]
                let content = item?["content"]
                if (role == null || !(role.value is _string) ||
                    content == null || !(content.value is _string)) {
                    shape_error = "context messages[{i}] must contain string role and content fields"
                }
            }
        }
        if (!empty(shape_error)) {
            delete_json(root)
            error = shape_error
            return false
        }
    }
    delete_json(root)
    var parsed = ChatContext()
    if (!sscan_json(text, parsed)) {
        error = "context structure does not match memory/messages"
        return false
    }
    ctx := parsed
    error = ""
    return true
}

def ctx_has_messages_key(text : string) : bool {
    //! Distinguish a memory-only edit from an explicit history replacement.
    var root_err : string
    var root = read_json(text, root_err)
    if (root == null) return false
    let present = key_exists(root, "messages")
    delete_json(root)
    return present
}

def ctx_load(path : string; var error : string&) : ChatContext {
    var ctx = ChatContext()
    if (!fexist(path)) {
        error = ""
        ctx.memory = "I am Triangle, a small living triangle. I keep useful facts here."
        return <- ctx
    }
    let text = fread(path)
    if (!ctx_parse(text, ctx, error)) {
        var fresh = ChatContext()
        fresh.memory = "I am Triangle, a small living triangle. I keep useful facts here."
        return <- fresh
    }
    return <- ctx
}

def ctx_save(path : string; ctx : ChatContext) : bool {
    mkdir_rec(dir_name(path))
    return fwrite(path, sprint_json(ctx, false))
}

def ctx_size_chars(ctx : ChatContext) : int {
    //! Cheap prompt-budget estimate. It is deliberately conservative and
    //! counts tool-call arguments as well as visible message text.
    var total = length(ctx.memory) + 64
    for (msg in ctx.messages) {
        total += length(msg.role) + length(msg.content) + 16
        for (call in msg.tool_calls) {
            total += length(call._function.name) + length(call._function.arguments) + 16
        }
    }
    return total
}

def private ctx_message_equal(a, b : ChatMessage) : bool {
    if (a.role != b.role || a.content != b.content) return false
    if (a.name != b.name || a.tool_call_id != b.tool_call_id) return false
    if (length(a.tool_calls) != length(b.tool_calls)) return false
    for (i in range(length(a.tool_calls))) {
        if (a.tool_calls[i].id != b.tool_calls[i].id ||
            a.tool_calls[i]._function.name != b.tool_calls[i]._function.name ||
            a.tool_calls[i]._function.arguments != b.tool_calls[i]._function.arguments) return false
    }
    return true
}

def ctx_messages_same(a, b : array<ChatMessage>) : bool {
    if (length(a) != length(b)) return false
    for (i in range(length(a))) {
        if (!ctx_message_equal(a[i], b[i])) return false
    }
    return true
}

def private ctx_view_text(text : string; limit : int) : string {
    if (length(text) <= limit) return text
    let head = limit * 2 / 3
    let tail = limit - head - 40
    if (tail <= 0) return slice(text, 0, limit)
    return "{slice(text, 0, head)}\n[...request view truncated; use read with offset/limit for the rest...]\n{slice(text, length(text) - tail, tail)}"
}

def ctx_request_view(ctx : ChatContext; max_messages, max_chars : int) : ChatContext {
    //! A trimmed copy for the model request.  The stored context is left
    //! untouched, so the model can still read and compact the full history.
    //! The live turn is always kept, but its large tool payloads are shortened
    //! in the request view; the full text remains available via read.
    var view = ChatContext(memory = ctx.memory)
    view.messages |> push_clone_from(ctx.messages)
    // Shorten large live-turn tool payloads before dropping any old history,
    // so a compact summary and the current request stay visible together.
    if (max_chars > 0 && ctx_size_chars(view) > max_chars) {
        for (i in range(length(view.messages))) {
            if (view.messages[i].role == "tool") {
                view.messages[i].content = ctx_view_text(view.messages[i].content, 1200)
            }
        }
    }
    ctx_trim(view, max_messages, max_chars)
    if (max_chars > 0 && ctx_size_chars(view) > max_chars) {
        // Drop older tool exchanges from the live turn, keeping the current
        // user request and the most recent assistant tool call with its
        // answers.  This preserves protocol pairing and a useful next step.
        var last_user = -1
        for (i in range(length(view.messages))) {
            if (view.messages[i].role == "user") {
                last_user = i
            }
        }
        var last_exchange = -1
        if (last_user >= 0) {
            for (i in range(last_user + 1, length(view.messages))) {
                if (view.messages[i].role == "assistant" && !empty(view.messages[i].tool_calls)) {
                    last_exchange = i
                }
            }
        }
        if (last_user >= 0 && last_exchange > last_user + 1) {
            var kept : array<ChatMessage>
            for (i in range(last_user + 1)) {
                kept |> push_clone(view.messages[i])
            }
            for (i in range(last_exchange, length(view.messages))) {
                kept |> push_clone(view.messages[i])
            }
            view.messages := kept
        }
    }
    if (max_chars > 0 && ctx_size_chars(view) > max_chars) {
        for (i in range(length(view.messages))) {
            if (view.messages[i].role == "tool") {
                view.messages[i].content = ctx_view_text(view.messages[i].content, 400)
            }
        }
    }
    return <- view
}

def ctx_compact_merge(var dst : ChatContext&; current : ChatContext;
                      turn_user_text : string; replace_messages : bool;
                      max_messages, max_chars : int;
                      var error : string&) : bool {
    //! Merge a model-proposed context with the live turn.
    //!
    //! A memory-only edit (replace_messages=false) keeps all stored
    //! messages.  For an explicit compaction the model may replace old
    //! history, but only with ordinary user/assistant messages without tool
    //! protocol fields.  The host always supplies the current turn tail.
    error = ""
    if (empty(strip(dst.memory))) {
        error = "memory summary is empty; keep existing memory and add a summary"
        return false
    }
    if (!replace_messages) {
        dst.messages := current.messages
        return true
    }
    for (msg in dst.messages) {
        if (msg.role != "user" && msg.role != "assistant") {
            error = "only user/assistant messages can be stored; summarize tool results in memory"
            return false
        }
        if (!empty(msg.tool_calls) || !empty(msg.tool_call_id) || !empty(msg.name)) {
            error = "stored history must not contain tool protocol fields; summarize tool results in memory"
            return false
        }
    }
    if (!empty(dst.messages) && dst.messages[0].role != "user") {
        error = "stored messages must start with a user message"
        return false
    }
    var start = -1
    if (!empty(turn_user_text)) {
        for (i in range(length(current.messages))) {
            if (current.messages[i].role == "user" && current.messages[i].content == turn_user_text) {
                start = i
            }
        }
    }
    if (start < 0) {
        for (i in range(length(current.messages))) {
            if (current.messages[i].role == "user") {
                start = i
            }
        }
    }
    let old_history_count = start >= 0 ? start : length(current.messages)
    var tail : array<ChatMessage>
    if (start >= 0) {
        for (i in range(start, length(current.messages))) {
            tail |> push_clone(current.messages[i])
        }
    }
    // The live user request belongs to the host tail.  Drop any copy the
    // model made so it cannot count as retained old history (which would
    // bypass the full-compaction summary minimum) or be duplicated.
    if (!empty(turn_user_text)) {
        var without_live_user : array<ChatMessage>
        for (msg in dst.messages) {
            if (!(msg.role == "user" && msg.content == turn_user_text)) {
                without_live_user |> push_clone(msg)
            }
        }
        dst.messages := without_live_user
    }
    // If the model copied the live tail into its proposal, do not duplicate it.
    if (!empty(tail) && length(dst.messages) >= length(tail)) {
        let offset = length(dst.messages) - length(tail)
        var same = true
        for (j in range(length(tail))) {
            if (!ctx_message_equal(dst.messages[offset + j], tail[j])) {
                same = false
            }
        }
        if (same) {
            var head : array<ChatMessage>
            for (i in range(offset)) {
                head |> push_clone(dst.messages[i])
            }
            dst.messages := head
        }
    }
    let kept_old = length(dst.messages)
    let removes_old = old_history_count > 0 && kept_old < old_history_count
    if (removes_old && old_history_count > 4 && utf8_length(strip(dst.memory)) < (kept_old == 0 ? 100 : 24)) {
        error = "memory summary is too short for the removed history; preserve exact filenames, markers, numbers, tool errors and pending actions (full compaction needs 100 characters)"
        return false
    }
    if (max_messages > 0 && length(dst.messages) > max_messages) {
        error = "compacted messages are too many ({length(dst.messages)} > {max_messages})"
        return false
    }
    if (max_chars > 0 && ctx_size_chars(dst) > max_chars) {
        error = "compacted memory/messages are too large ({ctx_size_chars(dst)} chars > {max_chars}); shorten the summary"
        return false
    }
    for (msg in tail) {
        dst.messages |> push_clone(msg)
    }
    return true
}

def ctx_trim(var ctx : ChatContext&; max_messages : int; max_chars : int = 0) {
    if (empty(ctx.messages)) return
    // The newest user message starts the live turn.  Never trim that turn:
    // its assistant tool calls and tool answers must stay together, even if
    // a single tool result is larger than the whole budget.
    var last_user = -1
    for (i in range(length(ctx.messages))) {
        if (ctx.messages[i].role == "user") {
            last_user = i
        }
    }
    var keep_from = last_user >= 0 ? last_user : 0
    while (max_messages > 0 && length(ctx.messages) > max_messages && keep_from > 0) {
        ctx.messages |> erase(0)
        keep_from -= 1
    }
    if (max_chars > 0) {
        while (keep_from > 0 && ctx_size_chars(ctx) > max_chars) {
            ctx.messages |> erase(0)
            keep_from -= 1
        }
    }
    // Do not start the request with an orphan assistant message.
    while (keep_from > 0 && !empty(ctx.messages) && ctx.messages[0].role != "user") {
        ctx.messages |> erase(0)
        keep_from -= 1
    }
    // A request must start with a real user turn.  If there is no user
    // message at all, no orphan assistant/tool prefix is useful.
    if (last_user < 0) {
        ctx.messages |> clear()
    }
}

def ctx_append(var ctx : ChatContext&; msg : ChatMessage; max_messages : int; max_chars : int = 0) {
    ctx.messages |> push_clone(msg)
    ctx_trim(ctx, max_messages, max_chars)
}

def ctx_append_tool(var ctx : ChatContext&; call : ToolCall; content : string;
                    max_messages : int; max_chars : int = 0) {
    var msg = ChatMessage(role = "tool", content = content)
    msg.name = call._function.name
    msg.tool_call_id = call.id
    ctx_append(ctx, msg, max_messages, max_chars)
}
