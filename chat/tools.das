options gen2
options rtti
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - the model tools.
//
//   read   - read a text file (optionally a line range)
//   search - case-insensitive text search under the workspace root
//   write  - create/overwrite a text file (context.json is validated)
//   open   - open a file in the user's viewer (does not return contents)
//   run    - execute a .das file; stdout/stderr go to a log file
//   test   - run a .das test (defaults to chat/tests/run_chat_tests.das)
//   move   - execute a short agent-written daslang snippet that draws
//            Triangle's own body in this chat window (no shell, no window)
//
// `run` and `test` are deliberately daslang-only: no shell, no arbitrary
// executable, and no direct stdout in the model context. Only the log path
// and exit status are returned.
// ------------------------------------------------------------------------
require daslib/fio
require math
require daslib/json_boost
require daslib/strings_boost
require daslib/utf8_utils
require daslib/module_path
require openai/openai_chat
require ./config.das
require ./context.das
require ./self_program.das

struct ToolEnv {
    root : string = "."
    config : ChatConfig = ChatConfig()
    run_counter : int = 0
    log_lines : array<string>
    opened_paths : array<string>
    last_write_call : string = ""                  //!< exact write args already tried this turn
    write_repeat_count : int = 0                   //!< consecutive identical writes rejected this turn
    last_context_edit_call : string = ""           //!< exact context_edit args already tried this turn
    context_edit_repeat_count : int = 0            //!< consecutive identical context_edit calls rejected
    last_run_log : string = ""                     //!< newest run/test journal, for loop-breaking feedback
    last_run_output : string = ""                  //!< combined stdout+stderr of that run
    turn_user_text : string = ""                   //!< current user request, for safe context compaction
    read_context_this_turn : bool = false               //!< full context was read before compacting hidden history
}

struct ToolOutcome {
    ok : bool = true
    content : string = ""
    opened_path : string = ""
    wrote_context : bool = false
}

struct private ContextEditItem {
    index : int = -1
    content : string = ""
    remove : bool = false
}

struct private ContextEditArgs {
    memory : string = ""
    append_memory : string = ""
    messages : array<ChatMessage>
    edits : array<ContextEditItem>
}

struct private ToolContextEditJson {
    ok : bool = true
    path : string
    chars : int
    messages : int
    memory : string
    note : string
}

struct private ToolErrorJson {
    ok : bool = false
    error : string
}

struct private ToolWriteJson {
    ok : bool = true
    path : string
    bytes : int
    note : string
    compile_checked : bool = false
    compile_ok : bool = true
    memory : string = ""
}

// One-level undo snapshot.  The host writes this file directly; model tools
// cannot address it.  `existed=false` means the last write created the file,
// so undo removes it.
struct private ToolUndoState {
    path : string = ""
    existed : bool = false
    content : string = ""
}

struct private ToolOpenJson {
    ok : bool = true
    path : string
    note : string
}

struct private ToolRunJson {
    ok : bool = true
    script : string
    exit_code : int
    output_file : string
    output_bytes : int
    stored_bytes : int
    truncated : bool = false
    note : string
}

struct private ToolRunInfo {
    exit_code : int
    output_file : string
}

struct private ToolMoveJson {
    ok : bool = true
    exit_code : int
    frames : int
    note : string
}

struct private ToolMoveRequest {
    code : string
}

struct private ToolReadJson {
    ok : bool = true
    path : string
    content : string
    file_bytes : int
    returned_bytes : int
    truncated : bool
}

struct private ToolSearchJson {
    ok : bool = true
    query : string
    matches : array<string>
    truncated : bool
}

def tool_error(message : string) : ToolOutcome {
    return ToolOutcome(ok = false, content = sprint_json(ToolErrorJson(error = message), false))
}

def tool_json_string(args : string) : JsonValue? {
    var error : string
    return read_json(args, error)
}

def tool_safe_rel(path : string; var rel : string&; var error : string&) : bool {
    rel = ""
    error = ""
    if (empty(path)) {
        error = "path is required"
        return false
    }
    var p = path
    p = replace(p, "\\", "/")
    if (starts_with(p, "/") || (find(p, ":") == 1)) {
        error = "absolute paths are not allowed"
        return false
    }
    let parts <- split(p, "/")
    var clean : array<string>
    for (part in parts) {
        if (empty(part) || part == ".") continue
        if (part == "..") {
            error = "parent traversal is not allowed"
            return false
        }
        if (part == ".git" || part == "node_modules") {
            error = "protected path"
            return false
        }
        clean |> push(part)
    }
    if (empty(clean)) {
        error = "path is required"
        return false
    }
    rel = join(clean, "/")
    return true
}

def tool_write_allowed(env : ToolEnv; rel : string) : bool {
    // The model has exactly two writable namespaces: scripts/ for ordinary
    // sandboxed programs and games/ for headless sandboxed engine games.
    // The configured context JSON is the only data-file exception.  Every
    // executable/project source is read-only: chat/, engine/, maze/, game/,
    // tools/ and every CMake file.  In particular a reminder remains
    // writable only when it lives in the model-owned scripts/games tree;
    // the legacy chat/reminder.das path is not writable.
    if (empty(rel) || find(rel, "\\") >= 0) return false
    let parts <- split(rel, "/")
    for (part in parts) {
        if (empty(part) || part == "." || part == "..") return false
    }
    if (!empty(env.config.context_path) && rel == env.config.context_path
        && ends_with(to_lower(rel), ".json")) return true
    let first = empty(parts) ? "" : parts[0]
    if (first == "scripts" || first == "games") return true
    return false
}

def private tool_path_is_engine_game(rel : string) : bool {
    return rel == "games" || starts_with(rel, "games/")
}

def private tool_run_allowed(env : ToolEnv; rel, prefix : string) : bool {
    if (!ends_with(to_lower(rel), ".das")) return false
    if (prefix == "test") return rel == env.config.test_path
    if (prefix == "move") {
        return rel == path_join(env.config.runs_dir, "self_move.das")
    }
    if (prefix == "reminder" || prefix == "reminder-check") {
        return rel == env.config.reminder_path
    }
    // The configured regression test is the one protected source tree the
    // model may execute: it is immutable to the write tool and the host runs
    // it in a trusted profile.  Everything else must be model-writable.
    if (rel == env.config.test_path) return true
    if (rel == env.config.context_path || rel == env.config.reminder_path) return false
    return tool_write_allowed(env, rel)
}

def tool_execution_profile(env : ToolEnv; rel, prefix : string) : string {
    if (prefix == "move") return "move"
    if (prefix == "reminder" || prefix == "reminder-check") return "run"
    // A protected configured test cannot be modified by the model; run it
    // as trusted code.  A test path inside scripts/ or games/ remains
    // untrusted and is sandboxed like any other model-written program.
    if (rel == env.config.test_path && !tool_write_allowed(env, rel)) return "trusted"
    if (tool_path_is_engine_game(rel)) return "engine"
    return "run"
}

def private tool_normalize_script_arg(raw : string; var rel : string&) : bool {
    // Local models sometimes pass the whole shell command as the tool path:
    //   "/abs/path/daslang broken.das"  ->  "broken.das"
    // Only a trailing .das token is accepted, and only when the first token
    // names daslang.  The result still goes through tool_safe_rel, so an
    // absolute/traversing target is rejected exactly as before.
    rel = ""
    if (find(raw, " ") < 0 || !ends_with(to_lower(raw), ".das")) return false
    let parts <- split(raw, " ")
    if (length(parts) < 2) return false
    if (find(to_lower(parts[0]), "daslang") < 0) return false
    rel = parts[length(parts) - 1]
    return !empty(rel)
}

