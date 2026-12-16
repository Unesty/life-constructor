options gen2
options gc
options rtti
options persistent_heap
options indenting = 4
options _allow_imgui_legacy = true
// ------------------------------------------------------------------------
// Triangle AI chat - full-screen four-triangle mouth, text chat and tools.
//
//   ./chat.sh                     (portable launcher)
//   bin/onetri -script chat/app.das -- --config chat/config.json
//   bin/daslang chat/app.das -- --selftest
//
// The model turn runs on a worker thread. The visible reply is revealed
// one code point at a time and drives the mouth aperture (text lip-sync).
// ------------------------------------------------------------------------
require imgui/imgui_harness
require imgui/imgui_drawlist_builtin
require imgui/imgui_colors
require daslib/clargs
require math
require daslib/fio
require daslib/json_boost
require daslib/strings_boost
require daslib/utf8_utils
require daslib/jobque_boost
require ./config.das
require ./models.das
require ./context.das
require ./mouth.das
require ./self_program.das
require ./tts.das
require ./tools.das
require ./agent.das
require ./selftest.das

var g_config_path = "chat/config.json"
var g_root = "."
var g_cfg = ChatConfig()
var g_cfg_error = ""
var g_status = "ready"
var g_lines : array<string>
var g_scroll_bottom = true
var g_busy = false
var g_job_stream = 0ul
var g_job_done = 0ul
var g_mouth_open = 0.0
var g_time = 0.0
var g_speak_active = false
var g_speak_cps : array<uint>
var g_speak_pos = 0
var g_speak_accum = 0.0
var g_speak_visible = ""
var g_speak_line = -1
var g_speak_hold = 0.0
var g_viewer_path = ""
var g_viewer_text = ""
var g_auto_ask = ""
var g_list_models = false
var g_max_frames = 0
var g_frame_count = 0
var g_close_after_turn = false

// Agent self-programs: a .das program writes this state through the run
// tool. While it runs, or its frames play, the lips are hidden and the
// agent-authored triangle is drawn in the same chat window.
var g_self_path = ""
var g_self_id = ""
var g_self_file_running = false
var g_self_running = false
var g_self_playing = false
var g_self_frame_index = 0
var g_self_frame_elapsed = 0.0
var g_self_frames : array<SelfFrame>

var CHAT_HISTORY : table<int; NarrativeState>
var CHAT_LOG : table<int; NarrativeState>

def private chat_add_line(line : string) {
    g_lines |> push(line)
    g_scroll_bottom = true
}

def private chat_load_config {
    g_cfg = cfg_load(g_config_path, g_cfg_error)
    g_root = cfg_path(g_root, g_cfg.workspace_root)
    if (!empty(g_cfg_error)) {
        g_status = "config: {g_cfg_error}"
    } else {
        g_status = "ready"
    }
}

def private chat_lips_hidden : bool {
    return self_lips_hidden(g_self_running, g_self_playing)
}

def private chat_poll_self {
    if (empty(g_self_path) || !fexist(g_self_path)) return
    var state = SelfState()
    var error : string
    if (!self_state_read(g_self_path, state, error)) return
    if (state.id == g_self_id && state.running == g_self_file_running) return
    g_self_id = state.id
    g_self_file_running = state.running
    if (state.running) {
        g_self_running = true
        g_self_playing = false
        g_self_frames |> clear()
    } else {
        g_self_running = false
        g_self_frames := state.frames
        g_self_frame_index = 0
        g_self_frame_elapsed = 0.0
        g_self_playing = !empty(g_self_frames)
    }
}

def private chat_update_self(dt : float) {
    return if (!g_self_playing)
    if (!self_advance(g_self_frames, dt, g_self_frame_index, g_self_frame_elapsed)) {
        g_self_playing = false
        g_self_frames |> clear()
    }
}

def private chat_start_tts(text : string) {
    return if (!g_cfg.tts_enabled || empty(text))
    let cfg = g_cfg
    let root = g_root
    new_thread() <| @capture(= text, = cfg, = root) {
        tts_speak(cfg, root, text)
    }
}

