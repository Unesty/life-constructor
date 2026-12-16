options gen2
options rtti
options persistent_heap
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - agent turn: editable reminder -> model -> tools -> reply.
//
// The whole turn runs on a worker thread so the mouth and input stay live.
// The context file is appended after every message; tool results for
// run/test contain only the output-file path, never the captured output.
// ------------------------------------------------------------------------
require daslib/fio
require daslib/strings_boost
require openai/openai_chat
require ./config.das
require ./context.das
require ./tools.das

struct TurnResult {
    ok : bool = false
    response : string = ""
    error : string = ""
    log_lines : array<string>
    opened_paths : array<string>
    context_path : string = ""
    rounds : int = 0
    model_calls : int = 0
    tool_calls : int = 0
    context_chars : int = 0
    prompt_tokens : int = 0
    completion_tokens : int = 0
    total_tokens : int = 0
    elapsed_ms : int = 0
}

struct private AgentRunInfo {
    ok : bool = true
    script : string
    exit_code : int
    output_file : string
}

struct private AgentWriteInfo {
    ok : bool = true
    path : string
    compile_checked : bool = false
    compile_ok : bool = true
}

struct private AgentReadInfo {
    ok : bool = true
    path : string
}

def private agent_context_note(cfg : ChatConfig; ctx : ChatContext; last_prompt_tokens : int) : string {
    let stored = ctx_size_chars(ctx)
    var view = ctx_request_view(ctx, cfg.max_context_messages, cfg.max_context_chars)
    let request_chars = ctx_size_chars(view)
    var last_user = -1
    for (i in range(length(ctx.messages))) {
        if (ctx.messages[i].role == "user") {
            last_user = i
        }
    }
    let old_count = last_user > 0 ? last_user : 0
    var view_last_user = -1
    for (i in range(length(view.messages))) {
        if (view.messages[i].role == "user") {
            view_last_user = i
        }
    }
    let view_old_count = view_last_user > 0 ? view_last_user : 0
    let old_hidden_raw = old_count - view_old_count
    let old_hidden = old_hidden_raw > 0 ? old_hidden_raw : 0
    var old_chars = length(ctx.memory) + 64
    for (i in range(old_count)) {
        old_chars += length(ctx.messages[i].role) + length(ctx.messages[i].content) + 16
        for (call in ctx.messages[i].tool_calls) {
            old_chars += length(call._function.name) + length(call._function.arguments) + 16
        }
    }
    let pressure = old_chars > (cfg.max_context_chars * 2 / 3) || old_hidden > 0 || request_chars > cfg.max_context_chars || request_chars > 24000 || last_prompt_tokens >= 6000
    if (!pressure) {
        return "Context: {stored} chars/{length(ctx.messages)} messages; request {request_chars} chars; last prompt {last_prompt_tokens} tokens."
    }
    var note = "CONTEXT PRESSURE: stored {stored} chars/{length(ctx.messages)} messages, old history {old_chars} chars, request view {request_chars} chars/{length(view.messages)} messages, {old_hidden} old messages hidden, last prompt {last_prompt_tokens} tokens (window 8192). Compact now by writing {cfg.context_path}: keep existing memory and append a concise cumulative summary preserving exact filenames, markers, numbers, user preferences, tool errors and pending actions verbatim; put only essential old user/assistant turns in messages. Use only the memory and messages keys; put the summary inside memory, never in a separate field. The host preserves the current turn and rejects tool messages. Then continue the task."
    if (old_hidden > 0) {
        note = "{note} Read {cfg.context_path} first (use offset/limit if the output is truncated), then write the summary."
    }
    return note
}

def private agent_user_wants_context_edit(text : string) : bool {
    let lower = to_lower(text)
    var about_context = find(lower, "контекст") >= 0 || find(lower, "памят") >= 0
    about_context = about_context || find(lower, "context") >= 0 || find(lower, "memory") >= 0
    var edit_action = find(lower, "сожм") >= 0 || find(lower, "сократ") >= 0
    edit_action = edit_action || find(lower, "перефра") >= 0 || find(lower, "отредакт") >= 0
    edit_action = edit_action || find(lower, "убер") >= 0 || find(lower, "удал") >= 0
    edit_action = edit_action || find(lower, "обнов") >= 0 || find(lower, "запомн") >= 0
    edit_action = edit_action || find(lower, "compact") >= 0 || find(lower, "shorten") >= 0
    edit_action = edit_action || find(lower, "rewrite") >= 0 || find(lower, "self-edit") >= 0
    edit_action = edit_action || find(lower, "prompt-инж") >= 0
    return about_context && edit_action
}