def tool_abs(env : ToolEnv; rel : string) : string {
    return path_join(env.root, rel)
}

def private tool_rel_has_symlink(env : ToolEnv; rel : string) : bool {
    // tool_safe_rel is lexical only.  A pre-existing symlink below an
    // allowed directory must not turn a model write into a protected-file
    // write (for example scripts/link -> ../../chat).  Check every existing
    // component below the trusted workspace root; the root itself is the
    // user's chosen boundary.
    if (empty(rel) || cfg_is_absolute(rel)) return false
    var current = env.root
    let parts <- split(rel, "/")
    for (part in parts) {
        if (empty(part) || part == ".") continue
        current = path_join(current, part)
        var error : string
        if (is_symlink(current, error)) return true
        if (!fexist(current)) break
    }
    return false
}

def private tool_next_log(var env : ToolEnv&; prefix : string) : string {
    env.run_counter ++
    let dir = cfg_path(env.root, env.config.runs_dir)
    mkdir_rec(dir)
    var n = env.run_counter
    var rel = "{env.config.runs_dir}/{prefix}-{n}.log"
    while (fexist(cfg_path(env.root, rel))) {
        n ++
        rel = "{env.config.runs_dir}/{prefix}-{n}.log"
    }
    env.run_counter = n
    return rel
}

def tool_daslang_path(env : ToolEnv) : string {
    if (!empty(env.config.daslang_path)) {
        return cfg_path(env.root, env.config.daslang_path)
    }
    let exe = get_executable_path()
    let suffix = ends_with(exe, ".exe") ? ".exe" : ""
    let sibling = path_join(dir_name(exe), "daslang{suffix}")
    if (fexist(sibling)) return sibling
    return "daslang{suffix}"
}

def tool_host_path(env : ToolEnv) : string {
    // Isolation is enforced by the compiled OneTri host, never by the
    // stock daslang launcher.  If the host is absent, execution fails
    // closed instead of silently running an unsandboxed program.
    let exe = get_executable_path()
    let suffix = ends_with(exe, ".exe") ? ".exe" : ""
    if (find(to_lower(exe), "onetri") >= 0) return exe
    let sibling = path_join(dir_name(exe), "onetri{suffix}")
    if (fexist(sibling)) return sibling
    return ""
}

def private tool_cap_text(text : string; limit : int; var truncated : bool&) : string {
    //! Keep both the beginning (program markers) and the end (compiler or
    //! runtime diagnostics) of an oversized text blob.
    truncated = false
    if (limit < 128 || length(text) <= limit) return text
    truncated = true
    let total = length(text)
    let marker = "\n... [truncated to {limit} of {total} bytes] ...\n"
    let budget = max(0, limit - length(marker))
    let head = (budget * 2) / 3
    let tail = budget - head
    let head_text = slice(text, 0, head)
    let tail_text = slice(text, length(text) - tail, length(text))
    return "{head_text}{marker}{tail_text}"
}

def tool_run_script(var env : ToolEnv&; script_rel : string; args : array<string>;
                    prefix : string; var output : string&;
                    timeout_seconds : int = 0) : ToolOutcome {
    output = ""
    if (!ends_with(to_lower(script_rel), ".das")) {
        return tool_error("only .das files may be executed")
    }
    // Lexical path checks alone are not enough: a link below scripts/ or
    // games/ must not execute a file outside the workspace (or turn a
    // protected entry point into a model-selected program).
    if (tool_rel_has_symlink(env, script_rel)) {
        return tool_error("script path contains a symlink")
    }
    if (!tool_run_allowed(env, script_rel, prefix)) {
        return tool_error("script path is protected")
    }
    let script_abs = tool_abs(env, script_rel)
    if (!fexist(script_abs)) {
        return tool_error("script not found: {script_rel}")
    }
    let host = tool_host_path(env)
    if (empty(host)) {
        return tool_error("sandboxed execution requires the compiled onetri host")
    }
    let profile = tool_execution_profile(env, script_rel, prefix)
    var argv <- [host]
    if (profile == "trusted") {
        argv |> push("-trusted-chat")
    } elif (profile == "engine") {
        argv |> push("-sandbox-engine")
    } elif (profile == "move") {
        argv |> push("-sandbox-move")
    } else {
        argv |> push("-sandbox-run")
    }
    argv |> push("-script")
    argv |> push(script_abs)
    argv |> push("--")
    for (a in args) {
        if (find(a, "\n") >= 0 || find(a, "\r") >= 0) {
            return tool_error("arguments may not contain newlines")
        }
        argv |> push(a)
    }
    let log_rel = tool_next_log(env, prefix)
    let log_abs = cfg_path(env.root, log_rel)
    var captured : string
    var env_vars : array<string>
    let timeout = timeout_seconds > 0 ? timeout_seconds : env.config.run_timeout_seconds
    // Any tool-run program hides the lips while it executes. A self-program
    // may also print generic TRIANGLE_FRAME lines; the chat plays those frames
    // in its own window, without opening another one.
    let publish_self = prefix == "move" || prefix == "run" || prefix == "test"
    let self_path = cfg_path(env.root, env.config.move_state_path)
    var self_state = SelfState(id = log_rel, running = true, script = script_rel)
    if (publish_self) {
        self_state_write(self_path, self_state)
    }
    let rc = run_and_capture(argv, env.root, env_vars, captured, float(timeout))
    let total_output_bytes = length(captured)
    var output_truncated = false
    let output_limit = max(1024, env.config.max_run_output_bytes)
    captured = tool_cap_text(captured, output_limit, output_truncated)
    captured = utf8_sanitize(captured)
    fwrite(log_abs, captured)
    output = captured
    if (prefix == "run" || prefix == "test") {
        // Kept for the loop-breaker: a repeated identical write is answered
        // with the latest compiler/runtime diagnostics instead of a bare
        // "already attempted" error.
        env.last_run_log = log_rel
        env.last_run_output = captured
    }
    if (publish_self) {
        self_state.running = false
        self_parse_output(captured, self_state.frames)
        self_state_write(self_path, self_state)
    }
    var note = "exit_code 0; stdout+stderr are combined in output_file; read it to verify the program's result"
    if (rc != 0) {
        note = "run FAILED with nonzero exit_code; read output_file, fix the script, and run it again before claiming success"
    } elif (publish_self && !empty(self_state.frames)) {
        note = "self-program frames are playing in the current chat window; exit_code 0; read output_file to verify output"
    }
    if (output_truncated) {
        note = "{note}; output_truncated=true (kept head and tail within max_run_output_bytes)"
    }
    var result = ToolRunJson(
        ok = rc == 0,
        script = script_rel,
        exit_code = rc,
        output_file = log_rel,
        output_bytes = total_output_bytes,
        stored_bytes = length(captured),
        truncated = output_truncated,
        note = note)
    env.log_lines |> push("{prefix}: {script_rel} -> {log_rel} (exit {rc})")
    return ToolOutcome(ok = rc == 0, content = sprint_json(result, false))
}

