options gen2
options rtti
options persistent_heap
options indenting = 4
// Deterministic, offline self-test for the AI chat logic. It never calls
// Ollama and never opens a window, so CTest can run it on a headless host.
require daslib/fio
require math
require daslib/json_boost
require daslib/strings_boost
require daslib/utf8_utils
require openai/openai_chat
require ./config.das
require ./models.das
require ./context.das
require ./mouth.das
require ./self_program.das
require ./tts.das
require ./tools.das
require ./agent.das

var chat_st_failures = 0

def private chat_check(ok : bool; name : string) {
    if (ok) {
        print("CHAT OK {name}\n")
    } else {
        chat_st_failures ++
        print("CHAT FAIL {name}\n")
    }
}

def private chat_cleanup(path : string) {
    if (fexist(path)) {
        rmdir_rec_result(path)
    }
}

def private chat_test_models {
    chat_check(models_ollama_root("http://127.0.0.1:11434/v1") == "http://127.0.0.1:11434",
               "ollama root strips /v1")
    var err : string
    var tags <- models_parse_ollama("\{\"models\":[\{\"name\":\"nemotron-3.5-bolt:e2b\",\"model\":\"nemotron-3.5-bolt:e2b\"\}]\}", err)
    chat_check(empty(err) && length(tags) == 1 && tags[0] == "nemotron-3.5-bolt:e2b",
               "ollama model tag parsed exactly")
    chat_check(models_has(tags, "nemotron-3.5-bolt:e2b"), "configured model tag found")
    chat_check(!models_has(tags, "nemotron-3.5-bolt"), "partial model name is not a tag")
    var tags_bad : array<string>
    tags_bad <- models_parse_ollama("not json", err)
    let has_model_error = length(err) > 0
    chat_check(has_model_error, "bad model list reports error")
    let model_list_empty = length(tags_bad) == 0
    chat_check(model_list_empty, "bad model list is empty")
}

def private chat_test_mouth {
    chat_check(mouth_load_obj("chat/lips.obj"), "supplied lips.obj loads")
    chat_check(mouth_model_from_file(), "mouth uses the supplied OBJ")
    var tris <- mouth_build(1280.0, 800.0, 0.6)
    chat_check(length(tris) == 4, "mouth has exactly 4 triangles")
    if (length(tris) == 4) {
        let s0 = mouth_cross(tris[0].a, tris[0].b, tris[0].c)
        let s1 = mouth_cross(tris[1].a, tris[1].b, tris[1].c)
        let s2 = mouth_cross(tris[2].a, tris[2].b, tris[2].c)
        let s3 = mouth_cross(tris[3].a, tris[3].b, tris[3].c)
        chat_check(s0 * s1 < 0.0 && s1 * s2 < 0.0 && s2 * s3 < 0.0,
                   "mouth triangles alternate winding")
        chat_check(s0 != 0.0 && s1 != 0.0 && s2 != 0.0 && s3 != 0.0,
                   "open mouth triangles are non-degenerate")
        var min_x = tris[0].a.x
        var max_x = tris[0].a.x
        var min_y = tris[0].a.y
        var max_y = tris[0].a.y
        for (tri in tris) {
            min_x = min(min_x, min(tri.a.x, min(tri.b.x, tri.c.x)))
            max_x = max(max_x, max(tri.a.x, max(tri.b.x, tri.c.x)))
            min_y = min(min_y, min(tri.a.y, min(tri.b.y, tri.c.y)))
            max_y = max(max_y, max(tri.a.y, max(tri.b.y, tri.c.y)))
        }
        let width = max_x - min_x
        let height = max_y - min_y
        chat_check(abs(width - 1280.0 * 0.94) < 0.1, "model spans the window width")
        chat_check(height > 100.0 && height < 800.0, "model keeps its proportions")
    }
    var closed <- mouth_build(1280.0, 800.0, 0.0)
    var open <- mouth_build(1280.0, 800.0, 1.0)
    chat_check(length(closed) == 4 && length(open) == 4, "closed/open still four triangles")
    if (length(closed) == 4 && length(open) == 4) {
        var closed_h = 0.0
        var open_h = 0.0
        for (i in range(4)) {
            closed_h = max(closed_h, max(closed[i].a.y, max(closed[i].b.y, closed[i].c.y)))
            open_h = max(open_h, max(open[i].a.y, max(open[i].b.y, open[i].c.y)))
        }
        chat_check(open_h > closed_h, "opening separates the lips")
    }
    chat_check(mouth_viseme(uint('a')) > mouth_viseme(uint('m')),
               "vowel opens more than bilabial")
    chat_check(mouth_viseme(uint(' ')) < 0.1, "space closes the mouth")
}

def private chat_test_config(tmp : string) {
    var cfg = cfg_defaults()
    cfg.model = "test-model:e2b"
    cfg.context_path = "{tmp}/context.json"
    cfg.runs_dir = "{tmp}/runs"
    cfg.test_path = "chat/tests/fixture_ok.das"
    let path = path_join(tmp, "config.json")
    chat_check(cfg_save(path, cfg), "config save")
    var err : string
    let loaded = cfg_load(path, err)
    chat_check(empty(err), "config load has no error")
    chat_check(loaded.model == "test-model:e2b", "config model roundtrip")
    chat_check(loaded.context_path == cfg.context_path, "config context path roundtrip")
    cfg.max_context_chars = 12345
    cfg.max_read_file_bytes = 777777
    cfg.max_run_output_bytes = 88888
    cfg.max_write_bytes = 99999
    cfg.request_retries = 2
    chat_check(cfg_save(path, cfg), "reliability config save")
    let reliable = cfg_load(path, err)
    chat_check(empty(err) && reliable.max_context_chars == 12345 &&
               reliable.max_read_file_bytes == 777777 &&
               reliable.max_run_output_bytes == 88888 &&
               reliable.max_write_bytes == 99999 &&
               reliable.request_retries == 2,
               "reliability config roundtrip")
}