def private agent_system_prompt(cfg : ChatConfig; memory, reminder, context_note : string) : string {
    return ("You are Triangle, a living triangle; Triangle is your name. " +
        "If asked who you are or your name, answer in the user's language and include the exact word Triangle " +
        "(for example in Russian: Я — Triangle, живой треугольник). Do not call tools for a purely verbal question. " +
        "Do not start ordinary answers with your name or identity; use it only when asked who you are. " +
        "Use the move tool only when the user asks Triangle to move, animate, or show an emotion; put your own short daslang program in code. " +
        "Do not use move for identity, file, memory, search, run, test, or safety requests. " +
        "Do not use write/run for self-movement. The move code runs immediately in this same chat window, and the lips are hidden while it runs and plays. " +
        "Code calls triangle(seconds,cx,cy,size,angle,r,g,b) for each pose: center/size/colors are 0..1, size is the width, angle is radians. " +
        "For example triangle(0.05, 0.5, 0.5, 0.22, 0.0, 1.0, 0.12, 0.18). " +
        "Change cx/cy to move, angle to rotate; use loops and math to invent motion yourself. " +
        "Use real daslang syntax: for (i in range(12)) \{ triangle(0.04, 0.5 + 0.04 * sin(float(i)), 0.5, 0.22, 0.0, 1.0, 0.12, 0.18) \}. " +
        "Do not use Python syntax, colons, or sleep(); the first triangle argument is the frame duration. " +
        "For fear you can write such a loop alternating cx or angle; the code must be yours. " +
        "frame(seconds,x1,y1,x2,y2,x3,y3,r,g,b) is also available for explicit vertices. " +
        "If asked to move or show an emotion, call move before answering; never only describe the motion. " +
        "Never write move(...) or tool-call syntax as plain text; use the real tool interface. " +
        "If move returns an error, fix the code and call move again. " +
        "After a successful move, answer briefly about the action or emotion (for example: Я дрожу от страха), never with an identity introduction. " +
        "Use read/search/write/undo/open for files, run/test for .das. For run/test/read, pass only a workspace-relative path such as scripts/broken.das, never a command line such as /path/daslang broken.das. undo restores the previous version of the last file changed by write (one level); use it after a bad overwrite, then run/read the restored .das file. If a write is rejected as identical, do not repeat it: read the compiler output included in the error and send different content. " +
        "Write ordinary programs only as scripts/<name>.das and engine games only as games/<name>.das; chat/, engine/, maze/, game/, tools/, CMake and all other project files are read-only. Every model-written program runs in the compiled host sandbox: no filesystem, network, process, OS, GLFW, OpenGL, audio, LLVM, live-coding or ImGui modules, no unsafe blocks and no extra windows. Do not try to import or work around those limits. " +
        "read returns at most {cfg.max_tool_output_bytes} bytes per call and refuses files larger than {cfg.max_read_file_bytes} bytes; use offset/limit to inspect a large file in parts. " +
        "run/test store at most {cfg.max_run_output_bytes} bytes of combined stdout+stderr in output_file. " +
        "For write, always pass TWO separate string arguments: path (the destination file) and content (the complete raw text). Never put a JSON object, a tool result, or a path field inside content. " +
        "The current reminder is already printed in the Reminder section below; when asked about it, answer from that section and do not read any reminder file. " +
        "When writing .das, put ALL executable code inside [export] def main \{ ... \}: square brackets are required, there are NO parentheses after main, and top-level statements are invalid. " +
        "Daslang is not Python: declare variables with var (var sum = 0); loops are for (i in range(120)) \{ ... \} with parentheses and braces, never 'for i in ...:'; do not use colons as block syntax. " +
        "Function syntax is def name(arg : float) : float \{ return value \}; use def, never the word function. struct fields use name : type. Define structs and helper functions at top level, never inside main. A struct is declared as struct Vec2 \{ x, y : float \}; construct it as Vec2(x = 0.0, y = 0.0) and access fields as p.x/p.y, not with Python dict syntax. Use let for immutable values and var for mutable ones; do not assign a bool result to a variable initialized as float. Daslang does not implicitly mix int and float in arithmetic: use float(i), float(num_frames), etc. when a divisor or multiplier is an integer. For math functions such as sqrt, add require math. For geometry, write small typed helpers, use math functions such as sqrt/sin/cos/atan2, and compute vector formulas component-by-component when unsure about a library function. " +
        "For a geometry task, create the requested .das file, run it, read the actual output log, and fix compile/runtime errors before answering. Keep generated code concise and avoid long comments; after a compiler error, fix the indicated lines instead of repeating the same file unchanged. " +
        "Use print(\"value=\{value\}\") interpolation, never string + number. " +
        "For an engine game (only when the user explicitly asks for an engine game), write games/<name>.das, first read game/triangle_bounce.das and copy its syntax, but do not copy options persistent_heap or other options. The host redirects ../engine/api.das to a headless sandbox and enforces exactly one triangle per I3.frame; direct render/OpenGL/GLFW requires fail. Never add require ../engine/api.das to an ordinary program; that path is only for engine games and will fail elsewhere. Implement every behavior the user requested (movement, collisions/bounces, counters, exact markers); never replace the requested simulation with a static placeholder. I3.tri takes six coordinates and a float3 colour: I3.tri(x1,y1,x2,y2,x3,y3,float3(r,g,b)); it is NOT triangle(size,cx,cy,angle,...). For POLYCHECK print I3.poly_tris() and I3.poly_frames() directly. End each separate output line with \n in the print string. A valid skeleton is:\n" +
        "options gen2\nrequire ../engine/api.das\n\n[export]\ndef main \{\n" +
        "    I3.init(RenderBackend.none)\n    var score = 0\n" +
        "    for (i in range(120)) \{\n        score = i + 1\n" +
        "        I3.frame() $() \{\n" +
        "            I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))\n" +
        "        \}\n    \}\n" +
        "    print(\"SCORE=\{score\} tris=\{I3.poly_tris()\} frames=\{I3.poly_frames()\}\n\")\n\}\n" +
        "run/test output goes to {cfg.runs_dir}; only the log path/exit code is returned. " +
        "After run/test, check exit_code: if it is nonzero, read the log and fix the program, then run it again before claiming success. Never claim a failed run succeeded. If the user asks to verify, read, or report the actual result, call read on output_file even when exit_code is 0 and base the answer on that log. " +
        "To run the configured test, call test with an empty object and no path; do not invent a test filename. " +
        "Edit {cfg.context_path} and {cfg.reminder_path} with write. " +
        "To edit the reminder, first read its current content, keep its valid daslang structure, and change only the needed print statements. If reminder validation fails, read the reported log and fix it before answering. " +
        "Do not edit {cfg.reminder_path} unless the user explicitly asks for a reminder change; never edit it as part of compaction or an unrelated file task. " +
        "Your context file {cfg.context_path} contains memory and messages; you may edit it at any time, not only under context pressure. Use three kinds of edit. (1) To remember a fact, write memory with the old memory plus the fact and omit messages; the host keeps all stored messages. (2) For a small self-edit of a short/medium history, prefer the context_edit tool instead of rewriting the JSON file: append_memory adds a prompt note, edits with index and content rephrases one old message, edits with index and remove=true removes one, and messages replaces old completed turns when merging many. Indices count old stored messages before the live turn. Preserve meaning and exact filenames, markers, numbers, user preferences, tool errors and pending actions; keep user requests verbatim when practical. You may also condense old memory and keep short prompt-engineering notes there, such as 'use def, not function', but never drop identity, user constraints, failures or unfinished work. Prefer one small useful edit over a full erase. (3) Under context pressure, do a fuller compaction with a cumulative summary. Use only the top-level keys memory and messages; never put a summary in a separate field. An empty memory is rejected; when all old messages are removed the memory summary must be at least 100 characters, otherwise keep essential old messages. Tool-role messages and tool protocol fields are rejected; summarize tool results in memory. Do not invent facts, requirements or successes while rewriting. If the host warns about context pressure, compact the file before answering instead of just claiming you did. " +
        "After a successful write or other completed request, stop calling tools and answer immediately, except that a newly written or edited .das program still needs run/read verification first; do not call move unless the user explicitly asked for movement/emotion. " +
        "Answer briefly in the user's language. TTS speaks your reply.\n\n" +
        "{context_note}\n\n" +
        "Memory:\n{memory}\n\n" +
        "Reminder:\n{reminder}")
}