def private tool_read_impl(var env : ToolEnv&; rel : string; offset, limit : int) : ToolOutcome {
    // read promises a file under the workspace.  Do not follow a link out
    // of it (the final component and every parent are checked).
    if (tool_rel_has_symlink(env, rel)) return tool_error("read path contains a symlink")
    let abs = tool_abs(env, rel)
    if (rel == env.config.context_path) {
        env.read_context_this_turn = true
        // A read gives the model new information, so allow it to retry a
        // compaction that was previously rejected for lack of context.
        env.last_write_call = ""
        env.write_repeat_count = 0
    }
    var st : FStat
    if (!stat(abs, st) || !st.is_valid || st.is_dir) return tool_error("file not found: {rel}")
    if (st.size > uint64(max(1024, env.config.max_read_file_bytes))) {
        return tool_error("file is too large to read safely; max_read_file_bytes is {env.config.max_read_file_bytes}")
    }
    let file_bytes = int(st.size)
    var content = fread(abs)
    let output_limit = max(1024, env.config.max_tool_output_bytes)
    var truncated = file_bytes > output_limit
    if (offset > 0 || limit > 0) {
        // A line range is applied before the output cap, so it remains useful
        // even for files larger than one tool response.
        let lines <- split(content, "\n")
        let from = min(length(lines), max(0, offset > 0 ? offset - 1 : 0))
        let to = limit > 0 ? min(length(lines), from + limit) : length(lines)
        var selected : array<string>
        for (i in range(from, to)) {
            selected |> push(lines[i])
        }
        content = join(selected, "\n")
    }
    var cap_truncated = false
    content = tool_cap_text(content, output_limit, cap_truncated)
    truncated = truncated || cap_truncated
    content = utf8_sanitize(content)
    return ToolOutcome(ok = true,
        content = sprint_json(ToolReadJson(path = rel, content = content,
                                           file_bytes = file_bytes,
                                           returned_bytes = length(content),
                                           truncated = truncated), false))
}

def private tool_search_impl(var env : ToolEnv&; query, base_rel : string) : ToolOutcome {
    var matches : array<string>
    var truncated = false
    if (empty(query)) return tool_error("query is required")
    if (!empty(base_rel) && tool_rel_has_symlink(env, base_rel)) {
        return tool_error("search path contains a symlink")
    }
    let needle = to_lower(query)
    let start_abs = empty(base_rel) ? env.root : tool_abs(env, base_rel)
    if (!fexist(start_abs)) return tool_error("search path not found")
    var files : array<string>
    if (empty(base_rel)) {
        tool_collect_files(env.root, "", files)
    } else {
        var st : FStat
        if (stat(start_abs, st) && st.is_dir) {
            tool_collect_files(env.root, base_rel, files)
        } else {
            files |> push(base_rel)
        }
    }
    for (rel in files) {
        if (length(matches) >= env.config.search_max_results) {
            truncated = true
            break
        }
        let abs = tool_abs(env, rel)
        var st : FStat
        if (!stat(abs, st) || st.is_dir || st.size > uint64(max(1024, env.config.max_read_file_bytes))) continue
        let text = fread(abs)
        var line_no = 0
        for (line in split(text, "\n")) {
            line_no ++
            if (find(to_lower(line), needle) >= 0) {
                var shown = line
                if (length(shown) > 240) { shown = slice(shown, 0, 240) }
                matches |> push("{rel}:{line_no}: {shown}")
                if (length(matches) >= env.config.search_max_results) {
                    truncated = true
                    break
                }
            }
        }
    }
    return ToolOutcome(ok = true,
        content = sprint_json(ToolSearchJson(query = query, matches <- matches, truncated = truncated), false))
}

def private tool_skip_dir(name : string) : bool {
    return (name == ".git" || name == "build" || name == "sdk" || name == "node_modules" ||
            name == "verify" || name == "runtime" || name == "cache" || name == "runs")
}

def tool_collect_files(root, rel : string; var files : array<string>&) {
    let base = empty(rel) ? root : path_join(root, rel)
    dir(base) $(name) {
        if (name == "." || name == "..") return
        let child_rel = empty(rel) ? name : "{rel}/{name}"
        let abs = path_join(root, child_rel)
        // stat() follows links; skip them so a search cannot leave the
        // workspace through a directory/file symlink.
        var link_error : string
        if (is_symlink(abs, link_error)) return
        var st : FStat
        if (!stat(abs, st)) return
        if (st.is_dir) {
            if (!tool_skip_dir(name)) {
                tool_collect_files(root, child_rel, files)
            }
        } else {
            files |> push(child_rel)
        }
    }
}

def private tool_compile_only(var env : ToolEnv&; rel, abs : string) : bool {
    // Compile-only is part of the trusted computing base: a model script
    // must be checked under the same host profile that will execute it.
    let host = tool_host_path(env)
    if (empty(host)) return false
    let profile = tool_execution_profile(env, rel, "run")
    var argv <- [host, "-compile-only"]
    if (profile == "trusted") {
        argv |> push("-trusted-chat")
    } elif (profile == "engine") {
        argv |> push("-sandbox-engine")
    } else {
        argv |> push("-sandbox-run")
    }
    argv |> push("-script")
    argv |> push(abs)
    var captured = ""
    let noenv : array<string>
    return run_and_capture(argv, env.root, noenv, captured, 60.0) == 0
}

def private tool_repair_def_parens(text : string) : string {
    // Normalize `def main() {` to `def main {` and remove empty Python-style
    // parentheses when the body brace is on the following line.
    var src_lines <- split(text, "\n")
    for (i in range(length(src_lines))) {
        let trimmed = strip(src_lines[i])
        if (starts_with(trimmed, "def ") && find(trimmed, "() ") >= 0) {
            src_lines[i] = replace(src_lines[i], "() ", " ")
        } elif (starts_with(trimmed, "def ") && ends_with(trimmed, "()")) {
            src_lines[i] = slice(src_lines[i], 0, length(src_lines[i]) - 2)
        }
    }
    return join(src_lines, "\n")
}

def private tool_leading_spaces(text : string) : int {
    var n = 0
    peek_data(text) $(bytes) {
        while (n < length(bytes) && bytes[n] == uint8(' ')) {
            n ++
        }
    }
    return n
}

def private tool_repair_def_blocks(text : string) : string {
    // Indentation-based repair for Python-style function bodies:
    //   def main()
    //       ...
    // becomes a braced function and gets [export] when needed.
    var src_lines <- split(text, "\n")
    var out_lines : array<string>
    var i = 0
    while (i < length(src_lines)) {
        let line = src_lines[i]
        let trimmed = strip(line)
        if (!starts_with(trimmed, "def ") || find(trimmed, "\{") >= 0) {
            out_lines |> push(line)
            i ++
            continue
        }
        let base_indent = tool_leading_spaces(line)
        var header = trimmed
        if (ends_with(header, "()")) {
            header = slice(header, 0, length(header) - 2)
        }
        if (starts_with(header, "def main")) {
            var prev = ""
            for (k in range(length(out_lines))) {
                let candidate = strip(out_lines[length(out_lines) - 1 - k])
                if (!empty(candidate)) {
                    prev = candidate
                    break
                }
            }
            if (prev != "[export]") {
                out_lines |> push("[export]")
            }
        }
        out_lines |> push("{header} \{")
        i ++
        var closed = false
        while (i < length(src_lines)) {
            let body_line = src_lines[i]
            let body_trimmed = strip(body_line)
            if (!empty(body_trimmed) && tool_leading_spaces(body_line) <= base_indent) {
                out_lines |> push("\}")
                closed = true
                break
            }
            out_lines |> push(body_line)
            i ++
        }
        if (!closed) {
            out_lines |> push("\}")
        }
    }
    return join(out_lines, "\n")
}

def private tool_repair_int_flags(text : string) : string {
    // `var flag = 0` followed by `if (flag)` is a common model slip.  Turn
    // only such integer flags into explicit comparisons; boolean conditions
    // are left alone.
    var names : array<string>
    let src_lines <- split(text, "\n")
    for (line in src_lines) {
        let trimmed = strip(line)
        if (!starts_with(trimmed, "var ")) continue
        let body = strip(slice(trimmed, 4, length(trimmed)))
        let eq = find(body, "=")
        if (eq <= 0) continue
        let name = strip(slice(body, 0, eq))
        let rhs = strip(slice(body, eq + 1, length(body)))
        if ((rhs == "0" || rhs == "1") && !empty(name) &&
            find(name, " ") < 0 && find(name, ":") < 0) {
            names |> push(name)
        }
    }
    var out = text
    for (name in names) {
        out = replace(out, "if ({name})", "if ({name} != 0)")
        out = replace(out, "elif ({name})", "elif ({name} != 0)")
    }
    return out
}

