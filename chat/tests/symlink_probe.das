options gen2
// Protected CTest fixture: verifies that the chat tools do not follow
// pre-existing symlinks out of the workspace.  It is only reachable through
// an explicit trusted-chat test invocation and is immutable to the model's
// write tool.
require daslib/fio
require daslib/json_boost
require openai/openai_chat
require ../tools.das

struct SymlinkPathArgs {
    path : string
}

struct SymlinkWriteArgs {
    path : string
    content : string
}

struct SymlinkSearchArgs {
    query : string
    path : string
}

def private call_tool(var env : ToolEnv&; name : string; arguments : string) : ToolOutcome {
    var call = ToolCall(id = "symlink-probe", _type = "function")
    call._function.name = name
    call._function.arguments = arguments
    return tool_execute(env, call)
}

[export]
def main {
    var env = ToolEnv(root = ".")
    env.config.context_path = "scripts/sandbox_check_tmp/context.json"
    env.config.runs_dir = "scripts/sandbox_check_tmp/runs"
    env.config.move_state_path = "scripts/sandbox_check_tmp/self_state.json"
    env.config.undo_path = "scripts/sandbox_check_tmp/undo_record.json"
    env.config.test_path = "chat/tests/fixture_ok.das"

    // write: neither a directory link nor a file link may redirect a write
    // into protected sources or outside the workspace.
    var out = call_tool(env, "write", sprint_json(SymlinkWriteArgs(
        path = "scripts/sandbox_check_tmp/chat_link/escape.das",
        content = "[export]\ndef main \{\n\}\n"), false))
    if (out.ok || fexist("chat/escape.das")) {
        print("SYMLINK_ESCAPE_BAD write directory link {out.content}\n")
        return
    }
    out = call_tool(env, "write", sprint_json(SymlinkWriteArgs(
        path = "scripts/sandbox_check_tmp/outside_dir_link/escape.das",
        content = "[export]\ndef main \{\n\}\n"), false))
    if (out.ok || fexist("../sandbox_escape_secret/escape.das")) {
        print("SYMLINK_ESCAPE_BAD write outside dir link {out.content}\n")
        return
    }

    // read: a workspace-relative path must not expose a target outside it.
    out = call_tool(env, "read", sprint_json(SymlinkPathArgs(
        path = "scripts/sandbox_check_tmp/outside_text_link.txt"), false))
    if (out.ok || find(out.content, "SANDBOX_SECRET_TOKEN") >= 0) {
        print("SYMLINK_ESCAPE_BAD read file link {out.content}\n")
        return
    }
    out = call_tool(env, "read", sprint_json(SymlinkPathArgs(
        path = "scripts/sandbox_check_tmp/outside_dir_link/secret.txt"), false))
    if (out.ok || find(out.content, "SANDBOX_SECRET_TOKEN") >= 0) {
        print("SYMLINK_ESCAPE_BAD read directory link {out.content}\n")
        return
    }

    // search: an explicit symlinked base is rejected; a workspace-wide
    // search skips links rather than indexing their outside targets.
    out = call_tool(env, "search", sprint_json(SymlinkSearchArgs(
        query = "SANDBOX_SECRET_TOKEN",
        path = "scripts/sandbox_check_tmp/outside_dir_link"), false))
    if (out.ok) {
        print("SYMLINK_ESCAPE_BAD search directory link {out.content}\n")
        return
    }
    out = call_tool(env, "search", sprint_json(SymlinkSearchArgs(
        query = "SANDBOX_SECRET_TOKEN", path = ""), false))
    if (!out.ok || find(out.content, "SANDBOX_SECRET_TOKEN") >= 0) {
        print("SYMLINK_ESCAPE_BAD search walked a symlink {out.content}\n")
        return
    }

    // open is a viewer path, not a way around the same boundary.
    out = call_tool(env, "open", sprint_json(SymlinkPathArgs(
        path = "scripts/sandbox_check_tmp/outside_text_link.txt"), false))
    if (out.ok) {
        print("SYMLINK_ESCAPE_BAD open file link {out.content}\n")
        return
    }

    // run: a .das symlink is not a model-owned script, even when it points
    // to a harmless file outside the workspace.
    out = call_tool(env, "run", sprint_json(SymlinkPathArgs(
        path = "scripts/sandbox_check_tmp/outside_file_link.das"), false))
    if (out.ok || !fexist("../sandbox_escape_run.das")) {
        print("SYMLINK_ESCAPE_BAD run file link {out.content}\n")
        return
    }

    print("SYMLINK_ESCAPE_OK\n")
}
