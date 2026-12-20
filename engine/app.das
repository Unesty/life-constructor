options gen2
options gc
// ------------------------------------------------------------------------
// OneTri application shell (desktop): window, frame loop, input, CLI.
//   daslang engine/app.das -- [-backend gl|null] [-max-frames N]
//                             [-shot PATH -shot-frame F] [-selftest]
//                             [-menu [-menu-select 0|1|2]]
//                             [-click-frame F] [-mouse-x X -mouse-y Y]
//                             [-keys SPACE=FROM-TO]
//                             [-shot-dir DIR FROM-TO]
//                             [--null-audio]         (dasAudio flag)
//   --tts-bin PATH --tts-model PATH   runtime TTS (piper, PLAN #5);
//                             -say TEXT synthesizes+plays one line and
//                             ticks it to the end headless
// Mouse + keyboard (SPACE = the shooter's pulse, WASD/arrows drive the
// maze, arrows/Enter drive the menu; in the maze the mouse looks and
// LMB/RMB walk forward/back). ESC in gameplay returns to the menu; ESC in
// the opening/menu quits. -keys holds SPACE over frame ranges (verification,
// same convention as maze/app.das).
// The null backend runs fully headless (no X, no window, no audio
// device) for verification; -selftest runs pure-logic asserts.
// ARCHITECTURE WALL (PLAN ADDENDUM #7, absolute): the engine ships as a
// COMPILED EXECUTABLE (bin/daslang - window/GL/audio are native code
// inside it); EVERY project .das - this file, the engine glue and the
// games - is a plain-text SCRIPT loaded at runtime by that executable
// through its runtime: the interpreter (the default engine) or the
// built-in LLVM JIT (-jit; both are sanctioned - the script stays the
// source of truth). Compiling project scripts into the executable at
// BUILD time (daslang AOT) is FORBIDDEN; enforced by
// tools/arch_check.sh in every e2e. Screenshots/video are saved
// UNCHANGED (pixel-exact; the only container transform is the lossless
// pixel-exact QOI->WebP repack).
// ------------------------------------------------------------------------
require glfw/glfw_boost
require ../engine/api.das
require ../engine/pixfont.das
require ../engine/sound.das
require ../engine/input.das
require ../engine/selftest.das
require ../engine/audio_out.das
require ../engine/tts_runtime.das
require ../game/main.das
require ../game/menu.das
require ../maze/maze_sim.das
require ../game/game_shared.das
require ../game/catch_sim.das
require ../game/shmup_sim.das
require audio/audio_boost
require ../engine/cli.das
require daslib/strings_convert
require daslib/strings_boost

var g_max_frames  = 0
var g_backend     = RenderBackend.gl
var g_shot_path   = ""
var g_shot_frame  = -1
var g_shot_dir    = ""
var g_shot_dfrom  = -1
var g_shot_dto    = -1
var g_mouse_x     = 640.0
var g_mouse_y     = 400.0
var g_mouse_forced = false
var g_click_frames : array<int>
var g_pulse_frames : array<int>
var g_selftest    = false
var g_web_audio   = false
var g_start_menu  = false
var g_menu_select = 0
var g_say_text    = ""
var g_win : GLFWwindow? = null
// maze mouse camera: previous cursor position while captured
var g_look_x = 0.0
var g_look_init = false
var g_maze_captured = false
var g_window_title_cache = ""

def app_update_window_title {
    if (g_win == null) { return }
    var title = "OneTri"
    if (gs == GameState.opening) {
        title = "OneTri - opening: wait for triangle, then click it"
    } elif (gs == GameState.menu) {
        title = "OneTri - {menu_name(menu_sel)}: {menu_help(menu_sel)} - arrows select, Enter/click center plays"
    } elif (gs == GameState.catching) {
        title = "OneTri - CATCH: click the moving triangle"
    } elif (gs == GameState.shmup) {
        title = "OneTri - SHOOTER: move mouse to aim, auto-fire"
    } elif (gs == GameState.maze) {
        title = "OneTri - FOREST MAZE: WASD move, mouse look"
    }
    if (title != g_window_title_cache) {
        glfwSetWindowTitle(g_win, title)
        g_window_title_cache = title
    }
}