def private tool_needs_math(text : string) : bool {
    if (find(text, "require math") >= 0) return false
    return (find(text, "clamp(") >= 0 || find(text, "sin(") >= 0 ||
            find(text, "cos(") >= 0 || find(text, "tan(") >= 0 ||
            find(text, "abs(") >= 0 || find(text, "sqrt(") >= 0 ||
            find(text, "pow(") >= 0 || find(text, "atan2(") >= 0 ||
            find(text, "floor(") >= 0 || find(text, "ceil(") >= 0 ||
            find(text, "round(") >= 0)
}

def private tool_with_math(text : string) : string {
    // Common local-model spelling mistakes for the math module.
    var base = replace(text, "require ../engine/math.das", "require math")
    base = replace(base, "require engine/math.das", "require math")
    if (!tool_needs_math(base)) return base
    if (find(base, "options gen2") >= 0) {
        return replace(base, "options gen2", "options gen2\nrequire math")
    }
    return "require math\n{base}"
}

def private tool_has_export_main(text : string) : bool {
    // -compile-only accepts a script with no entry point, so check the
    // export attribute separately before calling a write compile-valid.
    let src_lines <- split(text, "\n")
    for (i in range(length(src_lines))) {
        let trimmed = strip(src_lines[i])
        if (!starts_with(trimmed, "def main") || tool_leading_spaces(src_lines[i]) != 0) continue
        for (k in range(i)) {
            let prev = strip(src_lines[i - 1 - k])
            if (!empty(prev)) return prev == "[export]"
        }
        return false
    }
    return false
}

def private tool_repair_export_main(text : string) : string {
    // A model may export a helper but forget [export] on main.  Insert the
    // attribute only for a top-level braced main; Python-style main bodies are
    // handled by tool_repair_def_blocks.
    var src_lines <- split(text, "\n")
    var out_lines : array<string>
    for (line in src_lines) {
        let trimmed = strip(line)
        if (starts_with(trimmed, "def main") && find(trimmed, "\{") >= 0 &&
            tool_leading_spaces(line) == 0) {
            var prev = ""
            for (k in range(length(out_lines))) {
                let candidate = strip(out_lines[length(out_lines) - 1 - k])
                if (!empty(candidate)) {
                    prev = candidate
                    break
                }
            }
            if (prev != "[export]" && !starts_with(trimmed, "[export]")) {
                out_lines |> push("[export]")
            }
        }
        out_lines |> push(line)
    }
    return join(out_lines, "\n")
}

def private tool_repair_engine_require(text : string) : string {
    // Ordinary programs must not import the engine.  Remove the require only
    // when the code has no I3 use; the caller's compile check decides whether
    // the candidate is accepted, so a real engine game is never broken.
    if (find(text, "I3.") >= 0) return text
    let lines <- split(text, "\n")
    var kept : array<string>
    for (line in lines) {
        let t = strip(line)
        if (t == "require ../engine/api.das" || t == "require engine/api.das") continue
        kept |> push(line)
    }
    return join(kept, "\n")
}

def private tool_repair_array_syntax(text : string) : string {
    // Frequent generic-array slips.  Both rewrites are compile-gated by the
    // caller; a wrong candidate is simply not accepted.
    var out = replace(text, "= array<", ": array<")
    let names <- ["poly", "points", "arr", "verts", "vertices", "items", "values", "a"]
    for (name in names) {
        out = replace(out, "{name}.length", "length({name})")
    }
    return out
}

def private tool_repair_das_variants(text : string; var candidates : array<string>&) {
    //! Candidates for frequent local-model escaping/syntax slips.  The
    //! caller accepts one only when the original does not compile and that
    //! candidate does, so valid agent code is never rewritten.
    let base = tool_with_math(text)
    let quotes = replace(base, "\\\"", "\"")
    let basic = tool_repair_export_main(tool_repair_def_blocks(tool_repair_def_parens(replace(quotes, "+++", "++"))))
    let basic_nl = tool_repair_export_main(tool_repair_def_blocks(tool_repair_def_parens(replace(replace(quotes, "\\\\n", "\\n"), "+++", "++"))))
    let aggressive = tool_repair_export_main(tool_repair_def_blocks(tool_repair_def_parens(replace(replace(quotes, "\\n", "\n"), "+++", "++"))))
    let syntax_only = tool_repair_export_main(tool_repair_def_blocks(tool_repair_def_parens(replace(base, "+++", "++"))))
    let newline_only = tool_repair_export_main(tool_repair_def_blocks(tool_repair_def_parens(replace(replace(base, "\\n", "\n"), "+++", "++"))))
    // Prefer the least invasive repair that compiles.  basic_nl fixes the
    // common double-escaped newline without touching other string content.
    candidates |> push(basic_nl)
    candidates |> push(tool_repair_array_syntax(basic_nl))
    candidates |> push(tool_repair_engine_require(basic_nl))
    candidates |> push(tool_repair_engine_require(tool_repair_array_syntax(basic_nl)))
    candidates |> push(tool_repair_int_flags(basic_nl))
    candidates |> push(tool_repair_array_syntax(tool_repair_int_flags(basic_nl)))
    candidates |> push(tool_repair_engine_require(tool_repair_int_flags(basic_nl)))
    candidates |> push(basic)
    candidates |> push(tool_repair_array_syntax(basic))
    candidates |> push(tool_repair_engine_require(basic))
    candidates |> push(tool_repair_int_flags(basic))
    candidates |> push(aggressive)
    candidates |> push(tool_repair_int_flags(aggressive))
    candidates |> push(syntax_only)
    candidates |> push(newline_only)
}

def private tool_undo_save(var env : ToolEnv&; rel : string; existed : bool; content : string) {
    // One-level snapshot, written by the host (never through tool_execute).
    var state = ToolUndoState(path = rel, existed = existed,
                              content = existed ? content : "")
    let abs = cfg_path(env.root, env.config.undo_path)
    mkdir_rec(dir_name(abs))
    fwrite(abs, sprint_json(state, false))
}

def private tool_context_old_count(ctx : ChatContext; turn_user_text : string) : int {
    var start = -1
    if (!empty(turn_user_text)) {
        for (i in range(length(ctx.messages))) {
            if (ctx.messages[i].role == "user" && ctx.messages[i].content == turn_user_text) {
                start = i
            }
        }
    }
    if (start < 0) {
        for (i in range(length(ctx.messages))) {
            if (ctx.messages[i].role == "user") {
                start = i
            }
        }
    }
    return start >= 0 ? start : length(ctx.messages)
}