def private chat_send_text(text : string) {
    return if (g_busy || empty(text))
    g_busy = true
    g_speak_active = false
    g_speak_cps |> clear()
    g_speak_pos = 0
    g_speak_visible = ""
    g_speak_line = -1
    g_status = "model is thinking..."
    chat_add_line("YOU: {text}")
    var output = unsafe(stream_create())
    var done = job_status_create()
    done |> append(1)
    g_job_stream = unsafe(reinterpret<uint64>(output))
    g_job_done = unsafe(reinterpret<uint64>(done))
    let config_path = g_config_path
    let root = g_root
    new_thread() <| @capture(= output, = done, = config_path, = root, = text) {
        var turn = TurnResult()
        try {
            turn = agent_turn(config_path, root, text)
        } recover {
            turn.ok = false
            turn.error = "worker exception"
        }
        output |> push_archive(turn)
        output |> release()
        done |> notify_and_release()
    }
}

def private chat_open_viewer(rel : string) {
    g_viewer_path = rel
    let abs = cfg_path(g_root, rel)
    if (fexist(abs)) {
        var text = fread(abs)
        if (length(text) > 24000) {
            text = slice(text, 0, 24000) + "\n... viewer truncated ..."
        }
        g_viewer_text = utf8_sanitize(text)
    } else {
        g_viewer_text = "(file not found)"
    }
}

def private chat_apply_turn(var turn : TurnResult) {
    g_busy = false
    for (line in turn.log_lines) {
        chat_add_line("· {line}")
    }
    for (path in turn.opened_paths) {
        chat_open_viewer(path)
    }
    if (!turn.ok) {
        g_status = "error · {turn.model_calls} model · {turn.tool_calls} tools · {turn.elapsed_ms / 1000}s"
        chat_add_line("ERROR: {turn.error}")
        return
    }
    g_status = "ready"
    g_status = "ready · {turn.model_calls} model · {turn.tool_calls} tools · {turn.total_tokens} tok · {turn.elapsed_ms / 1000}s"
    let response = empty(turn.response) ? "(empty response)" : turn.response
    g_speak_cps <- utf8_decode(response)
    g_speak_pos = 0
    g_speak_accum = 0.0
    g_speak_visible = ""
    g_speak_hold = 0.0
    g_speak_line = length(g_lines)
    chat_add_line("AI: ")
    g_speak_active = true
    chat_start_tts(response)
}

def private chat_poll_worker {
    return if (g_job_done == 0ul)
    var done = unsafe(reinterpret<JobStatus?>(g_job_done))
    if (!done.isReady) return
    var output = unsafe(reinterpret<Stream?>(g_job_stream))
    while (output |> try_pop_archive() $(var turn : TurnResult) {
        chat_apply_turn(turn)
    }) {}
    unsafe {
        stream_remove(output)
        job_status_remove(done)
    }
    g_job_stream = 0ul
    g_job_done = 0ul
    g_busy = false
}

def private chat_update_lips(dt : float) {
    var target = 0.0
    if (g_speak_active && !empty(g_speak_cps)) {
        g_speak_accum += dt * g_cfg.reveal_cps
        while (g_speak_accum >= 1.0 && g_speak_pos < length(g_speak_cps)) {
            let cp = g_speak_cps[g_speak_pos]
            g_speak_pos ++
            g_speak_accum -= 1.0
            g_speak_visible += string(utf8_encode(cp))
            if (g_speak_line >= 0 && g_speak_line < length(g_lines)) {
                g_lines[g_speak_line] = "AI: {g_speak_visible}"
            }
        }
        let idx = min(g_speak_pos, length(g_speak_cps) - 1)
        target = mouth_viseme(g_speak_cps[idx])
        if (g_speak_pos >= length(g_speak_cps)) {
            g_speak_hold += dt
            if (g_speak_hold > 0.55) {
                g_speak_active = false
                target = 0.0
            }
        }
    } elif (g_busy) {
        // a small "thinking" pulse, distinct from speech
        target = 0.07 + 0.04 * (0.5 + 0.5 * sin(g_time * 4.0))
    }
    if (chat_lips_hidden()) {
        // A running program or an emotion owns Triangle's body; no lips.
        target = 0.0
    }
    let blend = min(1.0, dt * 14.0)
    g_mouth_open += (target - g_mouth_open) * blend
}