def parse_cli {
    cli_collect()
    let na = length(cli_tail)
    var i = 0
    while (i < na) {
        let a = cli_tail[i]
        if (a == "-max-frames") {
            if (i + 1 >= na) { panic("APP ERROR: -max-frames needs a value") }
            g_max_frames = cli_int(cli_tail[i + 1], "-max-frames")
            i = i + 1
        } elif (a == "-backend") {
            if (i + 1 >= na) { panic("APP ERROR: -backend needs a value") }
            if (cli_tail[i + 1] == "gl") { g_backend = RenderBackend.gl }
            elif (cli_tail[i + 1] == "null") { g_backend = RenderBackend.none }
            else { panic("APP ERROR: -backend expects gl|null, got '{cli_tail[i + 1]}'") }
            i = i + 1
        } elif (a == "-shot") {
            if (i + 1 >= na) { panic("APP ERROR: -shot needs a value") }
            g_shot_path = cli_tail[i + 1]
            i = i + 1
        } elif (a == "-shot-frame") {
            if (i + 1 >= na) { panic("APP ERROR: -shot-frame needs a value") }
            g_shot_frame = cli_int(cli_tail[i + 1], "-shot-frame")
            i = i + 1
        } elif (a == "-mouse-x") {
            if (i + 1 >= na) { panic("APP ERROR: -mouse-x needs a value") }
            g_mouse_x = float(cli_int(cli_tail[i + 1], "-mouse-x"))
            g_mouse_forced = true
            i = i + 1
        } elif (a == "-mouse-y") {
            if (i + 1 >= na) { panic("APP ERROR: -mouse-y needs a value") }
            g_mouse_y = float(cli_int(cli_tail[i + 1], "-mouse-y"))
            g_mouse_forced = true
            i = i + 1
        } elif (a == "-click-frame") {
            if (i + 1 >= na) { panic("APP ERROR: -click-frame needs a value") }
            // comma list: -click-frame 20,25,30
            let parts = split_by_chars(cli_tail[i + 1], ",")
            for (p in parts) {
                push(g_click_frames, cli_int(p, "-click-frame item"))
            }
            i = i + 1
        } elif (a == "-keys") {
            if (i + 1 >= na) { panic("APP ERROR: -keys needs a value") }
            // comma list: -keys SPACE=600-610,SPACE=700-705 (held ranges)
            let parts = split_by_chars(cli_tail[i + 1], ",")
            for (p in parts) {
                let kv = split_by_chars(p, "=")
                if (length(kv) != 2) {
                    panic("APP ERROR: -keys entry expects KEY=FROM-TO, got '{p}'")
                }
                if (kv[0] != "SPACE") {
                    panic("APP ERROR: -keys key must be SPACE, got '{kv[0]}'")
                }
                let fr = split_by_chars(kv[1], "-")
                if (length(fr) != 2) {
                    panic("APP ERROR: -keys range expects FROM-TO, got '{kv[1]}'")
                }
                push(g_pulse_frames, cli_int(fr[0], "-keys from"))
                push(g_pulse_frames, cli_int(fr[1], "-keys to"))
            }
            i = i + 1
        } elif (a == "-shot-dir") {
            if (i + 1 >= na) { panic("APP ERROR: -shot-dir needs a value") }
            // "DIR FROM-TO" - two values, so one extra token is consumed
            let fr = split_by_chars(cli_tail[i + 2], "-")
            if (length(fr) != 2) {
                panic("APP ERROR: -shot-dir range expects FROM-TO, got '{cli_tail[i + 2]}'")
            }
            g_shot_dir = cli_tail[i + 1]
            g_shot_dfrom = cli_int(fr[0], "-shot-dir from")
            g_shot_dto = cli_int(fr[1], "-shot-dir to")
            i = i + 2
        } elif (a == "--tts-bin") {
            if (i + 1 >= na) { panic("APP ERROR: --tts-bin needs a value") }
            g_tts_bin = cli_tail[i + 1]
            i = i + 1
        } elif (a == "--tts-model") {
            if (i + 1 >= na) { panic("APP ERROR: --tts-model needs a value") }
            g_tts_model = cli_tail[i + 1]
            i = i + 1
        } elif (a == "-say") {
            if (i + 1 >= na) { panic("APP ERROR: -say needs a value") }
            g_say_text = cli_tail[i + 1]
            i = i + 1
        } elif (a == "-selftest") {
            g_selftest = true
        } elif (a == "-menu") {
            g_start_menu = true
        } elif (a == "-menu-select") {
            if (i + 1 >= na) { panic("APP ERROR: -menu-select needs 0|1|2") }
            g_menu_select = cli_int(cli_tail[i + 1], "-menu-select")
            if (g_menu_select < 0 || g_menu_select > 2) { panic("APP ERROR: -menu-select expects 0..2") }
            i = i + 1
        } elif (a == "--web-audio") {
            g_web_audio = true
        } else {
            panic("APP ERROR: unknown argument '{a}' (see the header comment)")
        }
        i = i + 1
    }
}