def private tool_context_edit_impl(var env : ToolEnv&; arguments : string) : ToolOutcome {
    // Incremental self-edit: the model changes only the old messages/memory
    // it wants to improve; the host still owns the live turn and the file.
    if (!empty(env.last_context_edit_call) && arguments == env.last_context_edit_call) {
        env.context_edit_repeat_count ++
        return tool_error("identical context_edit call was already attempted {env.context_edit_repeat_count} time(s) in this turn; change the edit instead of repeating it")
    }
    env.last_context_edit_call = arguments
    env.context_edit_repeat_count = 0
    var edit_args = ContextEditArgs()
    if (!sscan_json(arguments, edit_args)) {
        return tool_error("context_edit arguments are not valid JSON")
    }
    var raw = tool_json_string(arguments)
    if (raw == null) return tool_error("context_edit arguments are not valid JSON")
    let has_memory = key_exists(raw, "memory")
    let has_append_memory = key_exists(raw, "append_memory")
    let has_messages = key_exists(raw, "messages")
    let has_edits = key_exists(raw, "edits")
    delete_json(raw)
    if (!has_memory && !has_append_memory && !has_messages && !has_edits) {
        return tool_error("context_edit needs memory, append_memory, messages, or edits")
    }
    let rel = env.config.context_path
    if (tool_rel_has_symlink(env, rel)) {
        return tool_error("context path contains a symlink")
    }
    let abs = tool_abs(env, rel)
    let old_exists = fexist(abs)
    var old_content = ""
    if (old_exists) {
        old_content = fread(abs)
    }
    var current_err = ""
    let current = ctx_load(abs, current_err)
    if (!empty(current_err)) {
        return tool_error("cannot load context: {current_err}")
    }
    let old_count = tool_context_old_count(current, env.turn_user_text)
    var proposed = ChatContext(memory = has_memory ? edit_args.memory : current.memory)
    if (has_append_memory) {
        if (empty(proposed.memory)) {
            proposed.memory = edit_args.append_memory
        } else {
            proposed.memory = "{proposed.memory} {edit_args.append_memory}"
        }
    }
    let replace_history = has_messages || has_edits
    var base_messages : array<ChatMessage>
    if (has_messages) {
        for (msg in edit_args.messages) {
            base_messages |> push_clone(msg)
        }
    } else {
        for (i in range(old_count)) {
            base_messages |> push_clone(current.messages[i])
        }
    }
    if (has_edits) {
        let base_count = length(base_messages)
        var touched : array<bool>
        var removed : array<bool>
        var new_content : array<string>
        for (i in range(base_count)) {
            touched |> push(false)
            removed |> push(false)
            new_content |> push(base_messages[i].content)
        }
        for (edit in edit_args.edits) {
            if (edit.index < 0 || edit.index >= base_count) {
                return tool_error("context_edit index {edit.index} is outside editable history (0..{base_count - 1}); the live turn is host-managed")
            }
            if (touched[edit.index]) {
                return tool_error("context_edit index {edit.index} is edited more than once")
            }
            touched[edit.index] = true
            if (edit.remove) {
                removed[edit.index] = true
            } else {
                new_content[edit.index] = edit.content
            }
        }
        for (i in range(base_count)) {
            if (!removed[i]) {
                var msg = ChatMessage(role = base_messages[i].role,
                    content = new_content[i],
                    name = base_messages[i].name,
                    tool_call_id = base_messages[i].tool_call_id)
                for (tc in base_messages[i].tool_calls) {
                    msg.tool_calls |> push_clone(tc)
                }
                proposed.messages |> push_clone(msg)
            }
        }
    } else {
        for (msg in base_messages) {
            proposed.messages |> push_clone(msg)
        }
    }
    var merge_err = ""
    if (!ctx_compact_merge(proposed, current, env.turn_user_text,
                           replace_history,
                           env.config.max_context_storage_messages,
                           env.config.max_context_storage_chars, merge_err)) {
        return tool_error("context edit rejected: {merge_err}")
    }
    if (proposed.memory == current.memory && ctx_messages_same(proposed.messages, current.messages)) {
        return tool_error("context is unchanged; change memory or edit/remove old messages")
    }
    let context_edited = replace_history && !ctx_messages_same(proposed.messages, current.messages)
    env.log_lines |> push("context edit: {ctx_size_chars(current)} -> {ctx_size_chars(proposed)} chars, {length(current.messages)} -> {length(proposed.messages)} messages")
    if (context_edited && old_exists) {
        let backup = path_join(cfg_path(env.root, env.config.runs_dir),
                               "context-before-compact.json")
        mkdir_rec(dir_name(backup))
        if (fwrite(backup, old_content)) {
            env.log_lines |> push("context backup: {backup}")
        }
    }
    let content_to_write = sprint_json(proposed, false)
    mkdir_rec(dir_name(abs))
    if (!fwrite(abs, content_to_write)) return tool_error("cannot write {rel}")
    env.log_lines |> push("write: {rel} ({length(content_to_write)} bytes)")
    tool_undo_save(env, rel, old_exists, old_content)
    return ToolOutcome(
        ok = true,
        content = sprint_json(ToolContextEditJson(
            path = rel,
            chars = ctx_size_chars(proposed),
            messages = length(proposed.messages),
            memory = proposed.memory,
            note = context_edited ? "context edited; live turn preserved" : "context memory updated"), false),
        wrote_context = true)
}