def private chat_draw_mouth(w, h : float) {
    if (chat_lips_hidden()) {
        // While Triangle runs its own code, show the agent-authored body
        // (or a neutral body while the first frame is being produced).
        var frame = SelfFrame(
            x1 = 0.42, y1 = 0.58,
            x2 = 0.58, y2 = 0.58,
            x3 = 0.50, y3 = 0.38,
            r = 1.0, g = 0.12, b = 0.18)
        if (g_self_playing && g_self_frame_index >= 0 && g_self_frame_index < length(g_self_frames)) {
            frame = g_self_frames[g_self_frame_index]
        }
        var pts <- self_frame_points(frame, w, h)
        if (length(pts) < 3) return
        let r = uint(clamp(frame.r, 0.0, 1.0) * 255.0)
        let g = uint(clamp(frame.g, 0.0, 1.0) * 255.0)
        let b = uint(clamp(frame.b, 0.0, 1.0) * 255.0)
        with_background_drawlist() $(var dl) {
            dl |> add_triangle_filled(pts[0], pts[1], pts[2], rgba(r, g, b, 255u))
        }
        return
    }
    var tris <- mouth_build(w, h, g_mouth_open)
    with_background_drawlist() $(var dl) {
        for (tri in tris) {
            let r = uint(min(255.0, 255.0 * tri.shade))
            let g = uint(min(255.0, 42.0 * tri.shade))
            let b = uint(min(255.0, 58.0 * tri.shade))
            dl |> add_triangle_filled(tri.a, tri.b, tri.c, rgba(r, g, b, 255u))
        }
    }
}

def private chat_draw_history(w, h : float) {
    let viewer_open = !empty(g_viewer_path)
    let history_w = viewer_open ? w * 0.58 : w
    SetNextWindowPos(float2(12.0f, 62.0f), ImGuiCond.Always)
    SetNextWindowSize(float2(history_w - 18.0f, h - 174.0f), ImGuiCond.Always)
    SetNextWindowBgAlpha(0.28f)
    window(CHAT_WIN, (text = "conversation", closable = false,
                      flags = ImGuiWindowFlags.NoCollapse)) {
        for (i in range(length(g_lines))) {
            text_wrapped(CHAT_HISTORY[i], (text = g_lines[i]))
        }
        if (g_scroll_bottom) {
            SetScrollHereY(1.0f)
            g_scroll_bottom = false
        }
    }
    if (viewer_open) {
        SetNextWindowPos(float2(history_w + 18.0f, 62.0f), ImGuiCond.Always)
        SetNextWindowSize(float2(w - history_w - 30.0f, h - 174.0f), ImGuiCond.Always)
        SetNextWindowBgAlpha(0.78f)
        window(VIEWER_WIN, (text = "viewer: {g_viewer_path}", closable = false,
                            flags = ImGuiWindowFlags.NoCollapse)) {
            if (button(VIEWER_CLOSE, (text = "Close"))) {
                g_viewer_path = ""
                g_viewer_text = ""
            }
            text_wrapped(VIEWER_TEXT, (text = g_viewer_text))
        }
    }
}

def private chat_draw_chrome(w, h : float) {
    SetNextWindowPos(float2(12.0f, 12.0f), ImGuiCond.Always)
    SetNextWindowSize(float2(w - 24.0f, 42.0f), ImGuiCond.Always)
    SetNextWindowBgAlpha(0.55f)
    window(STATUS_WIN, (text = "status", closable = false,
                        flags = ImGuiWindowFlags.NoTitleBar | ImGuiWindowFlags.NoResize |
                                ImGuiWindowFlags.NoScrollbar)) {
        let activity = g_self_running ? "executing (lips hidden)" : (g_self_playing ? "self-program" : g_status)
        text(STATUS_TEXT, (text = "Triangle AI chat | model {g_cfg.model} | {activity} | context {g_cfg.context_path}"))
    }
    SetNextWindowPos(float2(12.0f, h - 104.0f), ImGuiCond.Always)
    SetNextWindowSize(float2(w - 24.0f, 92.0f), ImGuiCond.Always)
    SetNextWindowBgAlpha(0.68f)
    window(INPUT_WIN, (text = "input", closable = false,
                       flags = ImGuiWindowFlags.NoTitleBar | ImGuiWindowFlags.NoResize |
                               ImGuiWindowFlags.NoScrollbar)) {
        SetNextItemWidth(max(80.0f, w - 190.0f))
        let submitted = input_text_growable(CHAT_INPUT,
            (text = "##message", flags = ImGuiInputTextFlags.EnterReturnsTrue))
        same_line(INPUT_SAME)
        let send_clicked = button(SEND_BTN, (text = g_busy ? "..." : "Send"))
        text(INPUT_HINT, (text = "Enter sends. ESC closes. Tools: read/search/write/undo/open/move/run/test."))
        if ((submitted || send_clicked) && !g_busy) {
            let text = CHAT_INPUT.value
            if (!empty(text)) {
                CHAT_INPUT.value = ""
                CHAT_INPUT.has_pending = true
                CHAT_INPUT.pending_value = ""
                chat_send_text(text)
            }
        }
    }
}