def private chat_test_context(tmp : string) {
    let path = path_join(tmp, "context.json")
    var ctx = ChatContext(memory = "unit memory")
    ctx_append(ctx, ChatMessage(role = "user", content = "hello"), 100)
    ctx_append(ctx, ChatMessage(role = "assistant", content = "hi"), 100)
    chat_check(ctx_save(path, ctx), "context save")
    var err : string
    var loaded = ctx_load(path, err)
    chat_check(empty(err), "context load has no error")
    chat_check(loaded.memory == "unit memory", "context memory roundtrip")
    chat_check(length(loaded.messages) == 2 && loaded.messages[0].role == "user",
               "context messages roundtrip")
    chat_check(ctx_parse("\{", loaded, err) == false, "context rejects broken JSON")
    chat_check(!empty(err), "broken context reports error")
    // Trim keeps a valid user-first history.
    var many = ChatContext()
    for (i in range(20)) {
        ctx_append(many, ChatMessage(role = i % 2 == 0 ? "user" : "assistant",
                                     content = "m{i}"), 8)
    }
    chat_check(length(many.messages) <= 8, "context trim count")
    chat_check(empty(many.messages) || many.messages[0].role == "user", "context trim user-first")
    var budget = ChatContext()
    let payload = "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789"
    for (i in range(6)) {
        ctx_append(budget, ChatMessage(role = i % 2 == 0 ? "user" : "assistant",
                                       content = "{i}:{payload}"), 100, 350)
    }
    chat_check(length(budget.messages) <= 2, "context char budget trims")
    chat_check(length(budget.messages) == 2 &&
               budget.messages[0].role == "user" &&
               budget.messages[1].content == "5:{payload}",
               "context char budget keeps newest complete turn")
    chat_check(ctx_size_chars(budget) <= 350, "context char budget accounting")
    // Request-view shortening must never mutate the stored context.
    var huge = ""
    for (i in range(2000)) {
        huge += "0123456789"
    }
    var live = ChatContext(memory = "unit memory")
    ctx_append(live, ChatMessage(role = "user", content = "current question"), 100)
    ctx_append(live, ChatMessage(role = "tool", content = huge), 100)
    let stored_before = ctx_size_chars(live)
    var view = ctx_request_view(live, 80, 4000)
    chat_check(ctx_size_chars(live) == stored_before &&
               length(live.messages) == 2 && length(live.messages[1].content) == 20000,
               "request view leaves stored context untouched")
    chat_check(ctx_size_chars(view) <= 4000 &&
               length(view.messages) == 2 && view.messages[0].role == "user" &&
               find(view.messages[1].content, "request view truncated") >= 0,
               "request view shortens only the copy")
}

