options gen2
options gc
// ------------------------------------------------------------------------
// Forest Maze application shell: window + frame loop + input + CLI.
//   daslang maze/app.das -- [-backend gl|null] [-seed N] [-max-frames N]
//     [-selftest] [-auto-solve] [-place x,y,yaw]
//     [-shot PATH -shot-frame F] [-keys W=10-120,R=200-260]
// Mouse: look around (captured cursor), LMB forward, RMB back. The
// view is limited to 2 m and blends into the grey fog background.
// Keyboard: WASD move/strafe, LEFT/RIGHT turn, ESC quit. The scripted
// -keys plan holds keys over frame ranges (verification); -auto-solve
// drives the deterministic solver instead. Null backend = headless.
// Exit prints STATE px,py,yaw,won,time,frames,seed (gs-like snapshot).
// ------------------------------------------------------------------------
require math
require glfw/glfw_boost
require ../engine/pixfont.das
require ../maze/maze_sim.das
require ../maze/maze_render.das
require ../maze/selftest.das
require daslib/strings_boost
require ../engine/cli.das
require audio/audio_boost
require ../engine/sfx.das
require ../engine/space.das
require ../engine/audio_out.das
require ../engine/api.das

var g_backend = RenderBackend.gl
var g_max_frames = 0
var g_seed = 7
var g_selftest = false
var g_auto = false
var g_win : GLFWwindow? = null
var g_quit = false
var g_shot_path = ""
var g_shot_frame = -1
var g_shot_dir = ""
var g_shot_from = -1
var g_shot_to = -1
var g_place = false
var g_place_x = 0.5
var g_place_y = 0.5
var g_place_yaw = 0.0
var g_look_x = 0.0
var g_look_init = false

// scripted key holds: key char + frame range
var g_pk : array<int>
var g_pf0 : array<int>
var g_pf1 : array<int>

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
        } elif (a == "-seed") {
            if (i + 1 >= na) { panic("APP ERROR: -seed needs a value") }
            g_seed = cli_int(cli_tail[i + 1], "-seed")
            i = i + 1
        } elif (a == "-selftest") {
            g_selftest = true
        } elif (a == "-auto-solve") {
            g_auto = true
        } elif (a == "-shot") {
            if (i + 1 >= na) { panic("APP ERROR: -shot needs a value") }
            g_shot_path = cli_tail[i + 1]
            i = i + 1
        } elif (a == "-shot-dir") {
            if (i + 1 >= na) { panic("APP ERROR: -shot-dir needs a value") }
            // "DIR FROM-TO" - two values, so one extra token is consumed
            let fr = split_by_chars(cli_tail[i + 2], "-")
            if (length(fr) != 2) {
                panic("APP ERROR: -shot-dir range expects FROM-TO, got '{cli_tail[i + 2]}'")
            }
            g_shot_dir = cli_tail[i + 1]
            g_shot_from = cli_int(fr[0], "-shot-dir from")
            g_shot_to = cli_int(fr[1], "-shot-dir to")
            i = i + 2
        } elif (a == "-shot-frame") {
            if (i + 1 >= na) { panic("APP ERROR: -shot-frame needs a value") }
            g_shot_frame = cli_int(cli_tail[i + 1], "-shot-frame")
            i = i + 1
        } elif (a == "-place") {
            if (i + 1 >= na) { panic("APP ERROR: -place needs a value") }
            let parts = split_by_chars(cli_tail[i + 1], ",")
            if (length(parts) != 3) {
                panic("APP ERROR: -place expects x,y,yaw, got '{cli_tail[i + 1]}'")
            }
            g_place_x = cli_float(parts[0], "-place x")
            g_place_y = cli_float(parts[1], "-place y")
            g_place_yaw = cli_float(parts[2], "-place yaw")
            g_place = true
            i = i + 1
        } elif (a == "-keys") {
            if (i + 1 >= na) { panic("APP ERROR: -keys needs a value") }
            // "W=10-120,R=200-260" (L/R = the turn arrows)
            let entries = split_by_chars(cli_tail[i + 1], ",")
            for (e in entries) {
                let kv = split_by_chars(e, "=")
                if (length(kv) != 2) {
                    panic("APP ERROR: -keys entry expects KEY=FROM-TO, got '{e}'")
                }
                let fr = split_by_chars(kv[1], "-")
                if (length(fr) != 2) {
                    panic("APP ERROR: -keys range expects FROM-TO, got '{kv[1]}'")
                }
                var kc = 0
                if (kv[0] == "W") { kc = 87 }
                elif (kv[0] == "A") { kc = 65 }
                elif (kv[0] == "S") { kc = 83 }
                elif (kv[0] == "D") { kc = 68 }
                elif (kv[0] == "L") { kc = 263 }
                elif (kv[0] == "R") { kc = 262 }
                elif (kv[0] == "U") { kc = 265 }
                elif (kv[0] == "N") { kc = 264 }
                if (kc == 0) {
                    panic("APP ERROR: -keys key must be W|A|S|D|L|R|U|N, got '{kv[0]}'")
                }
                push(g_pk, kc)
                push(g_pf0, cli_int(fr[0], "-keys from"))
                push(g_pf1, cli_int(fr[1], "-keys to"))
            }
            i = i + 1
        } else {
            panic("APP ERROR: unknown argument '{a}' (see the header comment)")
        }
        i = i + 1
    }
}

