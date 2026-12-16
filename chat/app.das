options gen2
options gc
options rtti
options persistent_heap
options indenting = 4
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
require ./ui.das
require ./agent.das
require daslib/clargs
require math
require daslib/fio
require daslib/json_boost
require daslib/strings_boost
require daslib/utf8_utils
require daslib/jobque_boost
// try_pop_archive is instantiated in this module; make archive visible
// here so jobque_boost can serialize TurnResult across the worker thread.
require daslib/archive
require ./config.das
require ./models.das
require ./context.das
require ./mouth.das
require ./self_program.das
require ./tts.das
require ./tools.das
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

// Immediate-mode layout (pixels), rebuilt every frame.
var g_status_y = 12.0
var g_input_x = 12.0
var g_input_y = 0.0
var g_input_w = 0.0
var g_input_h = 92.0
var g_hist_x = 12.0
var g_hist_y = 62.0
var g_hist_w = 0.0
var g_hist_h = 0.0
var g_viewer_x = 0.0
var g_viewer_w = 0.0
var g_viewer_open = false
var g_send_x = 0.0
var g_send_y = 0.0
var g_send_w = 96.0
var g_send_h = 32.0
var g_close_x = 0.0
var g_close_y = 0.0
var g_close_w = 80.0
var g_close_h = 28.0
var g_wrapped : array<string>
var g_scroll_line = 0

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

def private chat_layout(w, h : float) {
    g_status_y = 12.0
    g_input_y = h - 104.0
    g_input_h = 92.0
    g_hist_x = 12.0
    g_hist_y = 62.0
    g_hist_h = max(80.0, g_input_y - g_hist_y - 12.0)
    g_viewer_open = !empty(g_viewer_path)
    g_hist_w = g_viewer_open ? w * 0.58 : w - 24.0
    g_viewer_x = g_hist_x + g_hist_w + 12.0
    g_viewer_w = g_viewer_open ? w - g_viewer_x - 12.0 : 0.0
    g_send_w = 96.0
    g_send_x = w - 12.0 - g_send_w - 12.0
    g_send_y = g_input_y + 12.0
    g_send_h = 32.0
    g_input_w = g_send_x - 24.0 - 12.0
    g_input_x = 12.0
    g_close_x = w - 100.0
    g_close_y = g_hist_y + 8.0
    g_close_w = 80.0
    g_close_h = 28.0
}

def private chat_draw_panels(w, h : float) {
    let panel = float4(0.055, 0.062, 0.082, 0.62)
    let chrome = float4(0.075, 0.083, 0.108, 0.92)
    let input_bg = float4(0.10, 0.11, 0.14, 0.96)
    let accent = float4(0.80, 0.16, 0.22, 1.0)
    ui_rect(12.0, g_status_y, w - 24.0, 42.0, chrome)
    ui_rect(g_hist_x, g_hist_y, g_hist_w, g_hist_h, panel)
    ui_rect(g_input_x, g_input_y, w - 24.0, g_input_h, chrome)
    ui_rect(g_input_x + 10.0, g_input_y + 10.0, g_input_w, 34.0, input_bg)
    ui_rect(g_send_x, g_send_y, g_send_w, g_send_h, g_busy ? float4(0.30, 0.31, 0.35, 1.0) : accent)
    if (g_viewer_open) {
        ui_rect(g_viewer_x, g_hist_y, g_viewer_w, g_hist_h, float4(0.05, 0.055, 0.075, 0.92))
        ui_rect(g_close_x, g_close_y, g_close_w, g_close_h, accent)
    }
}

def private chat_draw_mouth(w, h : float) {
    if (chat_lips_hidden()) {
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
        ui_triangle(pts[0], pts[1], pts[2],
                    float4(clamp(frame.r, 0.0, 1.0), clamp(frame.g, 0.0, 1.0),
                           clamp(frame.b, 0.0, 1.0), 1.0))
        return
    }
    var tris <- mouth_build(w, h, g_mouth_open)
    for (tri in tris) {
        ui_triangle(tri.a, tri.b, tri.c,
                    float4(1.0 * tri.shade, 0.12 * tri.shade, 0.18 * tri.shade, 1.0))
    }
}