def private chat_test_tools(tmp : string) {
    var rel : string
    var perr : string
    chat_check(tool_safe_rel("chat/context.json", rel, perr) && rel == "chat/context.json",
               "tool path accepted")
    chat_check(!tool_safe_rel("../escape", rel, perr), "tool path rejects parent")
    chat_check(!tool_safe_rel("/etc/passwd", rel, perr), "tool path rejects absolute")
    chat_check(!tool_safe_rel(".git/config", rel, perr), "tool path rejects .git")
    let defs <- tool_definitions()
    chat_check(length(defs) == 9, "exactly nine tool definitions")
    var names : array<string>
    for (d in defs) { names |> push(d._function.name) }
    let expected <- ["read", "search", "write", "context_edit", "undo", "open", "move", "run", "test"]
    var names_ok = length(names) == length(expected)
    if (names_ok) {
        for (i in range(length(expected))) {
            if (names[i] != expected[i]) { names_ok = false }
        }
    }
    chat_check(names_ok, "tool names and order")
    var env = ToolEnv(root = ".")
    env.config.context_path = "{tmp}/context.json"
    env.config.runs_dir = "{tmp}/runs"
    env.config.move_state_path = "{tmp}/self_state.json"
    env.config.undo_path = "{tmp}/undo_record.json"
    env.config.test_path = "chat/tests/fixture_ok.das"
    env.config.run_timeout_seconds = 30
    // The write/run boundary is an allowlist, not a prompt convention.
    chat_check(tool_write_allowed(env, "scripts/example.das"),
               "model scripts are writable")
    chat_check(tool_write_allowed(env, "games/example.das"),
               "model engine games are writable")
    chat_check(tool_write_allowed(env, env.config.context_path),
               "configured context remains writable")
    chat_check(tool_write_allowed(env, env.config.reminder_path),
               "configured reminder in scripts/ remains writable")
    chat_check(!tool_write_allowed(env, "chat/reminder.das"),
               "legacy chat reminder source is read-only")
    chat_check(!tool_write_allowed(env, "scripts/../chat/reminder.das"),
               "write allowlist rejects parent traversal")
    chat_check(!tool_write_allowed(env, "chat/agent.das"),
               "chat sources are read-only")
    chat_check(!tool_write_allowed(env, "engine/api.das"),
               "engine sources are read-only")
    chat_check(!tool_write_allowed(env, "maze/app.das"),
               "maze sources are read-only")
    chat_check(!tool_write_allowed(env, "game/main.das"),
               "baseline game sources are read-only")
    chat_check(!tool_write_allowed(env, "tools/host/onetri_host.cpp"),
               "tool sources are read-only")
    chat_check(!tool_write_allowed(env, "CMakeLists.txt") &&
               !tool_write_allowed(env, "cmake/RunCheck.cmake"),
               "CMake files are read-only")
    chat_check(!tool_write_allowed(env, "run.sh") &&
               !tool_write_allowed(env, "README.md"),
               "root project files are read-only")
    chat_check(tool_execution_profile(env, "scripts/example.das", "run") == "run",
               "ordinary scripts use the strict run sandbox")
    chat_check(tool_execution_profile(env, "games/example.das", "run") == "engine",
               "engine games use the engine sandbox")
    chat_check(tool_execution_profile(env, "chat/tests/fixture_ok.das", "run") == "trusted",
               "only the immutable configured test uses a trusted profile")
    // write tool, including the validated context path
    var call = ToolCall(id = "w1", _type = "function")
    call._function.name = "write"
    call._function.arguments = "\{\"path\":\"{tmp}/hello.txt\",\"content\":\"hello chat\"\}"
    var out = tool_execute(env, call)
    chat_check(out.ok && fexist(path_join(".", "{tmp}/hello.txt")), "write tool")
    // Protected project sources cannot be created or overwritten even
    // though the model may write scripts/ and games/.
    call._function.arguments = sprint_json(WriteProbe(
        path = "engine/model_escape.das", content = "[export]\ndef main \{\n\}\n"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && !fexist("engine/model_escape.das"),
               "write tool rejects engine source")
    call._function.arguments = sprint_json(WriteProbe(
        path = "chat/model_escape.das", content = "escape"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && !fexist("chat/model_escape.das"),
               "write tool rejects chat source")
    let protected_reminder = fread("chat/reminder.das")
    call._function.arguments = sprint_json(WriteProbe(
        path = "chat/reminder.das", content = "escape"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && fread("chat/reminder.das") == protected_reminder,
               "write tool rejects the legacy chat reminder")
    call._function.arguments = sprint_json(WriteProbe(
        path = "CMakeLists.txt", content = "escape"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok, "write tool rejects CMake")
    // A local-model malformed call may put {path, content} inside content
    // and omit the top-level path.  Recover it without bypassing path safety.
    let wrapped_write = sprint_json(WriteProbe(
        path = "{tmp}/nested.txt", content = "recovered write"), false)
    call._function.arguments = sprint_json(WriteProbe(
        path = "", content = wrapped_write), false)
    out = tool_execute(env, call)
    chat_check(out.ok && fread(path_join(".", "{tmp}/nested.txt")) == "recovered write",
               "write tool recovers nested path/content")
    // Repeating the exact same write cannot make progress and must not burn
    // the whole tool-round budget.
    let repeated_args = sprint_json(WriteProbe(
        path = "{tmp}/repeat.txt", content = "first"), false)
    call._function.arguments = repeated_args
    out = tool_execute(env, call)
    chat_check(out.ok, "write tool first call")
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "identical write") >= 0,
               "write tool rejects identical repeated call")
    // Undo restores the version that existed before the last write.
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/undo.txt", content = "version one"), false)
    out = tool_execute(env, call)
    chat_check(out.ok, "undo fixture first write")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/undo.txt", content = "version two"), false)
    out = tool_execute(env, call)
    chat_check(out.ok, "undo fixture second write")
    call._function.name = "undo"
    call._function.arguments = "\{\}"
    out = tool_execute(env, call)
    chat_check(out.ok && fread(path_join(".", "{tmp}/undo.txt")) == "version one",
               "undo restores previous version")
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/undo_new.txt", content = "new"), false)
    out = tool_execute(env, call)
    chat_check(out.ok, "undo new-file fixture write")
    call._function.name = "undo"
    out = tool_execute(env, call)
    chat_check(out.ok && !fexist(path_join(".", "{tmp}/undo_new.txt")),
               "undo removes newly created file")
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "chat/undo.json", content = "\{\}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok, "undo record is not model-writable")
    // A stray engine import in an ordinary program is removed only when the
    // resulting file compiles.
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/repair_engine.das",
        content = "options gen2\nrequire ../engine/api.das\n[export]\ndef main \{\n    print(\"REPAIR_OK\\n\")\n\}"), false)
    out = tool_execute(env, call)
    let repaired_engine = fread(path_join(".", "{tmp}/repair_engine.das"))
    chat_check(out.ok && find(repaired_engine, "engine/api") < 0 &&
               find(repaired_engine, "REPAIR_OK") >= 0,
               "compile-checked repair removes stray engine require")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/repair_array.das",
        content = "options gen2\n[export]\ndef main \{\n    var a = array<int>\n    a |> push(7)\n    print(\"ARR_OK \{a.length\}\\n\")\n\}"), false)
    out = tool_execute(env, call)
    let repaired_array = fread(path_join(".", "{tmp}/repair_array.das"))
    chat_check(out.ok && find(repaired_array, "var a : array<int>") >= 0 &&
               find(repaired_array, "length(a)") >= 0,
               "compile-checked repair fixes array declaration and length")
    call._function.arguments = "\{\"path\":\"{tmp}/context.json\",\"content\":\"\{\\\"memory\\\":\\\"edited\\\",\\\"messages\\\":[]\}\"\}"
    out = tool_execute(env, call)
    chat_check(out.ok && out.wrote_context, "write tool adopts context edit")
    var err : string
    let edited = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(empty(err) && edited.memory == "edited", "context edit persisted")
    call._function.arguments = "\{\"path\":\"{tmp}/context.json\",\"content\":\"\{ broken\"\}"
    out = tool_execute(env, call)
    chat_check(!out.ok, "context edit rejects broken JSON")
    var keep_ctx = ChatContext(memory = "edited")
    ctx_append(keep_ctx, ChatMessage(role = "user", content = "keep this turn"), 100)
    chat_check(ctx_save(path_join(".", "{tmp}/context.json"), keep_ctx), "context history prepared")
    var replacement = ChatContext(memory = "edited2")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(replacement, false)), false)
    out = tool_execute(env, call)
    let preserved = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && empty(err) && preserved.memory == "edited2" &&
               length(preserved.messages) == 1 && preserved.messages[0].content == "keep this turn",
               "context memory edit preserves live history")
    // A model often stores a new preference as an unrelated JSON object.
    // It must not erase Triangle's identity or the live conversation.
    var identity_ctx = ChatContext(memory = "I am Triangle")
    ctx_append(identity_ctx, ChatMessage(role = "user", content = "keep identity"), 100)
    chat_check(ctx_save(path_join(".", "{tmp}/context.json"), identity_ctx),
               "context identity prepared")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = "\{\"user_preferences\":\{\"favorite_color\":\"blue\"\},\"messages\":[]\}"), false)
    out = tool_execute(env, call)
    let identity = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(!out.ok && identity.memory == "I am Triangle" &&
               length(identity.messages) == 1 && identity.messages[0].content == "keep identity",
               "context edit without memory is rejected safely")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = "\{\"memory\":\"I am Triangle. User likes blue.\"\}"), false)
    out = tool_execute(env, call)
    let memory_only = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && memory_only.memory == "I am Triangle. User likes blue." &&
               length(memory_only.messages) == 1 && memory_only.messages[0].content == "keep identity",
               "memory-only context edit preserves live history")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = sprint_json(ChatContext(memory = memory_only.memory), false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "unchanged") >= 0,
               "context rewrite must actually update memory")
    // Model-driven compaction: the host keeps the live turn, validates the
    // replacement, and leaves a backup of the pre-compaction file.
    var compact_ctx = ChatContext(memory = "I am Triangle. Keep launch code PURPLE-42.")
    for (i in range(6)) {
        ctx_append(compact_ctx, ChatMessage(role = "user", content = "old question {i}"), 100)
        ctx_append(compact_ctx, ChatMessage(role = "assistant", content = "old answer {i}"), 100)
    }
    ctx_append(compact_ctx, ChatMessage(role = "user", content = "current question"), 100)
    chat_check(ctx_save(path_join(".", "{tmp}/context.json"), compact_ctx),
               "compaction fixture prepared")
    env.turn_user_text = "current question"
    var compacted = ChatContext(memory = "I am Triangle. Keep launch code PURPLE-42. Summary: six old topics discussed.")
    ctx_append(compacted, ChatMessage(role = "user", content = "summary old topic"), 100)
    ctx_append(compacted, ChatMessage(role = "assistant", content = "summary old answer"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(compacted, false)), false)
    out = tool_execute(env, call)
    let compact_loaded = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && out.wrote_context && empty(err) &&
               compact_loaded.memory == compacted.memory &&
               length(compact_loaded.messages) == 3 &&
               compact_loaded.messages[0].content == "summary old topic" &&
               compact_loaded.messages[2].content == "current question",
               "model compaction replaces old history and preserves live turn")
    chat_check(fexist(path_join(".", "{tmp}/runs/context-before-compact.json")),
               "compaction leaves a host backup")
    // A second compaction works on the already compact history.
    var compacted_twice = ChatContext(
        memory = "I am Triangle. Keep launch code PURPLE-42. Summary: six old topics; second summary.")
    ctx_append(compacted_twice, ChatMessage(role = "user", content = "one compressed topic"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(compacted_twice, false)), false)
    out = tool_execute(env, call)
    let twice = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && length(twice.messages) == 2 &&
               twice.messages[0].content == "one compressed topic" &&
               twice.messages[1].content == "current question",
               "repeated compaction works")
    // Incremental self-edit: shorten/rephrase old turns without erasing all
    // history.  The host keeps the live turn and accepts a small memory.
    var verbose_ctx = ChatContext(memory = "I am Triangle. Prompt note: use def, not function.")
    for (i in range(5)) {
        ctx_append(verbose_ctx, ChatMessage(role = "user",
            content = "old verbose question {i}: repeat the formatting, colors and checks discussion"), 100)
        ctx_append(verbose_ctx, ChatMessage(role = "assistant",
            content = "old verbose answer {i}: no state change; the pending error is unknown variable len"), 100)
    }
    ctx_append(verbose_ctx, ChatMessage(role = "user", content = "current question"), 100)
    chat_check(ctx_save(path_join(".", "{tmp}/context.json"), verbose_ctx),
               "incremental self-edit fixture prepared")
    let verbose_size = ctx_size_chars(verbose_ctx)
    var concise_ctx = ChatContext(memory = "I am Triangle. Prompt note: use def, not function.")
    ctx_append(concise_ctx, ChatMessage(role = "user",
        content = "old request: discuss formatting, colors and checks"), 100)
    ctx_append(concise_ctx, ChatMessage(role = "assistant",
        content = "old result: no state change; pending error unknown variable len"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(concise_ctx, false)), false)
    out = tool_execute(env, call)
    let concise = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && length(concise.messages) == 3 &&
               concise.messages[0].content == "old request: discuss formatting, colors and checks" &&
               concise.messages[2].content == "current question" &&
               ctx_size_chars(concise) < verbose_size,
               "incremental self-edit shortens old turns and keeps live turn")
    // context_edit applies small per-message edits without rewriting JSON.
    call._function.name = "context_edit"
    call._function.arguments = "\{\"append_memory\":\"Prompt note: read the log before claiming success.\",\"edits\":[\{\"index\":0,\"content\":\"short request: formatting, colors, checks\"},\{\"index\":1,\"remove\":true\}]\}"
    out = tool_execute(env, call)
    let incremental_edited = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && out.wrote_context && empty(err) &&
               length(incremental_edited.messages) == 2 &&
               incremental_edited.messages[0].content == "short request: formatting, colors, checks" &&
               incremental_edited.messages[1].content == "current question" &&
               find(incremental_edited.memory, "read the log before claiming success") >= 0,
               "context_edit shortens one old message and removes another")
    let before_live_edit = fread(path_join(".", "{tmp}/context.json"))
    call._function.arguments = "\{\"edits\":[\{\"index\":1,\"content\":\"hijack live turn\"\}]\}"
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "live turn") >= 0 &&
               fread(path_join(".", "{tmp}/context.json")) == before_live_edit,
               "context_edit cannot rewrite the live turn")
    call._function.name = "write"
    // Empty summaries and silent deletion are rejected without touching disk.
    let before_bad = fread(path_join(".", "{tmp}/context.json"))
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = sprint_json(ChatContext(memory = ""), false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && fread(path_join(".", "{tmp}/context.json")) == before_bad,
               "empty memory summary rejected")
    var dropped_memory = ChatContext(memory = "I am Triangle. Keep launch code PURPLE-42 and the user preference for short Russian answers. Full summary: six old topics discussed; current task remains open.")
    ctx_append(dropped_memory, ChatMessage(role = "user", content = "current question"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(dropped_memory, false)), false)
    out = tool_execute(env, call)
    let dropped = ctx_load(path_join(".", "{tmp}/context.json"), err)
    chat_check(out.ok && dropped.memory == dropped_memory.memory &&
               length(dropped.messages) == 1 &&
               dropped.messages[0].content == "current question",
               "explicit full compaction keeps memory and live turn")
    // Tool protocol and tool roles must be summarized in memory instead.
    var tool_ctx = ChatContext(memory = "I am Triangle. Summary with tool result.")
    ctx_append(tool_ctx, ChatMessage(role = "user", content = "keep user"), 100)
    ctx_append(tool_ctx, ChatMessage(role = "tool", content = "tool output"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(tool_ctx, false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "user/assistant") >= 0,
               "compaction rejects tool role")
    var protocol_msg = ChatMessage(role = "assistant", content = "bad protocol")
    protocol_msg.tool_call_id = "call_1"
    var protocol_ctx = ChatContext(memory = "I am Triangle. Summary with protocol.")
    ctx_append(protocol_ctx, ChatMessage(role = "user", content = "keep user"), 100)
    ctx_append(protocol_ctx, protocol_msg, 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(protocol_ctx, false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "protocol") >= 0,
               "compaction rejects tool protocol fields")
    // A very short summary cannot replace a substantial old history.
    var large_ctx = ChatContext(memory = "I am Triangle. Keep the original memory text.")
    for (i in range(6)) {
        ctx_append(large_ctx, ChatMessage(role = "user", content = "large old question {i}"), 100)
        ctx_append(large_ctx, ChatMessage(role = "assistant", content = "large old answer {i}"), 100)
    }
    ctx_append(large_ctx, ChatMessage(role = "user", content = "current question"), 100)
    chat_check(ctx_save(path_join(".", "{tmp}/context.json"), large_ctx),
               "large compaction fixture prepared")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = sprint_json(ChatContext(memory = "tiny"), false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too short") >= 0,
               "deleting too much requires a real summary")
    // Copying the live user turn does not count as preserved old history.
    var bypass_ctx = ChatContext(memory = "I am Triangle. Short summary of too many topics.")
    ctx_append(bypass_ctx, ChatMessage(role = "user", content = "current question"), 100)
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = sprint_json(bypass_ctx, false)), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too short") >= 0,
               "copying the live user turn cannot bypass summary minimum")
    // Missing memory is an invalid structure, not a reason to erase identity.
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json", content = "\{\"messages\":[]\}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "memory") >= 0,
               "context edit without memory rejected")
    let before_unknown = fread(path_join(".", "{tmp}/context.json"))
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = "\{\"memory\":\"I am Triangle. Summary in the wrong place.\",\"messages\":[],\"summary\":\"hidden summary\"\}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "unknown context field") >= 0 &&
               fread(path_join(".", "{tmp}/context.json")) == before_unknown,
               "summary outside memory is rejected")
    // A messages array must contain message objects, not bare strings.
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = "\{\"memory\":\"I am Triangle. A sufficiently long summary for full compaction with exact file and error details preserved.\",\"messages\":[\"User: old question\"]\}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "must be an object") >= 0,
               "message array entries must be objects")
    // The full-compaction minimum is counted in Unicode characters, not
    // UTF-8 bytes: a short Russian summary cannot erase old history.
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/context.json",
        content = "\{\"memory\":\"Я — Triangle. Пользователь говорит по-русски. Ответы должны быть краткими.\",\"messages\":[]\}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too short") >= 0,
               "short Unicode summary cannot erase old history")
    env.turn_user_text = ""
    // read tool
    call._function.name = "read"
    call._function.arguments = "\{\"path\":\"{tmp}/hello.txt\"\}"
    out = tool_execute(env, call)
    chat_check(out.ok && find(out.content, "hello chat") >= 0, "read tool returns content")
    // Output caps, line ranges, and hard file/write guards.
    let line_file = "{tmp}/lines.txt"
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = line_file, content = "line1\nline2\nline3\n"), false)
    out = tool_execute(env, call)
    var big_text = ""
    for (i in range(30)) {
        big_text += "line{i}:0123456789012345678901234567890123456789012345678901234567890123456789\n"
    }
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/big.txt", content = big_text), false)
    out = tool_execute(env, call)
    env.config.max_tool_output_bytes = 1024
    env.config.max_read_file_bytes = 1048576
    call._function.name = "read"
    call._function.arguments = "\{\"path\":\"{tmp}/big.txt\"\}"
    out = tool_execute(env, call)
    var read_probe = ToolReadProbe()
    var read_capped = sscan_json(out.content, read_probe)
    chat_check(read_capped && read_probe.truncated &&
               read_probe.returned_bytes <= 1024 && read_probe.file_bytes > 1024,
               "read tool caps response bytes")
    call._function.arguments = "\{\"path\":\"{line_file}\",\"offset\":2,\"limit\":1\}"
    out = tool_execute(env, call)
    read_capped = sscan_json(out.content, read_probe)
    chat_check(read_capped && read_probe.content == "line2",
               "read line range works beyond response cap")
    env.config.max_read_file_bytes = 1024
    call._function.arguments = "\{\"path\":\"{tmp}/big.txt\"\}"
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too large") >= 0,
               "read tool rejects file above hard guard")
    // Exact boundaries: size == limit is allowed, size == limit + 1 fails.
    var exact_1024 = ""
    for (_ in range(1024)) { exact_1024 += "x" }
    env.config.max_write_bytes = 1024
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/exact.txt", content = exact_1024), false)
    out = tool_execute(env, call)
    chat_check(out.ok, "write accepts exact byte limit")
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/exact_over.txt", content = "{exact_1024}x"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too large") >= 0,
               "write rejects limit plus one")
    call._function.name = "read"
    call._function.arguments = "\{\"path\":\"{tmp}/exact.txt\"\}"
    out = tool_execute(env, call)
    read_capped = sscan_json(out.content, read_probe)
    chat_check(read_capped && !read_probe.truncated &&
               read_probe.file_bytes == 1024 && read_probe.returned_bytes == 1024,
               "read accepts exact file size limit")
    call._function.arguments = "\{\"path\":\"{tmp}/big.txt\"\}"
    out = tool_execute(env, call)
    chat_check(!out.ok, "read rejects file size limit plus one")
    env.config.max_read_file_bytes = 1048576
    env.config.max_write_bytes = 1024
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/too_big.txt", content = big_text), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "too large") >= 0,
               "write tool rejects oversized content")
    env.config.max_write_bytes = 262144
    env.config.max_tool_output_bytes = 32768
    // search tool
    call._function.name = "search"
    call._function.arguments = "\{\"query\":\"hello chat\",\"path\":\"{tmp}\"\}"
    out = tool_execute(env, call)
    chat_check(out.ok && find(out.content, "hello.txt:1") >= 0, "search tool finds line")
    // open tool must not inline contents
    call._function.name = "open"
    call._function.arguments = "\{\"path\":\"{tmp}/hello.txt\"\}"
    out = tool_execute(env, call)
    chat_check(out.ok && out.opened_path == "{tmp}/hello.txt", "open tool reports path")
    chat_check(find(out.content, "hello chat") < 0, "open tool does not inline contents")
    // run tool: .das only, output redirected to file and not inlined
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"chat/tests/fixture_ok.das\"\}"
    out = tool_execute(env, call)
    chat_check(out.ok, "run tool executes .das")
    chat_check(find(out.content, "CHAT_FIXTURE_OK") < 0, "run output not in model context")
    chat_check(find(out.content, "output_file") >= 0, "run result carries output path")
    chat_check(length(env.log_lines) > 0, "run tool logged")
    let command_line = "{tool_daslang_path(env)} chat/tests/fixture_ok.das"
    call._function.arguments = sprint_json(WriteProbe(
        path = command_line, content = ""), false)
    out = tool_execute(env, call)
    chat_check(out.ok, "run accepts a daslang command line by using its .das path")
    // Find the log path from the JSON and verify the file itself has output.
    var parsed = ToolRunProbe()
    let parsed_ok = sscan_json(out.content, parsed)
    chat_check(parsed_ok, "run result JSON decodes")
    if (parsed_ok) {
        let log_text = fread(parsed.output_file)
        chat_check(find(log_text, "CHAT_FIXTURE_OK 42") >= 0, "run output file has stdout")
        chat_check(parsed.exit_code == 0 && parsed.ok, "run exit code zero")
    }
    // Combined stdout+stderr is capped in the stored log, while the tool
    // result reports both total and stored sizes.
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/noisy.das",
        content = "[export]\ndef main \{\n    for (i in range(200)) \{\n        print(\"0123456789ABCDEF\\n\")\n    \}\n\}"), false)
    out = tool_execute(env, call)
    env.config.max_run_output_bytes = 1024
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/noisy.das\"\}"
    out = tool_execute(env, call)
    let noisy_run = sscan_json(out.content, parsed)
    chat_check(noisy_run && parsed.ok && parsed.truncated &&
               parsed.output_bytes > parsed.stored_bytes &&
               find(fread(parsed.output_file), "truncated") >= 0,
               "run output cap keeps bounded head and tail")
    // Exact run-output boundary, including the no-truncation case.
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/exact_out.das",
        content = "[export]\ndef main \{\n    for (_ in range(1024)) \{\n        print(\"A\")\n    \}\n\}"), false)
    out = tool_execute(env, call)
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/exact_out.das\"\}"
    out = tool_execute(env, call)
    let exact_run = sscan_json(out.content, parsed)
    chat_check(exact_run && parsed.ok && !parsed.truncated &&
               parsed.output_bytes == 1024 && parsed.stored_bytes == 1024,
               "run output accepts exact byte limit")
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/over_out.das",
        content = "[export]\ndef main \{\n    for (_ in range(1025)) \{\n        print(\"B\")\n    \}\n\}"), false)
    out = tool_execute(env, call)
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/over_out.das\"\}"
    out = tool_execute(env, call)
    let over_run = sscan_json(out.content, parsed)
    chat_check(over_run && parsed.ok && parsed.truncated &&
               parsed.output_bytes == 1025 && parsed.stored_bytes == 1024,
               "run output truncates limit plus one")
    env.config.max_run_output_bytes = 262144
    // A compiler failure must be visible as a failed run, not ok:true.
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/broken.das", content = "this is not daslang"), false)
    out = tool_execute(env, call)
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/broken.das\"\}"
    out = tool_execute(env, call)
    let failed_run = sscan_json(out.content, parsed)
    chat_check(failed_run && !parsed.ok && parsed.exit_code != 0 &&
               find(parsed.note, "FAILED") >= 0,
               "run failure is explicit in tool result")
    // Timeout is a failed run with the platform sentinel exit code.
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/spin.das",
        content = "[export]\ndef main \{\n    while (true) \{\n    \}\n\}"), false)
    out = tool_execute(env, call)
    env.config.run_timeout_seconds = 1
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/spin.das\"\}"
    out = tool_execute(env, call)
    let timed_run = sscan_json(out.content, parsed)
    chat_check(timed_run && !parsed.ok && parsed.exit_code == popen_timed_out,
               "run timeout is explicit and bounded")
    env.config.run_timeout_seconds = 30
    // Python-style def/main and an indented body are repaired only when the
    // original cannot compile; the result must actually run.
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/def_repair.das",
        content = "def main()\n    var sum = 0\n    for (i in range(5)) \{\n        sum += i\n    \}\n    print(\"REPAIR_DEF_OK sum=\{sum\}\\n\")"), false)
    out = tool_execute(env, call)
    let repaired_def = fread(path_join(".", "{tmp}/def_repair.das"))
    chat_check(out.ok && find(repaired_def, "[export]") >= 0 &&
               find(repaired_def, "def main ") >= 0,
               "write repairs Python-style def body")
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"{tmp}/def_repair.das\"\}"
    out = tool_execute(env, call)
    let repaired_run = sscan_json(out.content, parsed)
    chat_check(repaired_run && parsed.ok && parsed.exit_code == 0,
               "repaired def program executes")
    if (repaired_run) {
        chat_check(find(fread(parsed.output_file), "REPAIR_DEF_OK sum=10") >= 0,
                   "repaired def program output")
    }
    call._function.name = "write"
    call._function.arguments = sprint_json(WriteProbe(
        path = "{tmp}/export_repair.das",
        content = "def main \{\n    print(\"EXPORT_MAIN_OK\\n\")\n\}"), false)
    out = tool_execute(env, call)
    let export_repaired = fread(path_join(".", "{tmp}/export_repair.das"))
    chat_check(out.ok && find(export_repaired, "[export]\ndef main") >= 0,
               "write repairs missing export on braced main")
    call._function.name = "run"
    call._function.arguments = "\{\"path\":\"chat/config.json\"\}"
    out = tool_execute(env, call)
    chat_check(!out.ok, "run tool rejects non-.das file")
    // move tool: agent-written code executes directly and drives self state
    call._function.name = "move"
    let move_args = MoveCodeArgs(code = "triangle(0.016, 0.5, 0.5, 0.2, 0.0, 0.7, 0.8, 0.9)\n" +
                                       "frame(0.016, 0.1, 0.2, 0.4, 0.2, 0.25, 0.05, 0.7, 0.8, 0.9)")
    call._function.arguments = sprint_json(move_args, false)
    out = tool_execute(env, call)
    chat_check(out.ok, "move code executes")
    chat_check(find(out.content, "\"frames\":2") >= 0, "move result reports frame count")
    var self_state = SelfState()
    var self_err : string
    let self_ok = self_state_read(path_join(".", env.config.move_state_path), self_state, self_err)
    chat_check(self_ok && !self_state.running, "move state finished")
    chat_check(length(self_state.frames) == 2, "move code produced two frames")
    if (length(self_state.frames) == 2) {
        chat_check(abs(self_state.frames[0].x1 - 0.4) < 0.001 &&
                   abs(self_state.frames[0].x3 - 0.5) < 0.001 &&
                   abs(self_state.frames[0].b - 0.9) < 0.001,
                   "triangle helper geometry and color")
        chat_check(self_frame_area2(self_state.frames[0]) > 0.001,
                   "triangle helper has area")
        chat_check(abs(self_state.frames[1].x1 - 0.1) < 0.001 &&
                   abs(self_state.frames[1].x3 - 0.25) < 0.001 &&
                   abs(self_state.frames[1].b - 0.9) < 0.001,
                   "explicit frame geometry and color")
    }
    // Broken direct code returns its error immediately and is not played.
    call._function.arguments = sprint_json(MoveCodeArgs(code = "this is not valid daslang"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "move program failed") >= 0,
               "move compile error returned to model")
    // Closing the wrapper's main and injecting a top-level require must
    // still hit the host's module allowlist; move is not an escape hatch.
    call._function.arguments = sprint_json(MoveCodeArgs(
        code = "\}\nrequire daslib/fio\n[export]\ndef main \{\n"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "move program failed") >= 0 &&
               find(out.content, "fio") >= 0,
               "move top-level require stays sandboxed")
    call._function.arguments = sprint_json(MoveCodeArgs(
        code = "for (i in range(4)) \{ triangle(0.02, 0.5, 0.5, 0.2, 0.0, 1.0, 0.1, 0.2) \}"), false)
    out = tool_execute(env, call)
    chat_check(!out.ok && find(out.content, "identical frames") >= 0,
               "move rejects a static loop")
    var identical_frames : array<SelfFrame>
    identical_frames |> push(SelfFrame())
    identical_frames |> push(SelfFrame())
    chat_check(!self_frames_animated(identical_frames),
               "static frames are not animation")
    // Text-form move(...) fallback: balanced, string-aware, whole message.
    var extracted = ""
    let nested_text = "move(frame(0.1, 0.1, 0.2, 0.3, 0.2, 0.2, 0.1, 1, 0, 0))"
    chat_check(tool_extract_move_text(nested_text, extracted) &&
               extracted == "frame(0.1, 0.1, 0.2, 0.3, 0.2, 0.2, 0.1, 1, 0, 0)",
               "text move call extracted")
    let loop_text = "move(for (i in range(2)) \{ triangle(0.04, 0.5 + 0.02 * sin(float(i)), 0.5, 0.2, 0.0, 1.0, 0.1, 0.2) \})"
    chat_check(tool_extract_move_text(loop_text, extracted) &&
               starts_with(extracted, "for (i in range(2))") &&
               find(extracted, "triangle(") > 0,
               "text move loop with nested parentheses")
    var move_rest = ""
    chat_check(tool_extract_move_prefix("move(frame(0.1, 0.1, 0.2, 0.3, 0.2, 0.2, 0.1, 1, 0, 0))\nЯ испугался.",
                                        extracted, move_rest) &&
               starts_with(extracted, "frame(") && move_rest == "Я испугался.",
               "text move prefix keeps the final sentence")
    chat_check(!tool_extract_move_text("move(frame(...)) and then prose", extracted),
               "text move rejects trailing prose")
    chat_check(!tool_extract_move_text("please move(frame(...))", extracted),
               "text move must start the message")
    // test tool (points at the harmless fixture for this test)
    call._function.name = "test"
    call._function.arguments = "\{\}"
    out = tool_execute(env, call)
    chat_check(out.ok && find(out.content, "CHAT_FIXTURE_OK") < 0, "test tool runs .das and hides output")
}