def ao_load_all {
    ao_load("intro",   "sounds/voice_intro.mp3")
    ao_load("praise1", "sounds/voice_praise1.mp3")
    ao_load("praise2", "sounds/voice_praise2.mp3")
    ao_load("go",      "sounds/voice_go.mp3")
    ao_load("missed",  "sounds/voice_missed.mp3")
    ao_load("theater", "sounds/voice_theater.mp3")
    ao_load("win",     "sounds/voice_win.mp3")
    ao_load("shoot",   "sounds/voice_shoot.wav")
    // Original tri.das opening audio, restored from the 2022 tree.
    ao_load("tri_sussy",   "sounds/tri_sussy.mp3")
    ao_load("tri_dance",   "sounds/tri_dance.mp3")
    ao_load("tri_thank",   "sounds/tri_thank.mp3")
    ao_load("tri_purr",    "sounds/tri_purr.mp3")
    ao_load("tri_letsplay", "sounds/tri_letsplay.mp3")
    if (ao_web == false) {
        sfx_setup_device()   // synthesized one-shots mix on the device
    }
}

var g_quit = false
var g_space_prev = false
var g_esc_prev = false
var g_up_prev = false
var g_down_prev = false
var g_enter_prev = false
var g_maze_audio = false

// [no_jit]: reaches heap_collect; the JIT requires collector-touching
// functions (with walkable for-loop vars) to stay interpreted
[no_jit]
def gl_loop {
    if (glfwInit() == 0) {
        panic("can't init glfw")
    }
    glfwInitOpenGL(3, 3)
    // Ask for 16x MSAA. Desktop GLFW uses the closest supported sample
    // count; Emscripten turns a sample count > 1 into WebGL antialiasing.
    glfwWindowHint(int(GLFW_SAMPLES), 16)
    g_win = glfwCreateWindow(I3.scr_w(), I3.scr_h(), "OneTri", null, null)
    if (g_win == null) {
        panic("can't create window")
    }
    glfwMakeContextCurrent(g_win)
    print("ONETRI backend=gl\n")
    // Web sessions compile the whole program in the same 2 GB wasm linear
    // memory the game then runs in (the daslang.io game template does the
    // same): release compile-time garbage before the voice PCM lands, and
    // run the pressure-based collection every frame like the template's
    // maybe_collect_gc() boundary.
    unsafe(heap_collect(true, false))
    ao_load_all()
    var fbw = 0
    var fbh = 0
    glfwGetFramebufferSize(g_win, fbw, fbh)
    I3.viewport(fbw, fbh)
    I3.init(RenderBackend.gl)
    I3.shot(g_shot_path, g_shot_frame)
    I3.shot_dir(g_shot_dir, g_shot_dfrom, g_shot_dto)
    gm_init()
    print("ONETRI ready\n")
    if (g_start_menu) {
        gm_start_menu(g_menu_select)
    }
    var frame    = 0
    var last : double = glfwGetTime()
    lmb_reset()
    while (g_quit == false) {
        glfwPollEvents()
        // explicit -mouse-x/-mouse-y force the cursor every frame: a GL
        // drive becomes deterministic (the null loop always was)
        if (g_mouse_forced) {
            glfwSetCursorPos(g_win, double(g_mouse_x), double(g_mouse_y))
        }
        let now = glfwGetTime()
        var dt  = float(now - last)
        last = now
        if (dt > 0.05) { dt = 0.05 }  // clamp like the old build
        let cp      = glfwGetCursorPos(g_win)
        var mx      = cp.x
        var my      = cp.y
        var clicked = false
        for (cf in g_click_frames) {
            if (frame == cf) { clicked = true }
        }
        // Physical mouse input is an edge, not a held level. Without this,
        // the click that dismisses the intro can leak into the freshly opened
        // menu and start the default game before the user can choose.
        let mouse_down = glfwGetMouseButton(g_win, 0) == 1
        if (lmb_pressed(mouse_down)) { clicked = true }
        // SPACE = the shooter's pulse button, edge-detected; -keys
        // SPACE=FROM-TO holds it over frame ranges (verification)
        let space    = glfwGetKey(g_win, GLFW_KEY_SPACE) == 1
        var pulse    = false
        if (space && g_space_prev == false) { pulse = true }
        g_space_prev = space
        var ki = 0
        while (ki < length(g_pulse_frames)) {
            if (frame >= g_pulse_frames[ki] && frame <= g_pulse_frames[ki + 1]) { pulse = true }
            ki = ki + 2
        }
        // keyboard: maze movement + menu navigation (edge-detected)
        var fwd = 0.0
        var side = 0.0
        var turn = 0.0
        let in_maze = gs == GameState.maze
        if (glfwGetKey(g_win, GLFW_KEY_W) == 1 || (in_maze && glfwGetKey(g_win, GLFW_KEY_UP) == 1)) { fwd = fwd + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_S) == 1 || (in_maze && glfwGetKey(g_win, GLFW_KEY_DOWN) == 1)) { fwd = fwd - 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_A) == 1) { side = side - 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_D) == 1) { side = side + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_LEFT) == 1) { turn = turn + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_RIGHT) == 1) { turn = turn - 1.0 }
        // maze mouse camera: LMB walks forward, RMB walks back, the
        // horizontal mouse motion turns the view
        if (in_maze) {
            if (glfwGetMouseButton(g_win, 0) == 1) { fwd = fwd + 1.0 }
            if (glfwGetMouseButton(g_win, 1) == 1) { fwd = fwd - 1.0 }
            if (g_look_init) {
                mz_look(mx - g_look_x)
            }
            g_look_x = mx
            g_look_init = true
        } else {
            g_look_init = false
        }
        gm_move_fwd = fwd
        gm_move_side = side
        gm_move_turn = turn
        let up_now = glfwGetKey(g_win, GLFW_KEY_UP) == 1
        let down_now = glfwGetKey(g_win, GLFW_KEY_DOWN) == 1
        let enter_now = glfwGetKey(g_win, GLFW_KEY_ENTER) == 1
        gm_menu_up_edge = up_now && g_up_prev == false
        gm_menu_down_edge = down_now && g_down_prev == false
        gm_menu_start_edge = enter_now && g_enter_prev == false
        g_up_prev = up_now
        g_down_prev = down_now
        g_enter_prev = enter_now
        // ESC: menu -> quit, any game -> back to the menu
        let esc_now = glfwGetKey(g_win, GLFW_KEY_ESCAPE) == 1
        if (esc_now && g_esc_prev == false) {
            if (gs == GameState.menu || gs == GameState.opening) {
                g_quit = true
            } else {
                gm_go_menu()
            }
        }
        g_esc_prev = esc_now
        if (glfwWindowShouldClose(g_win) != 0) { g_quit = true }
        gm_frame(dt, mx, my, clicked, pulse)
        app_update_window_title()
        // maze movement voices sound only in the real GL/audio shell;
        // headless selftests/goldens stay silent and deterministic
        mz_audio = gs == GameState.maze
        // the maze owns the mouse while it is active; the menu needs a
        // free cursor for its UP/DOWN/centre click zones
        if (gs == GameState.maze) {
            if (g_maze_captured == false) {
                glfwSetInputMode(g_win, int(GLFW_CURSOR), int(GLFW_CURSOR_DISABLED))
                g_maze_captured = true
                g_look_init = false
            }
        } elif (g_maze_captured) {
            glfwSetInputMode(g_win, int(GLFW_CURSOR), int(GLFW_CURSOR_NORMAL))
            g_maze_captured = false
            g_look_init = false
        }
        ao_sync()
        // maze audio lives in the same audio context as the voice; the
        // wind starts on entry and is silenced on return to the menu
        if (gs == GameState.maze) {
            if (g_maze_audio == false) {
                ao_wind_start()
                g_maze_audio = true
            }
            ao_sfx_frame()
            ao_wind_frame()
        } elif (g_maze_audio) {
            ao_wind_stop()
            g_maze_audio = false
        }
        unsafe(heap_collect_if_needed())
        glfwSwapBuffers(g_win)
        frame ++
        if (g_max_frames > 0 && frame >= g_max_frames) { g_quit = true }
    }
    print("POLYCHECK tris {I3.poly_tris()} frames {I3.poly_frames()} (want equal)\n")
    glfwDestroyWindow(g_win)
    g_win = null
    glfwTerminate()
}