// gather input: the scripted plan + (gl mode) the real keyboard
def gather_input(frame : int; var fwd, side, turn : float&) {
    for (i in range(length(g_pk))) {
        if (frame >= g_pf0[i] && frame < g_pf1[i]) {
            let kc = g_pk[i]
            if (kc == GLFW_KEY_W) { fwd = fwd + 1.0 }
            elif (kc == GLFW_KEY_S) { fwd = fwd - 1.0 }
            elif (kc == GLFW_KEY_A) { side = side - 1.0 }
            elif (kc == GLFW_KEY_D) { side = side + 1.0 }
            elif (kc == GLFW_KEY_LEFT) { turn = turn + 1.0 }
            elif (kc == GLFW_KEY_RIGHT) { turn = turn - 1.0 }
        }
    }
    if (g_backend == RenderBackend.gl) {
        if (glfwGetKey(g_win, GLFW_KEY_W) == 1 || glfwGetKey(g_win, GLFW_KEY_UP) == 1) { fwd = fwd + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_S) == 1 || glfwGetKey(g_win, GLFW_KEY_DOWN) == 1) { fwd = fwd - 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_A) == 1) { side = side - 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_D) == 1) { side = side + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_LEFT) == 1) { turn = turn + 1.0 }
        if (glfwGetKey(g_win, GLFW_KEY_RIGHT) == 1) { turn = turn - 1.0 }
        // mouse camera: LMB forward, RMB back, motion turns the view
        if (glfwGetMouseButton(g_win, 0) == 1) { fwd = fwd + 1.0 }
        if (glfwGetMouseButton(g_win, 1) == 1) { fwd = fwd - 1.0 }
        let cp = glfwGetCursorPos(g_win)
        if (g_look_init) {
            mz_look(float(cp.x - g_look_x))
        }
        g_look_x = cp.x
        g_look_init = true
        if (glfwGetKey(g_win, GLFW_KEY_ESCAPE) == 1) { g_quit = true }
    }
}

def mz_step_frame(dt : float; frame : int) {
    sp_begin_frame(frame)
    if (g_auto) {
        mz_ap_frame(dt)
    } else {
        var fwd = 0.0
        var side = 0.0
        var turn = 0.0
        gather_input(frame, fwd, side, turn)
        mz_update(dt, fwd, side, turn)
    }
    sp_tick(frame)
    mz_scan_step()
}