[export]
def init {
    harness_init("Triangle", 1280, 800)
    chat_load_config()
    g_self_path = cfg_path(g_root, g_cfg.move_state_path)
    if (fexist(g_self_path)) {
        remove(g_self_path)
    }
    g_self_id = ""
    g_self_file_running = false
    g_self_running = false
    g_self_playing = false
    chat_add_line("Triangle local AI chat. Model: {g_cfg.model}")
    chat_add_line("Edit {g_cfg.context_path} (memory) and {g_cfg.reminder_path} (per-turn daslang reminder).")
    chat_add_line("Ask Triangle to move; it writes the code itself with the move tool.")
    chat_add_line("Run ./chat.sh -- --models to list the server's exact model tags.")
    if (!empty(g_cfg_error)) {
        chat_add_line("CONFIG ERROR: {g_cfg_error}")
    }
    if (!empty(g_auto_ask)) {
        chat_send_text(g_auto_ask)
    }
}

[export]
def update {
    if (!harness_begin_frame()) return
    harness_new_frame()
    g_time += 1.0 / 60.0
    chat_poll_worker()
    chat_poll_self()
    chat_update_self(1.0 / 60.0)
    chat_update_lips(1.0 / 60.0)
    let io & = unsafe(GetIO())
    let w = max(640.0f, io.DisplaySize.x)
    let h = max(480.0f, io.DisplaySize.y)
    chat_draw_mouth(w, h)
    chat_draw_history(w, h)
    chat_draw_chrome(w, h)
    if (IsKeyPressed(ImGuiKey.Escape)) {
        // Do not tear down the daslang context while the model worker is
        // still using it.  A second ESC forces an immediate close.
        if (g_busy && !g_close_after_turn) {
            g_close_after_turn = true
            g_status = "closing after the model reply (ESC again to force)"
        } else {
            request_exit()
        }
    }
    if (g_close_after_turn && !g_busy) {
        request_exit()
    }
    harness_end_frame()
    g_frame_count ++
    if (g_max_frames > 0 && g_frame_count >= g_max_frames && !g_busy) {
        request_exit()
    }
}

[export]
def shutdown {
    harness_shutdown()
}

def private chat_parse_cli {
    let args <- get_user_args()
    var i = 0
    while (i < length(args)) {
        if (args[i] == "--config" && i + 1 < length(args)) {
            g_config_path = args[i + 1]
            i ++
        } elif (args[i] == "--root" && i + 1 < length(args)) {
            g_root = args[i + 1]
            i ++
        } elif (args[i] == "--ask" && i + 1 < length(args)) {
            g_auto_ask = args[i + 1]
            i ++
        } elif (args[i] == "--frames" && i + 1 < length(args)) {
            g_max_frames = to_int(args[i + 1])
            i ++
        } elif (args[i] == "--models" || args[i] == "--check-model") {
            g_list_models = true
        }
        i ++
    }
}

[export]
def main {
    chat_parse_cli()
    let args <- get_user_args()
    if (find_index(args, "-selftest") >= 0 || find_index(args, "--selftest") >= 0) {
        let fails = chat_selftest()
        return
    }
    if (g_list_models) {
        let fails = chat_models_report(g_config_path)
        return
    }
    init()
    while (!exit_requested()) {
        update()
        harness_maybe_collect_gc()
    }
    shutdown()
}