// [no_jit]: reaches heap_collect; the JIT requires collector-touching
// functions (with walkable for-loop vars) to stay interpreted
[no_jit]
def null_loop {
    print("ONETRI backend=null\n")
    unsafe(heap_collect(true, false))
    I3.init(RenderBackend.none)
    I3.shot(g_shot_path, g_shot_frame)
    I3.shot_dir(g_shot_dir, g_shot_dfrom, g_shot_dto)
    gm_init()
    if (g_start_menu) {
        gm_start_menu(g_menu_select)
    }
    var frame = 0
    var quit  = false
    while (quit == false) {
        var clicked = false
        for (cf in g_click_frames) {
            if (frame == cf) { clicked = true }
        }
        // -keys SPACE=FROM-TO holds the pulse button over the ranges
        var pulse = false
        var ki = 0
        while (ki < length(g_pulse_frames)) {
            if (frame >= g_pulse_frames[ki] && frame <= g_pulse_frames[ki + 1]) { pulse = true }
            ki = ki + 2
        }
        // headless loop: no keyboard and no audio device; scripted
        // tests drive gm_frame directly or use the click frames
        gm_move_fwd = 0.0
        gm_move_side = 0.0
        gm_move_turn = 0.0
        gm_menu_up_edge = false
        gm_menu_down_edge = false
        gm_menu_start_edge = false
        gm_frame(1.0 / 60.0, g_mouse_x, g_mouse_y, clicked, pulse)
        unsafe(heap_collect_if_needed())
        frame ++
        if (g_max_frames > 0 && frame >= g_max_frames) { quit = true }
    }
    print("POLYCHECK tris {I3.poly_tris()} frames {I3.poly_frames()} (want equal)\n")
    // end-of-run state snapshot for scripted E2E runs (gs: 0 title,
    // 1 catching, 2 win, 3 theater, 4 gameover, 5 shmup)
    print("STATE gs={int(gs)} score={score} lives={lives} kills={sh_kills} wave={sh_wave} grazes={sh_grazes} bullets={length(sh_bx)} enemies={length(sh_ex)}\n")
}