def private chat_draw_history_text(w, h : float) {
    let line_h = ui_line_height()
    let max_width = max(40.0, g_hist_w - 24.0)
    g_wrapped |> clear()
    for (line in g_lines) {
        var wrapped <- ui_wrap(line, max_width)
        for (part in wrapped) {
            g_wrapped |> push(part)
        }
    }
    let visible = max(1, int((g_hist_h - 16.0) / line_h))
    let total = length(g_wrapped)
    let max_scroll = max(0, total - visible)
    if (g_scroll_bottom) {
        g_scroll_line = 0
        g_scroll_bottom = false
    }
    g_scroll_line = clamp(g_scroll_line, 0, max_scroll)
    let first = max(0, total - visible - g_scroll_line)
    let last = min(total, first + visible)
    let text_color = float3(0.90, 0.91, 0.94)
    for (i in range(first, last)) {
        let row = i - first
        ui_text(g_wrapped[i], g_hist_x + 12.0, g_hist_y + 10.0 + float(row + 1) * line_h, text_color)
    }
    if (g_scroll_line > 0) {
        ui_text("scroll: +{g_scroll_line} lines", g_hist_x + 12.0,
                g_hist_y + g_hist_h - 8.0, float3(0.65, 0.68, 0.74))
    }
    if (g_viewer_open) {
        let viewer_max = max(40.0, g_viewer_w - 24.0)
        ui_text("viewer: {g_viewer_path}", g_viewer_x + 12.0, g_hist_y + 28.0,
                float3(0.95, 0.96, 0.98))
        ui_text("Close", g_close_x + 12.0, g_close_y + 21.0, float3(1.0, 1.0, 1.0))
        var viewer_lines <- ui_wrap(g_viewer_text, viewer_max)
        let vvisible = max(1, int((g_hist_h - 52.0) / line_h))
        let vlast = min(length(viewer_lines), vvisible)
        for (i in range(vlast)) {
            ui_text(viewer_lines[i], g_viewer_x + 12.0,
                    g_hist_y + 40.0 + float(i + 1) * line_h, text_color)
        }
    }
}

def private chat_draw_chrome_text(w, h : float) {
    let activity = g_self_running ? "executing (lips hidden)" : (g_self_playing ? "self-program" : g_status)
    let status = "Triangle AI chat | model {g_cfg.model} | {activity} | context {g_cfg.context_path}"
    ui_text(status, 24.0, g_status_y + 28.0, float3(0.93, 0.94, 0.97))
    let input = ui_input_text()
    let shown = empty(input) ? "Type a message..." : "{input}_"
    let input_color = empty(input) ? float3(0.48, 0.51, 0.58) : float3(0.95, 0.96, 0.98)
    ui_text(shown, g_input_x + 20.0, g_input_y + 34.0, input_color)
    ui_text(g_busy ? "..." : "Send", g_send_x + 20.0, g_send_y + 23.0,
            float3(1.0, 1.0, 1.0))
    ui_text("Enter sends. ESC closes. Tools: read/search/write/undo/open/move/run/test.",
            g_input_x + 20.0, g_input_y + 76.0, float3(0.64, 0.67, 0.73))
}

def private chat_submit_input {
    return if (g_busy)
    let text = ui_input_text()
    if (!empty(text)) {
        ui_clear_input()
        chat_send_text(text)
    }
}

[export]
def init {
    if (!ui_init("Triangle AI chat", 1280, 800)) {
        panic("can't initialize the Triangle chat window")
    }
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
    if (!ui_begin_frame()) return
    g_time += ui_dt_seconds()
    chat_poll_worker()
    chat_poll_self()
    chat_update_self(ui_dt_seconds())
    chat_update_lips(ui_dt_seconds())
    let w = ui_width()
    let h = ui_height()
    chat_layout(w, h)
    let scroll = ui_take_scroll()
    if (scroll != 0.0) {
        g_scroll_line = max(0, g_scroll_line + int(scroll * 3.0))
    }
    if (ui_consume_submit()) {
        chat_submit_input()
    }
    let mouse = ui_mouse_pos()
    if (ui_mouse_pressed()) {
        if (g_viewer_open && mouse.x >= g_close_x && mouse.x <= g_close_x + g_close_w &&
            mouse.y >= g_close_y && mouse.y <= g_close_y + g_close_h) {
            g_viewer_path = ""
            g_viewer_text = ""
        } elif (mouse.x >= g_send_x && mouse.x <= g_send_x + g_send_w &&
                mouse.y >= g_send_y && mouse.y <= g_send_y + g_send_h) {
            chat_submit_input()
        }
    }
    chat_draw_mouth(w, h)
    chat_draw_panels(w, h)
    ui_flush()
    chat_draw_history_text(w, h)
    chat_draw_chrome_text(w, h)
    if (ui_consume_escape()) {
        // Do not tear down the daslang context while the model worker is
        // still using it.  A second ESC forces an immediate close.
        if (g_busy && !g_close_after_turn) {
            g_close_after_turn = true
            g_status = "closing after the model reply (ESC again to force)"
        } else {
            ui_request_close()
        }
    }
    if (g_close_after_turn && !g_busy) {
        ui_request_close()
    }
    ui_present()
    g_frame_count ++
    if (g_max_frames > 0 && g_frame_count >= g_max_frames && !g_busy) {
        ui_request_close()
    }
}

[export]
def shutdown {
    ui_shutdown()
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
    while (!ui_should_close()) {
        update()
        unsafe(heap_collect_if_needed())
    }
    shutdown()
}