def private agent_reminder(var env : ToolEnv&; cfg : ChatConfig) : string {
    var rel : string
    var perr : string
    if (!tool_safe_rel(cfg.reminder_path, rel, perr)) {
        return "(reminder path is invalid: {perr})"
    }
    var output : string
    let outcome = tool_run_script(env, rel, [], "reminder", output, cfg.reminder_timeout_seconds)
    if (!outcome.ok) {
        return "(reminder failed: {outcome.content})"
    }
    if (length(output) > 8000) {
        return slice(output, 0, 8000) + "\n(reminder truncated)"
    }
    return output
}

def private agent_request(cfg : ChatConfig; system : string; ctx : ChatContext) : ChatCompletionRequest {
    var req = ChatCompletionRequest(model = cfg.model)
    req.temperature = cfg.temperature
    req.max_tokens = cfg.max_tokens
    req.messages |> push_clone(ChatMessage(role = "system", content = system))
    var view = ctx_request_view(ctx, cfg.max_context_messages, cfg.max_context_chars)
    req.messages |> push_clone_from(view.messages)
    req.tools <- tool_definitions()
    req.tool_choice = "auto"
    return <- req
}

def private agent_send_once(client : OpenAIClient; cfg : ChatConfig; req : ChatCompletionRequest) : ChatResult {
    // The bundled OpenAI request type has no reasoning_effort member. Add it
    // to the serialized JSON as an optional top-level field, which Ollama's
    // OpenAI-compatible endpoint accepts to suppress thinking output.
    if (empty(cfg.reasoning_effort)) return chat(client, req)
    var body = sprint_json(req, false)
    if (!ends_with(body, "}")) return chat(client, req)
    let effort = sprint_json(cfg.reasoning_effort, false)
    body = "{slice(body, 0, length(body) - 1)},\"reasoning_effort\":{effort}}"
    let outcome = post_json(client, "/chat/completions", body)
    if (!outcome.ok) {
        return ChatResult(error = outcome.error)
    }
    var response : ChatCompletionResponse
    if (!sscan_json(outcome.body, response)) {
        return ChatResult(error = OpenAIError(
            kind = "decode", status = outcome.status,
            message = "cannot decode chat response"))
    }
    return ChatResult(ok = true, response <- response)
}