def private chat_test_self_program(tmp : string) {
    var frames : array<SelfFrame>
    self_parse_output("TRIANGLE_FRAME 0.02 0.1 0.2 0.3 0.2 0.2 0.05 0.7 0.8 0.9\n" +
                      "ordinary output is ignored\n" +
                      "TRIANGLE_FRAME 0.03 0.2 0.3 0.4 0.5 0.6 0.7 1 0 0\n", frames)
    chat_check(length(frames) == 2, "self parser accepts agent frames")
    if (length(frames) == 2) {
        chat_check(abs(frames[0].x2 - 0.3) < 0.001 && abs(frames[1].r - 1.0) < 0.001,
                   "self parser geometry")
        chat_check(abs(self_total_duration(frames) - 0.05) < 0.001,
                   "self parser durations")
    }
    var index = 0
    var frame_elapsed = 0.0
    chat_check(self_advance(frames, 0.025, index, frame_elapsed), "self playback advances")
    chat_check(index == 1, "self playback frame index")
    chat_check(!self_advance(frames, 1.0, index, frame_elapsed), "self playback ends")
    var collapsed = SelfFrame(x1 = 0.5, y1 = 0.3, x2 = 0.5, y2 = 0.3,
                              x3 = 0.5, y3 = 0.3, r = 0.4, g = 0.5, b = 0.6)
    let visible = self_visible_frame(collapsed)
    chat_check(self_frame_area2(visible) > 0.001 &&
               abs((visible.x1 + visible.x2 + visible.x3) / 3.0 - 0.5) < 0.001 &&
               abs((visible.y1 + visible.y2 + visible.y3) / 3.0 - 0.3) < 0.001 &&
               abs(visible.r - 0.4) < 0.001,
               "collapsed agent frame becomes visible triangle at same center")
    let kept = self_visible_frame(frames[0])
    chat_check(abs(kept.x1 - frames[0].x1) < 0.001 && abs(kept.x3 - frames[0].x3) < 0.001,
               "real agent triangle is not rewritten")
    chat_check(self_lips_hidden(true, false) && self_lips_hidden(false, true) &&
               !self_lips_hidden(false, false), "lips hidden while running or playing")
    let path = path_join(tmp, "self_state_test.json")
    var state = SelfState(id = "test", running = false, script = "chat/self_move.das")
    state.frames := frames
    chat_check(self_state_write(path, state), "self state save")
    var loaded = SelfState()
    var err : string
    chat_check(self_state_read(path, loaded, err) && empty(err), "self state load")
    chat_check(length(loaded.frames) == 2 && loaded.script == "chat/self_move.das", "self state roundtrip")
}

