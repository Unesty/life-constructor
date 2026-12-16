options gen2
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - JSON configuration.
//
// The file is intentionally plain JSON so a user can point the same chat
// at Ollama, another OpenAI-compatible local server, or a hosted endpoint.
// `model` is the exact tag the server reports (for Ollama: `ollama list`).
// ------------------------------------------------------------------------
require daslib/fio
require daslib/json_boost
require strings

struct ChatConfig {
    provider : string = "ollama"                 //!< informational; transport is OpenAI-compatible
    base_url : string = "http://127.0.0.1:11434/v1"
    api_key : string = ""                        //!< Ollama local needs no key
    model : string = "nemotron-3.5-bolt:e2b"     //!< exact local tag; change after `ollama list`
    temperature : float = 0.4
    max_tokens : int = 1536
    reasoning_effort : string = ""               //!< optional OpenAI-compatible field, e.g. "none"; empty = omit

    timeout_seconds : int = 300
    workspace_root : string = "."
    context_path : string = "chat/context.json"
    reminder_path : string = "scripts/reminder.das"
    runs_dir : string = "chat/runs"
    move_state_path : string = "chat/move_state.json"    //!< agent self-program state for this chat window
    undo_path : string = "chat/undo.json"            //!< host-managed one-level write snapshot
    daslang_path : string = ""                   //!< empty = bin/daslang beside this app
    test_path : string = "chat/tests/run_chat_tests.das"
    reminder_timeout_seconds : int = 15
    run_timeout_seconds : int = 300
    max_tool_rounds : int = 16
    max_context_messages : int = 80
    max_context_storage_messages : int = 400      //!< stored history cap; model compacts before this
    reveal_cps : float = 45.0                    //!< text/lip-sync reveal speed
    max_context_chars : int = 12000               //!< prompt-view character budget, not a token counter
    max_context_storage_chars : int = 131072      //!< max model-proposed memory/messages size accepted by one compaction
    max_tool_output_bytes : int = 32768            //!< bytes returned by one read
    max_read_file_bytes : int = 1048576            //!< hard file-size guard before fread
    max_run_output_bytes : int = 262144            //!< stored/captured run log tail budget
    max_write_bytes : int = 262144                 //!< one model write call
    request_retries : int = 1                      //!< retries for transient model request failures
    search_max_results : int = 40
    tts_enabled : bool = true
    tts_engine : string = "auto"                 //!< auto, espeak-ng, espeak, none
    tts_bin : string = ""                        //!< empty = find the engine on PATH
    tts_voice : string = "ru"
    tts_playback : bool = true
    tts_cache_dir : string = "chat/runs/tts"
}

def cfg_defaults : ChatConfig {
    return ChatConfig()
}

def cfg_is_absolute(path : string) : bool {
    if (starts_with(path, "/") || starts_with(path, "\\")) return true
    return find(path, ":") == 1
}

def cfg_path(root, path : string) : string {
    //! Config paths are trusted (unlike model tool paths), so absolute paths
    //! are allowed here. Relative paths are resolved from the app root.
    return cfg_is_absolute(path) ? path : path_join(root, path)
}

def cfg_load(path : string; var error : string&) : ChatConfig {
    error = ""
    if (!fexist(path)) {
        error = "config file not found"
        return cfg_defaults()
    }
    let text = fread(path)
    var cfg = cfg_defaults()
    if (!sscan_json(text, cfg)) {
        error = "invalid JSON in {path}"
        return cfg_defaults()
    }
    if (cfg.max_tool_rounds < 1) { cfg.max_tool_rounds = 1 }
    if (cfg.max_context_messages < 4) { cfg.max_context_messages = 4 }
    if (cfg.max_context_chars < 4000) { cfg.max_context_chars = 4000 }
    if (cfg.max_context_storage_messages < cfg.max_context_messages) {
        cfg.max_context_storage_messages = cfg.max_context_messages
    }
    if (cfg.max_context_storage_chars < cfg.max_context_chars) {
        cfg.max_context_storage_chars = cfg.max_context_chars
    }
    if (cfg.reveal_cps < 1.0) { cfg.reveal_cps = 1.0 }
    if (cfg.timeout_seconds < 1) { cfg.timeout_seconds = 1 }
    if (cfg.run_timeout_seconds < 1) { cfg.run_timeout_seconds = 1 }
    if (cfg.max_tokens < 64) { cfg.max_tokens = 64 }
    if (cfg.max_tool_output_bytes < 1024) { cfg.max_tool_output_bytes = 1024 }
    if (cfg.max_read_file_bytes < cfg.max_tool_output_bytes) {
        cfg.max_read_file_bytes = cfg.max_tool_output_bytes
    }
    if (cfg.max_run_output_bytes < 1024) { cfg.max_run_output_bytes = 1024 }
    if (cfg.max_write_bytes < 1024) { cfg.max_write_bytes = 1024 }
    if (cfg.request_retries < 0) { cfg.request_retries = 0 }
    if (cfg.request_retries > 3) { cfg.request_retries = 3 }
    if (cfg.search_max_results < 1) { cfg.search_max_results = 1 }
    return cfg
}

def cfg_save(path : string; cfg : ChatConfig) : bool {
    mkdir_rec(dir_name(path))
    return fwrite(path, sprint_json(cfg, false))
}