def gl_loop {
    if (glfwInit() == 0) {
        panic("can't init glfw")
    }
    glfwInitOpenGL(3, 3)
    g_win = glfwCreateWindow(I3.scr_w(), I3.scr_h(), "Forest Maze", null, null)
    if (g_win == null) {
        panic("can't create window")
    }
    glfwMakeContextCurrent(g_win)
    // the maze camera is mouse-driven: capture the cursor
    glfwSetInputMode(g_win, int(GLFW_CURSOR), int(GLFW_CURSOR_DISABLED))
    print("MAZE backend=gl\n")
    unsafe(heap_collect(true, false))
    mz_reset(g_seed)
    // real GL/audio shell: footsteps, wall friction and impacts
    mz_audio = true
    if (g_place) {
        fp_x = g_place_x
        fp_y = g_place_y
        fp_yaw = g_place_yaw
        scan_on = false
    }
    var fbw = 0
    var fbh = 0
    glfwGetFramebufferSize(g_win, fbw, fbh)
    I3.viewport(fbw, fbh)
    I3.shot(g_shot_path, g_shot_frame)
    I3.shot_dir(g_shot_dir, g_shot_from, g_shot_to)
    mzr_init(RenderBackend.gl)
    var frame = 0
    var last : double = glfwGetTime()
    while (g_quit == false) {
        glfwPollEvents()
        let now = glfwGetTime()
        var dt = float(now - last)
        last = now
        if (dt > 0.05) { dt = 0.05 }
        mz_step_frame(dt, frame)
        ao_sfx_frame()
        ao_wind_frame()
        I3.frame() $() {
            mzr_frame()
        }
        // after the win scan finished, click starts the next maze
        if (mz_win_wait && glfwGetMouseButton(g_win, 0) == 1) {
            sfx_play("click")
            mz_reset(mz_cur_seed + 1)
        }
        unsafe(heap_collect_if_needed())
        glfwSwapBuffers(g_win)
        frame = frame + 1
        if (g_max_frames > 0 && frame >= g_max_frames) { g_quit = true }
    }
    print("STATE px={fp_x:.2} py={fp_y:.2} yaw={fp_yaw:.2} won={mz_won ? 1 : 0} time={mz_time_str()} frames={frame} seed={mz_cur_seed}\n")
    print("POLYCHECK tris {I3.poly_tris()} frames {I3.poly_frames()}\n")
    glfwDestroyWindow(g_win)
    g_win = null
    glfwTerminate()
}

def null_loop {
    print("MAZE backend=null\n")
    unsafe(heap_collect(true, false))
    mz_reset(g_seed)
    mzr_init(RenderBackend.none)
    if (g_place) {
        fp_x = g_place_x
        fp_y = g_place_y
        fp_yaw = g_place_yaw
        scan_on = false
    }
    var frame = 0
    while (g_quit == false) {
        mz_step_frame(1.0 / 60.0, frame)
        I3.frame() $() {
            mzr_frame()
        }
        frame = frame + 1
        if (g_auto && mz_win_wait) { g_quit = true }   // solved: stop the clock
        if (g_max_frames > 0 && frame >= g_max_frames) { g_quit = true }
    }
    print("STATE px={fp_x:.2} py={fp_y:.2} yaw={fp_yaw:.2} won={mz_won ? 1 : 0} time={mz_time_str()} frames={frame} seed={mz_cur_seed}\n")
    print("POLYCHECK tris {I3.poly_tris()} frames {I3.poly_frames()}\n")
}

[export]
def main {
    parse_cli()
    if (g_selftest) {
        let fails = st_maze_all()
        if (fails > 0) {
            print("MZTEST RESULT FAILED {fails}\n")
        } else {
            print("MZTEST RESULT OK\n")
        }
        return
    }
    if (g_backend == RenderBackend.gl) {
        with_audio_system() $( ) {
            sfx_setup_device()
            ao_wind_start()
            gl_loop()
        }
    } else {
        null_loop()
    }
}