def private chat_test_tts {
    chat_check(tts_hash_name("Triangle") == tts_hash_name("Triangle"),
               "tts name deterministic")
    chat_check(tts_hash_name("Triangle") != tts_hash_name("triangle"),
               "tts name distinct")
    let args <- tts_build_synth_args("espeak-ng", "ru", "chat/runs/tts/test.wav", "Привет")
    chat_check(length(args) == 6 && args[0] == "espeak-ng" && args[3] == "-w" &&
               args[4] == "chat/runs/tts/test.wav" && args[5] == "Привет",
               "tts synthesis uses argv without shell")
}

struct private MoveCodeArgs {
    code : string
}

struct private WriteProbe {
    path : string
    content : string
}

struct private ToolRunProbe {
    ok : bool = true
    script : string
    exit_code : int
    output_file : string
    output_bytes : int
    stored_bytes : int
    truncated : bool = false
    note : string
}

struct private ToolReadProbe {
    ok : bool = true
    path : string
    content : string
    file_bytes : int
    returned_bytes : int
    truncated : bool = false
}

def chat_selftest : int {
    chat_st_failures = 0
    print("CHAT SELFTEST BEGIN\n")
    let tmp = "scripts/chat_selftest_tmp"
    chat_cleanup(tmp)
    mkdir_rec(tmp)
    chat_test_models()
    chat_test_mouth()
    chat_test_config(tmp)
    chat_test_context(tmp)
    chat_test_tools(tmp)
    chat_test_self_program(tmp)
    chat_test_tts()
    chat_cleanup(tmp)
    if (chat_st_failures == 0) {
        print("CHAT SELFTEST RESULT OK\n")
    } else {
        print("CHAT SELFTEST RESULT FAILED {chat_st_failures}\n")
    }
    return chat_st_failures
}