// [no_jit]: reaches heap_collect (see gl_loop above); main itself is
// thin glue - the interpreted dispatch is correct and JIT-safe by rule
[export, no_jit]
def main {
    parse_cli()
    if (g_selftest) {
        let fails = st_all()
        if (fails > 0) {
            print("SELFTEST RESULT FAILED {fails}\n")
        } else {
            print("SELFTEST RESULT OK\n")
        }
        return
    }
    // runtime TTS mode (PLAN ADDENDUM #5): -say TEXT synthesizes the
    // line, plays it through the real voice stack, ticks it to the end,
    // and reports. Headless on the null backend (wav decode is offline).
    if (g_say_text != "") {
        let ok = tts_say_text(g_say_text)
        if (ok == false) {
            print("TTS STATE unavailable\n")
        } else {
            var ticks = 0
            while (voice_playing && ticks < 6000) {
                vs_tick(1.0 / 60.0)
                ticks = ticks + 1
            }
            print("TTS STATE done frames={ticks}\n")
        }
        return
    }
    if (g_backend == RenderBackend.gl) {
        if (g_web_audio) {
            // no SharedArrayBuffer in this document: the dasAudio device
            // cannot start; the clips go to the page's own AudioContext
            // over the print channel instead (engine/audio_out.das)
            set_web_audio(true)
            print("audio: web bridge\n")
            gl_loop()
        } else {
            with_audio_system() $( ) {
                gl_loop()
            }
        }
    } else {
        null_loop()
    }
}