def private tool_write_impl(var env : ToolEnv&; rel, content : string) : ToolOutcome {
    if (!tool_write_allowed(env, rel)) return tool_error("write path is protected")
    if (tool_rel_has_symlink(env, rel)) {
        return tool_error("write path contains a symlink")
    }
    if (rel == env.config.undo_path) return tool_error("undo record is host-managed")
    let write_limit = max(1024, env.config.max_write_bytes)
    if (length(content) > write_limit) {
        return tool_error("write content is too large: {length(content)} bytes; max_write_bytes is {env.config.max_write_bytes}")
    }
    if (rel == "chat/context.json" && env.config.context_path != "chat/context.json") {
        return tool_error("wrong memory path; the configured context file is {env.config.context_path}")
    }
    if (rel == "chat/reminder.das" && env.config.reminder_path != "chat/reminder.das") {
        return tool_error("wrong reminder path; the configured reminder file is {env.config.reminder_path}")
    }
    let abs = tool_abs(env, rel)
    // Capture the pre-write version before any compile-repair rewrite, so
    // undo restores what the user/model had before this call.
    let old_exists = fexist(abs)
    var old_content = ""
    if (old_exists) {
        old_content = fread(abs)
    }
    var content_to_write = content
    var compile_checked = false
    var compile_ok = true
    var context_compacted = false
    if (rel == env.config.context_path) {
        var parsed = ChatContext()
        var err : string
        if (!ctx_parse(content, parsed, err)) {
            return tool_error("context edit rejected: {err}")
        }
        // A memory-only object keeps all stored messages.  If the messages
        // Explicit compaction can replace old history.  Do not make a weak
        // local model read the entire file before it may write: the host
        // still requires a real memory summary, preserves the live turn,
        // and keeps a backup.  Instead, warn when the model compacts
        // messages it could not see in the request view.
        let replace_messages = ctx_has_messages_key(content)
        var current_err = ""
        let current = ctx_load(abs, current_err)
        if (replace_messages && !env.read_context_this_turn && length(current.messages) > 0) {
            var view = ctx_request_view(current,
                env.config.max_context_messages, env.config.max_context_chars)
            let hidden_raw = length(current.messages) - length(view.messages)
            if (hidden_raw > 0) {
                env.log_lines |> push("context compaction warning: {hidden_raw} old messages were hidden from the request view; summary may be incomplete")
            }
        }
        var merge_err = ""
        if (!ctx_compact_merge(parsed, current, env.turn_user_text,
                               replace_messages,
                               env.config.max_context_storage_messages,
                               env.config.max_context_storage_chars, merge_err)) {
            return tool_error("context edit rejected: {merge_err}")
        }
        if (parsed.memory == current.memory && ctx_messages_same(parsed.messages, current.messages)) {
            return tool_error("context is unchanged; put the fact to remember into memory or shorten messages")
        }
        context_compacted = replace_messages && !ctx_messages_same(parsed.messages, current.messages)
        if (replace_messages) {
            env.log_lines |> push("context edit: {ctx_size_chars(current)} -> {ctx_size_chars(parsed)} chars, {length(current.messages)} -> {length(parsed.messages)} messages")
        } else {
            env.log_lines |> push("context memory edit: {ctx_size_chars(current)} -> {ctx_size_chars(parsed)} chars")
        }
        if (context_compacted && old_exists) {
            let backup = path_join(cfg_path(env.root, env.config.runs_dir),
                                   "context-before-compact.json")
            mkdir_rec(dir_name(backup))
            if (fwrite(backup, old_content)) {
                env.log_lines |> push("context backup: {backup}")
            }
        }
        content_to_write = sprint_json(parsed, false)
    }
    mkdir_rec(dir_name(abs))
    if (!fwrite(abs, content_to_write)) return tool_error("cannot write {rel}")
    env.log_lines |> push("write: {rel} ({length(content_to_write)} bytes)")
    if (ends_with(to_lower(rel), ".das") && rel != env.config.reminder_path) {
        // Accept an automatic repair only when it turns a non-compiling
        // agent-written file into a compiling one.  This handles doubled
        // JSON escapes and a few recurring syntax slips without masking
        // real errors, which still go through run/read diagnostics.
        compile_checked = true
        if (!tool_compile_only(env, rel, abs) || !tool_has_export_main(content_to_write)) {
            compile_ok = false
            var candidates : array<string>
            tool_repair_das_variants(content_to_write, candidates)
            var repaired_ok = false
            var normalized = ""
            for (candidate in candidates) {
                if (candidate == content_to_write || !fwrite(abs, candidate)) continue
                if (empty(normalized)) {
                    normalized = candidate
                }
                if (tool_compile_only(env, rel, abs) && tool_has_export_main(candidate)) {
                    content_to_write = candidate
                    repaired_ok = true
                    compile_ok = true
                    env.log_lines |> push("write: repaired escaping/syntax in {rel}")
                    break
                }
            }
            if (!repaired_ok) {
                if (!empty(normalized)) {
                    // Keep the least-invasive normalization even when other
                    // errors remain.  Otherwise the model keeps seeing its
                    // own broken escaping and never reaches the real
                    // compiler diagnostics.
                    content_to_write = normalized
                    fwrite(abs, content_to_write)
                    env.log_lines |> push("write: normalized escaping/syntax in {rel}; compile errors remain")
                } else {
                    fwrite(abs, content_to_write)
                }
            }
        }
    }
    if (rel == env.config.reminder_path) {
        // A broken reminder would poison every following turn.  Validate it
        // immediately; the model gets the log path, not inline run output.
        var check_output = ""
        var check = tool_run_script(env, rel, [], "reminder-check", check_output,
                                    env.config.reminder_timeout_seconds)
        if (!check.ok && find(content_to_write, "\\\"") >= 0) {
            // Local models sometimes double-escape quotes inside the JSON
            // tool argument.  If replacing \" with " makes a valid
            // reminder, accept that form; otherwise keep the original.
            let normalized = replace(content_to_write, "\\\"", "\"")
            if (normalized != content_to_write && fwrite(abs, normalized)) {
                content_to_write = normalized
                check = tool_run_script(env, rel, [], "reminder-check", check_output,
                                        env.config.reminder_timeout_seconds)
                if (check.ok) {
                    env.log_lines |> push("reminder overescaped quotes normalized")
                }
            }
        }
        if (!check.ok) {
            return tool_error("reminder file was written but validation failed; read its output_file and fix the reminder: {check.content}")
        }
    }
    tool_undo_save(env, rel, old_exists, old_content)
    let is_context = rel == env.config.context_path
    var note = "written"
    if (is_context) {
        note = context_compacted ? "context edited; live turn preserved; continue the user's task now" : "context memory updated"
    } elif (compile_checked) {
        note = compile_ok ? "written; compile check passed; run it and read output_file before reporting" : "written but compile errors remain; run it, read output_file, and fix the errors"
    }
    var updated_memory = ""
    if (is_context) {
        var parsed_now = ChatContext()
        var parse_err = ""
        if (ctx_parse(content_to_write, parsed_now, parse_err)) {
            updated_memory = parsed_now.memory
        }
    }
    return ToolOutcome(
        ok = true,
        content = sprint_json(ToolWriteJson(path = rel, bytes = length(content_to_write),
                                            note = note,
                                            compile_checked = compile_checked,
                                            compile_ok = compile_ok,
                                            memory = updated_memory), false),
        wrote_context = is_context)
}

def private tool_undo_impl(var env : ToolEnv&) : ToolOutcome {
    let undo_abs = cfg_path(env.root, env.config.undo_path)
    if (!fexist(undo_abs)) return tool_error("nothing to undo in this workspace")
    var state = ToolUndoState()
    if (!sscan_json(fread(undo_abs), state) || empty(state.path)) {
        return tool_error("undo record is invalid; no file was changed")
    }
    var rel : string
    var perr : string
    if (!tool_safe_rel(state.path, rel, perr)) return tool_error(perr)
    if (!tool_write_allowed(env, rel)) return tool_error("undo path is protected")
    if (tool_rel_has_symlink(env, rel)) return tool_error("undo path contains a symlink")
    if (length(state.content) > max(1024, env.config.max_write_bytes)) {
        return tool_error("undo content is too large to restore safely")
    }
    let abs = tool_abs(env, rel)
    var note = "previous version restored"
    if (!state.existed) {
        if (fexist(abs)) remove(abs)
        env.log_lines |> push("undo: removed newly created {rel}")
        note = "newly created file removed"
    } else {
        var restored = state.content
        if (rel == env.config.context_path) {
            // Keep the live conversation exactly like a normal context edit.
            var parsed = ChatContext()
            var err : string
            if (!ctx_parse(state.content, parsed, err)) {
                return tool_error("undo context is invalid: {err}")
            }
            let current = ctx_load(abs, err)
            parsed.messages := current.messages
            if (empty(parsed.memory) && !empty(current.memory)) {
                parsed.memory = current.memory
            }
            restored = sprint_json(parsed, false)
        }
        // For a reminder, validate before accepting the restored version and
        // put the current file back if it would break every following turn.
        var previous_exists = fexist(abs)
        var previous = previous_exists ? fread(abs) : ""
        mkdir_rec(dir_name(abs))
        if (!fwrite(abs, restored)) return tool_error("cannot restore {rel}")
        if (rel == env.config.reminder_path) {
            var check_output = ""
            let check = tool_run_script(env, rel, [], "reminder-check", check_output,
                                        env.config.reminder_timeout_seconds)
            if (!check.ok) {
                if (previous_exists) {
                    fwrite(abs, previous)
                } else {
                    remove(abs)
                }
                return tool_error("undo reminder failed validation; the current reminder was kept: {check.content}")
            }
        }
        env.log_lines |> push("undo: restored {rel}")
    }
    // One level only: the snapshot is consumed, so a repeated undo cannot
    // oscillate between versions.
    if (fexist(undo_abs)) remove(undo_abs)
    env.last_write_call = ""
    env.write_repeat_count = 0
    var compile_checked = false
    var compile_ok = true
    if (state.existed && ends_with(to_lower(rel), ".das") && rel != env.config.reminder_path) {
        compile_checked = true
        compile_ok = tool_compile_only(env, rel, abs) && tool_has_export_main(state.content)
    }
    return ToolOutcome(
        ok = true,
        content = sprint_json(ToolWriteJson(path = rel, bytes = length(state.content),
                                            note = note, compile_checked = compile_checked,
                                            compile_ok = compile_ok), false))
}