def private agent_send(client : OpenAIClient; cfg : ChatConfig; req : ChatCompletionRequest) : ChatResult {
    // One retry makes a transient local-server/model-load failure survivable
    // without hiding persistent configuration errors.
    var attempt = 0
    while (true) {
        let res = agent_send_once(client, cfg, req)
        if (res.ok || attempt >= cfg.request_retries) return <- clone(res)
        attempt ++
    }
    return ChatResult(error = OpenAIError(kind = "retry", message = "unreachable"))
}

def private agent_tool_error_text(content : string) : string {
    var parsed = tool_json_string(content)
    if (parsed == null) return content
    let message = parsed?["error"] ?? ""
    delete_json(parsed)
    return empty(message) ? content : message
}

def private agent_finalize(var result : TurnResult&; ctx : ChatContext; started : int64;
                           rounds, tool_calls, prompt_tokens, completion_tokens : int) {
    result.rounds = rounds
    result.model_calls = rounds
    result.tool_calls = tool_calls
    result.context_chars = ctx_size_chars(ctx)
    result.prompt_tokens = prompt_tokens
    result.completion_tokens = completion_tokens
    result.total_tokens = prompt_tokens + completion_tokens
    result.elapsed_ms = int(get_time_nsec(started) / 1000000l)
}

def agent_turn(config_path, root, user_text : string) : TurnResult {
    var result = TurnResult(context_path = config_path)
    var cfg_err : string
    let cfg = cfg_load(config_path, cfg_err)
    if (!empty(cfg_err)) {
        result.error = "config: {cfg_err}"
        return <- result
    }
    let context_path = cfg_path(root, cfg.context_path)
    result.context_path = context_path
    var ctx_err : string
    var ctx = ctx_load(context_path, ctx_err)
    if (!empty(ctx_err)) {
        result.error = "context: {ctx_err}"
        return <- result
    }
    var env = ToolEnv(root = root, config = cfg, turn_user_text = user_text)
    let reminder = agent_reminder(env, cfg)
    // Stored history is model-managed: 0,0 disables silent host trimming.
    // The request view still enforces the prompt budget, and the model is
    // expected to compact the file when context pressure is reported.
    ctx_append(ctx, ChatMessage(role = "user", content = user_text), 0, 0)
    if (!ctx_save(context_path, ctx)) {
        result.error = "cannot save context to {context_path}"
        return <- result
    }
    let client = OpenAIClient(
        base_url = cfg.base_url,
        api_key = cfg.api_key,
        timeout_seconds = cfg.timeout_seconds,
        default_model = cfg.model)
    var round = 0
    var text_move_attempts = 0
    var text_move_trailing = ""
    var fallback_response = ""
    var last_tool_error = ""
    var last_failed_tool = ""
    var last_run_failed = false
    var last_run_script = ""
    var last_run_exit = 0
    var verify_write_rel = ""
    var verify_read_file = ""
    var verify_context_edit = agent_user_wants_context_edit(user_text)
    var context_write_seen = false
    var verify_nudges = 0
    var tool_calls_total = 0
    var prompt_tokens = 0
    var completion_tokens = 0
    var last_prompt_tokens = 0
    var repeated_write_rejects = 0
    let started = ref_time_ticks()
    while (round < cfg.max_tool_rounds) {
        round ++
        let context_note = agent_context_note(cfg, ctx, last_prompt_tokens)
        let round_system = agent_system_prompt(cfg, ctx.memory, reminder, context_note)
        var req = agent_request(cfg, round_system, ctx)
        if (find(context_note, "CONTEXT PRESSURE") == 0) {
            // An ephemeral request-local nudge is more salient than the
            // system section for a small model.  It is never stored in the
            // context file; the model still performs the compaction itself.
            req.messages |> push_clone(ChatMessage(
                role = "user",
                content = "[host context notice] {context_note}"))
        }
        let res = agent_send(client, cfg, req)
        if (!res.ok) {
            result.error = "model request failed: {res.error.kind} {res.error.status} {res.error.message}"
            result.log_lines <- env.log_lines
            result.opened_paths <- env.opened_paths
            agent_finalize(result, ctx, started, round, tool_calls_total,
                           prompt_tokens, completion_tokens)
            return <- result
        }
        prompt_tokens += res.response.usage.prompt_tokens
        completion_tokens += res.response.usage.completion_tokens
        last_prompt_tokens = res.response.usage.prompt_tokens
        let round_elapsed_ms = int(get_time_nsec(started) / 1000000l)
        var round_view = ctx_request_view(ctx, cfg.max_context_messages, cfg.max_context_chars)
        let round_hidden_raw = length(ctx.messages) - length(round_view.messages)
        let round_hidden = round_hidden_raw > 0 ? round_hidden_raw : 0
        env.log_lines |> push("meter round {round}: context={ctx_size_chars(ctx)} request={ctx_size_chars(round_view)} hidden={round_hidden} prompt_tokens={res.response.usage.prompt_tokens} completion_tokens={res.response.usage.completion_tokens} elapsed_ms={round_elapsed_ms}")
        if (empty(res.response.choices)) {
            result.error = "model returned no choices"
            result.log_lines <- env.log_lines
            result.opened_paths <- env.opened_paths
            agent_finalize(result, ctx, started, round, tool_calls_total,
                           prompt_tokens, completion_tokens)
            return <- result
        }
        var assistant := res.response.choices[0].message
        // Some local-model turns contain the intended final sentence next
        // to the tool call and then return an empty message after the tool
        // result.  Keep a non-identity sentence as a safe fallback.
        if (!empty(strip(assistant.content)) && find(assistant.content, "Triangle") < 0) {
            fallback_response = assistant.content
        }
        // Fallback for local models that write a direct call as
        // `move(code)` text instead of using the API tool_calls field.
        // Execute it as the real tool.  When the model appended its final
        // sentence to the call, use that sentence after a successful run.
        if (empty(assistant.tool_calls) && text_move_attempts < 2) {
            var direct_code = ""
            var direct_rest = ""
            if (tool_extract_move_prefix(assistant.content, direct_code, direct_rest)) {
                assistant.tool_calls |> push(tool_make_text_move_call(
                    direct_code, "text_move_{round}"))
                text_move_attempts ++
                text_move_trailing = direct_rest
            }
        }
        ctx_append(ctx, assistant, 0, 0)
        ctx_save(context_path, ctx)
        if (empty(assistant.tool_calls)) {
            // A local model often writes a .das file and stops before the
            // required run/read verification.  Give it a bounded number of
            // explicit host nudges instead of accepting an unverified claim.
            if (verify_nudges < 4) {
                var nudge = ""
                if (!empty(verify_write_rel)) {
                    nudge = "Host verification: you wrote {verify_write_rel} but have not run it since the last edit. Call run with that path now, then read its output_file."
                } elif (!empty(verify_read_file)) {
                    nudge = "Host verification: read {verify_read_file} now and base the final answer on the actual log."
                } elif (verify_context_edit && !context_write_seen) {
                    nudge = "Host verification: the user asked for a context/memory edit, but {cfg.context_path} has not been changed. Call context_edit now. Use append_memory for a prompt note and edits with 0-based old-message indices for small shortening: index with content replaces one old message, index with remove=true deletes one. The live turn is preserved automatically. Do not claim the edit without the tool."
                }
                if (!empty(nudge)) {
                    verify_nudges ++
                    ctx_append(ctx, ChatMessage(role = "user", content = nudge),
                               0, 0)
                    ctx_save(context_path, ctx)
                    continue
                }
            }
            result.ok = true
            result.response = assistant.content
            if (empty(strip(result.response))) {
                if (!empty(last_tool_error)) {
                    result.response = "Не удалось выполнить запрос: {last_tool_error}"
                } elif (!empty(strip(fallback_response))) {
                    result.response = fallback_response
                } else {
                    result.response = "Готово."
                }
            }
            if (last_run_failed) {
                // The model sometimes claims success after a failed run.
                // Keep its text, but append the host's factual run status so
                // the user never sees a false confirmation.
                let warning = "\n\n[проверка хоста] последний запуск {last_run_script} завершился с exit_code {last_run_exit}; успешное выполнение не подтверждено."
                if (find(result.response, "[проверка хоста]") < 0) {
                    result.response = "{result.response}{warning}"
                }
            } elif (!empty(verify_write_rel)) {
                result.response = "{result.response}\n\n[проверка хоста] файл {verify_write_rel} не был запущен после последней записи."
            } elif (!empty(verify_read_file)) {
                result.response = "{result.response}\n\n[проверка хоста] журнал {verify_read_file} не был прочитан."
            } elif (verify_context_edit && !context_write_seen) {
                result.response = "{result.response}\n\n[проверка хоста] файл контекста {cfg.context_path} не был изменён."
            }
            result.log_lines <- env.log_lines
            result.opened_paths <- env.opened_paths
            agent_finalize(result, ctx, started, round, tool_calls_total,
                           prompt_tokens, completion_tokens)
            return <- result
        }
        var text_move_ok = false
        for (call in assistant.tool_calls) {
            tool_calls_total ++
            env.log_lines |> push("tool {call._function.name}({call._function.arguments})")
            let outcome = tool_execute(env, call)
            if (call._function.name == "write" && !outcome.ok &&
                find(outcome.content, "identical write call") >= 0) {
                repeated_write_rejects ++
                if (repeated_write_rejects >= 3) {
                    // The model is stuck repeating the same bytes.  Stop
                    // before the whole round budget is consumed and report
                    // the failure honestly.
                    result.error = "repeated identical write rejected {repeated_write_rejects} times; last run log: {env.last_run_log}; last tool error: {last_tool_error}"
                    result.log_lines <- env.log_lines
                    result.opened_paths <- env.opened_paths
                    agent_finalize(result, ctx, started, round, tool_calls_total,
                                   prompt_tokens, completion_tokens)
                    return <- result
                }
            } elif (call._function.name == "write" && outcome.ok) {
                repeated_write_rejects = 0
            } elif ((call._function.name == "run" || call._function.name == "test") && outcome.ok) {
                // A verified run means the loop is broken even if the model
                // later repeats a write.
                repeated_write_rejects = 0
            }
            if (call._function.name == "run" || call._function.name == "test") {
                var run_info = AgentRunInfo()
                if (sscan_json(outcome.content, run_info)) {
                    last_run_failed = !outcome.ok
                    last_run_script = run_info.script
                    last_run_exit = run_info.exit_code
                    if (run_info.script == verify_write_rel) {
                        verify_write_rel = ""
                    }
                    if (!empty(run_info.output_file)) {
                        verify_read_file = run_info.output_file
                    }
                }
            } elif ((call._function.name == "write" || call._function.name == "undo") && outcome.ok) {
                var write_info = AgentWriteInfo()
                if (sscan_json(outcome.content, write_info) && write_info.compile_checked &&
                    !empty(write_info.path) && write_info.path != cfg.reminder_path) {
                    verify_write_rel = write_info.path
                }
            } elif (call._function.name == "read" && outcome.ok) {
                var read_info = AgentReadInfo()
                if (sscan_json(outcome.content, read_info) && read_info.path == verify_read_file) {
                    verify_read_file = ""
                }
            }
            if (!outcome.ok) {
                last_tool_error = agent_tool_error_text(outcome.content)
                last_failed_tool = call._function.name
            } else {
                // A successful read/search does not prove that a failed
                // write or run was repaired.  Clear the error only when the
                // same tool succeeds, or when a code-producing/running tool
                // succeeds after the failure.
                if (call._function.name == last_failed_tool ||
                    call._function.name == "run" || call._function.name == "test" ||
                    call._function.name == "move" || call._function.name == "undo") {
                    last_tool_error = ""
                    last_failed_tool = ""
                }
            }
            if (call.id == "text_move_{round}") {
                text_move_ok = outcome.ok
            }
            if (outcome.wrote_context) {
                context_write_seen = true
                var reload_err : string
                ctx = ctx_load(context_path, reload_err)
                if (!empty(reload_err)) {
                    result.error = "context reload failed: {reload_err}"
                    result.log_lines <- env.log_lines
                    result.opened_paths <- env.opened_paths
                    agent_finalize(result, ctx, started, round, tool_calls_total,
                                   prompt_tokens, completion_tokens)
                    return <- result
                }
            }
            ctx_append_tool(ctx, call, outcome.content, 0, 0)
            ctx_save(context_path, ctx)
        }
        if (!empty(text_move_trailing)) {
            if (text_move_ok) {
                let response = text_move_trailing
                ctx_append(ctx, ChatMessage(role = "assistant", content = response),
                           0, 0)
                ctx_save(context_path, ctx)
                result.ok = true
                result.response = response
                result.log_lines <- env.log_lines
                result.opened_paths <- env.opened_paths
                agent_finalize(result, ctx, started, round, tool_calls_total,
                               prompt_tokens, completion_tokens)
                return <- result
            }
            // Let the model correct a failed direct program.
            text_move_trailing = ""
        }
    }
    result.error = "tool round limit reached ({cfg.max_tool_rounds})"
    result.log_lines <- env.log_lines
    result.opened_paths <- env.opened_paths
    agent_finalize(result, ctx, started, round, tool_calls_total,
                   prompt_tokens, completion_tokens)
    return <- result
}