def private tool_open_impl(var env : ToolEnv&; rel : string) : ToolOutcome {
    if (tool_rel_has_symlink(env, rel)) return tool_error("open path contains a symlink")
    let abs = tool_abs(env, rel)
    if (!fexist(abs)) return tool_error("file not found: {rel}")
    env.opened_paths |> push(rel)
    env.log_lines |> push("open: {rel}")
    return ToolOutcome(
        ok = true,
        content = sprint_json(ToolOpenJson(path = rel,
            note = "shown in the user's viewer; contents are not inlined"), false),
        opened_path = rel)
}

def tool_extract_move_prefix(text : string; var code : string&; var rest : string&) : bool {
    //! Some local models spell a direct tool call as text:
    //!     move(for (i in range(4)) { triangle(...) } )
    //! The balanced-parenthesis scan is string-aware, so code may contain
    //! text with parentheses.  `rest` is any prose after the call.  The
    //! normal API tool_calls path remains preferred.
    code = ""
    rest = ""
    let trimmed = strip(text)
    if (!starts_with(trimmed, "move")) return false
    var open = -1
    var close = -1
    peek_data(trimmed) $(bytes) {
        let n = length(bytes)
        var i = 4
        while (i < n) {
            let c = int(bytes[i])
            if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
                i ++
                continue
            }
            if (c != '(') return
            open = i
            break
        }
        if (open < 0) return
        var depth = 0
        var in_string = false
        var escaped = false
        var j = open
        while (j < n) {
            let c = int(bytes[j])
            if (in_string) {
                if (escaped) {
                    escaped = false
                } elif (c == '\\') {
                    escaped = true
                } elif (c == '"') {
                    in_string = false
                }
            } else {
                if (c == '"') {
                    in_string = true
                } elif (c == '(') {
                    depth ++
                } elif (c == ')') {
                    depth --
                    if (depth == 0) {
                        close = j
                        break
                    }
                }
            }
            j ++
        }
    }
    if (open < 0 || close < 0) return false
    code = strip(slice(trimmed, open + 1, close))
    rest = strip(slice(trimmed, close + 1))
    return !empty(code)
}

def tool_extract_move_text(text : string; var code : string&) : bool {
    //! Strict form: the whole message is exactly one move(...) call.
    var rest = ""
    if (!tool_extract_move_prefix(text, code, rest)) return false
    return empty(rest)
}

def tool_make_text_move_call(code, id : string) : ToolCall {
    var call = ToolCall(id = id, _type = "function")
    call._function.name = "move"
    call._function.arguments = sprint_json(ToolMoveRequest(code = code), false)
    return call
}

def private tool_move_impl(var env : ToolEnv&; code : string) : ToolOutcome {
    //! Execute a short agent-written daslang program.  It calls triangle()
    //! or frame(...) for each pose; the tool owns the protocol and file.
    if (empty(code)) return tool_error("move code is required")
    if (length(code) > 32768) return tool_error("move code is too long")
    let rel = path_join(env.config.runs_dir, "self_move.das")
    if (tool_rel_has_symlink(env, rel)) {
        return tool_error("move path contains a symlink")
    }
    let abs = cfg_path(env.root, rel)
    mkdir_rec(dir_name(abs))
    let wrapper = ("options gen2\n" +
        "require math\n\n" +
        "def emit(seconds, x1, y1, x2, y2, x3, y3, r, g, b : float) \{\n" +
        "    print(\"TRIANGLE_FRAME \{seconds\} \{x1\} \{y1\} \{x2\} \{y2\} \{x3\} \{y3\} \{r\} \{g\} \{b\}\n\")\n" +
        "\}\n\n" +
        "def triangle(seconds, cx, cy, size, angle, r, g, b : float) \{\n" +
        "    let c = cos(angle)\n" +
        "    let s = sin(angle)\n" +
        "    let ax = -0.5 * size\n" +
        "    let ay = 0.333333 * size\n" +
        "    let bx = 0.5 * size\n" +
        "    let by = 0.333333 * size\n" +
        "    let dx = 0.0\n" +
        "    let dy = -0.666667 * size\n" +
        "    emit(seconds,\n" +
        "        cx + ax * c - ay * s, cy + ax * s + ay * c,\n" +
        "        cx + bx * c - by * s, cy + bx * s + by * c,\n" +
        "        cx + dx * c - dy * s, cy + dx * s + dy * c,\n" +
        "        r, g, b)\n" +
        "\}\n\n" +
        "def frame(seconds, x1, y1, x2, y2, x3, y3, r, g, b : float) \{\n" +
        "    emit(seconds, x1, y1, x2, y2, x3, y3, r, g, b)\n" +
        "\}\n\n" +
        "[export]\n" +
        "def main \{\n" +
        code + "\n" +
        "\}\n")
    if (!fwrite(abs, wrapper)) return tool_error("cannot write move program")
    var run_output : string
    let run_outcome = tool_run_script(env, rel, [], "move", run_output)
    var info = ToolRunInfo()
    let decoded = sscan_json(run_outcome.content, info)
    let self_path = cfg_path(env.root, env.config.move_state_path)
    var state = SelfState()
    var state_error = ""
    let have_state = self_state_read(self_path, state, state_error)
    let frame_count = have_state ? length(state.frames) : 0
    let rc = decoded ? info.exit_code : 1
    if (!run_outcome.ok || rc != 0) {
        // Failed direct code is not played.  Give the model the compiler or
        // runtime error immediately, without a separate read tool call.
        if (have_state) {
            state.id = "{state.id}:failed"
            state.frames |> clear()
            self_state_write(self_path, state)
        }
        var details = utf8_sanitize(run_output)
        if (length(details) > 1200) {
            details = slice(details, 0, 1200) + "..."
        }
        return tool_error("move program failed (exit {rc}): {details}")
    }
    if (frame_count == 0) {
        return tool_error("move program ran but did not call triangle(...) or frame(...)")
    }
    if (!self_frames_animated(state.frames)) {
        state.id = "{state.id}:static"
        state.frames |> clear()
        self_state_write(self_path, state)
        return tool_error("move program produced {frame_count} identical frames; animate by changing cx/cy/angle/vertices over time")
    }
    return ToolOutcome(ok = true,
        content = sprint_json(ToolMoveJson(
            ok = true,
            exit_code = 0,
            frames = frame_count,
            note = "the code ran; its frames are playing in this chat window and lips are hidden"), false))
}

def tool_execute(var env : ToolEnv&; call : ToolCall) : ToolOutcome {
    var args = tool_json_string(call._function.arguments)
    if (args == null) return tool_error("invalid tool arguments JSON")
    let name = call._function.name
    var outcome = ToolOutcome()
    if (name == "context_edit") {
        outcome = tool_context_edit_impl(env, call._function.arguments)
        delete_json(args)
        return outcome
    } elif (name == "read") {
        var rel : string
        var perr : string
        var raw = args?["path"] ?? ""
        var normalized_read : string
        if (tool_normalize_script_arg(raw, normalized_read)) {
            raw = normalized_read
            env.log_lines |> push("read: normalized command line to path {raw}")
        }
        if (!tool_safe_rel(raw, rel, perr)) {
            outcome = tool_error(perr)
        } else {
            outcome = tool_read_impl(env, rel, args?["offset"] ?? 0, args?["limit"] ?? 0)
        }
    } elif (name == "search") {
        let query = args?["query"] ?? ""
        let base_raw = args?["path"] ?? ""
        var rel = ""
        var perr = ""
        if (!empty(base_raw) && !tool_safe_rel(base_raw, rel, perr)) {
            outcome = tool_error(perr)
        } else {
            outcome = tool_search_impl(env, query, rel)
        }
    } elif (name == "write") {
        if (!empty(env.last_write_call) && call._function.arguments == env.last_write_call) {
            // Repeating byte-identical write arguments cannot produce a new
            // result.  Answer with the latest diagnostics so the next round
            // has new information, not just a bare rejection.
            env.write_repeat_count ++
            env.log_lines |> push("write: rejected identical repeated call")
            var diagnostic_truncated = false
            let diagnostic = tool_cap_text(env.last_run_output, 1800, diagnostic_truncated)
            var message = "identical write call was already attempted {env.write_repeat_count} time(s) in this turn; change path/content instead of repeating it"
            if (!empty(env.last_run_log)) {
                message = "{message}. Last run log: {env.last_run_log}"
            }
            if (!empty(diagnostic)) {
                message = "{message}\nLatest compiler/runtime output:\n{diagnostic}"
            }
            outcome = tool_error(message)
            delete_json(args)
            return outcome
        }
        env.last_write_call = call._function.arguments
        env.write_repeat_count = 0
        var rel : string
        var perr : string
        var raw = args?["path"] ?? ""
        var write_content = args?["content"] ?? ""
        if (empty(raw) && !empty(write_content)) {
            // Some local models wrap a tool result-shaped object into the
            // content string and forget the required path argument.  Recover
            // only an explicit {path, content} object; the recovered path
            // still goes through all normal safety checks.
            var wrapped = tool_json_string(write_content)
            if (wrapped != null) {
                let wrapped_path = wrapped?["path"] ?? ""
                let wrapped_content = wrapped?["content"] ?? ""
                if (!empty(wrapped_path) && !empty(wrapped_content)) {
                    raw = wrapped_path
                    write_content = wrapped_content
                    env.log_lines |> push("write: recovered path/content from nested JSON arguments")
                }
                delete_json(wrapped)
            }
        }
        if (!tool_safe_rel(raw, rel, perr)) {
            outcome = tool_error(perr)
        } else {
            outcome = tool_write_impl(env, rel, write_content)
        }
    } elif (name == "undo") {
        outcome = tool_undo_impl(env)
    } elif (name == "open") {
        var rel : string
        var perr : string
        let raw = args?["path"] ?? ""
        if (!tool_safe_rel(raw, rel, perr)) {
            outcome = tool_error(perr)
        } else {
            outcome = tool_open_impl(env, rel)
        }
    } elif (name == "move") {
        outcome = tool_move_impl(env, args?["code"] ?? "")
    } elif (name == "run") {
        var rel : string
        var perr : string
        var raw = args?["path"] ?? ""
        var normalized_run : string
        if (tool_normalize_script_arg(raw, normalized_run)) {
            raw = normalized_run
            env.log_lines |> push("run: normalized command line to path {raw}")
        }
        if (!tool_safe_rel(raw, rel, perr)) {
            outcome = tool_error(perr)
        } else {
            var script_args : array<string>
            if (key_exists(args, "args")) {
                let av = args?["args"]
                if (av != null && av.value is _array) {
                    for (item in av.value as _array) {
                        if (item != null && item.value is _string) {
                            script_args |> push(item.value as _string)
                        }
                    }
                }
            }
            var ignored : string
            outcome = tool_run_script(env, rel, script_args, "run", ignored)
        }
    } elif (name == "test") {
        var rel = env.config.test_path
        var raw = args?["path"] ?? ""
        var normalized_test : string
        if (tool_normalize_script_arg(raw, normalized_test)) {
            raw = normalized_test
            env.log_lines |> push("test: normalized command line to path {raw}")
        }
        if (!empty(raw)) {
            var perr : string
            if (!tool_safe_rel(raw, rel, perr)) {
                outcome = tool_error(perr)
                delete_json(args)
                return outcome
            }
            if (!fexist(tool_abs(env, rel))) {
                outcome = tool_error("test script not found: {rel}; call test with no path to run the configured default {env.config.test_path}")
                delete_json(args)
                return outcome
            }
        }
        var ignored : string
        outcome = tool_run_script(env, rel, ["test"], "test", ignored)
    } else {
        outcome = tool_error("unknown tool: {name}")
    }
    delete_json(args)
    return outcome
}

def tool_definitions() : array<Tool> {
    var tools : array<Tool>
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "read",
        description = "Read a UTF-8 text file under the workspace. Optional 1-based offset and line limit.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"path\":\{\"type\":\"string\"\},\"offset\":\{\"type\":\"integer\"\},\"limit\":\{\"type\":\"integer\"\}\},\"required\":[\"path\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "search",
        description = "Case-insensitive text search. Returns path:line: text matches.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"query\":\{\"type\":\"string\"\},\"path\":\{\"type\":\"string\",\"description\":\"optional file or directory\"\}\},\"required\":[\"query\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "write",
        description = "Create or overwrite a model-writable file: scripts/<name> for ordinary sandboxed programs (including the configured reminder when it lives there), games/<name> for sandboxed engine games, or the configured context JSON. Protected project sources are read-only.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"path\":\{\"type\":\"string\"\},\"content\":\{\"type\":\"string\"\}\},\"required\":[\"path\",\"content\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "context_edit",
        description = "Edit Triangle's own context file without rewriting JSON. Use for small self-edits: append_memory adds a prompt note; edits with index+content shortens/rephrases one old message and edits with index+remove=true removes one; messages replaces all old completed user/assistant turns. Indices are 0-based in stored old history; the current turn is host-managed. If messages and edits are combined, edits apply to the supplied messages array. Use only the fields you need.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"memory\":\{\"type\":\"string\",\"description\":\"full replacement memory\"\},\"append_memory\":\{\"type\":\"string\",\"description\":\"text to append to current memory\"\},\"messages\":\{\"type\":\"array\",\"items\":\{\"type\":\"object\",\"properties\":\{\"role\":\{\"type\":\"string\",\"enum\":[\"user\",\"assistant\"]\},\"content\":\{\"type\":\"string\"\}\},\"required\":[\"role\",\"content\"]\}\},\"edits\":\{\"type\":\"array\",\"items\":\{\"type\":\"object\",\"properties\":\{\"index\":\{\"type\":\"integer\"\},\"content\":\{\"type\":\"string\"\},\"remove\":\{\"type\":\"boolean\"\}\},\"required\":[\"index\"]\}\}\}\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "undo",
        description = "Restore the previous version of the last file changed by write (one level). Use after a bad overwrite. For a newly created file, undo removes it.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\}\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "open",
        description = "Show a file in the user's viewer. The contents are not returned to the model.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"path\":\{\"type\":\"string\"\}\},\"required\":[\"path\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "move",
        description = "Execute a short agent-written daslang program to move Triangle's own body in this same chat window. No shell and no new window; lips are hidden while it runs and plays. The code calls triangle(seconds,cx,cy,size,angle,r,g,b) for each pose: center/size/color are 0..1 (size is width), angle is radians. Use loops and math to create the motion yourself. An explicit frame(seconds,x1,y1,x2,y2,x3,y3,r,g,b) is also available.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"code\":\{\"type\":\"string\",\"description\":\"daslang statements using frame()\"\}\},\"required\":[\"code\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "run",
        description = "Run one .das script with daslang, no shell and no new window. path must be a workspace-relative .das file only (for example broken.das), never the daslang executable or a command line. Output is saved to a log file; only its path is returned. Optional args array.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"path\":\{\"type\":\"string\"\},\"args\":\{\"type\":\"array\",\"items\":\{\"type\":\"string\"\}\}\},\"required\":[\"path\"]\}")))
    tools |> push(Tool(_type = "function", _function = FunctionDef(
        name = "test",
        description = "Run the configured default test. Call with an empty object and no path unless the user names a specific .das test file. Do not invent a path. Output is saved to a log file.",
        parameters = "\{\"type\":\"object\",\"properties\":\{\"path\":\{\"type\":\"string\",\"description\":\"optional .das test file\"\}\}\}")))
    return <- tools
}
