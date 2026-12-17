options gen2
// ------------------------------------------------------------------------
// OneTri main - state machine and the per-frame single-triangle
// dispatch, ported from the verified 2022 build (requirements R1, R5,
// R7, R10; M4 adds the real theater; ADDENDUM #28 adds the game menu
// and embeds the Forest Maze as a selectable game).
//
// Boot: the 2022 tri.das opening (three-second red triangle, juggling,
// moving, talking/dancing, click-to-purr, thank-you and lets-play beats)
// is adapted to the single-triangle renderer. Its final prompt opens the
// existing game menu; -menu remains a verification/launcher shortcut.
// The menu shows one game at a time with UP/DOWN buttons; the centre
// starts it.
//
// States: opening -> menu -> catching | shmup | maze, catching ->
// win_cutscene -> theater, shmup -> gameover -> menu. ESC in a game
// returns to the menu (ESC in the menu quits); the engine shell calls
// gm_go_menu() for that.
//
// Per-frame triangle: theater shows one model polygon in sequence;
// the maze cycles its projected scene faces; while a scan runs, the
// triangle is one pixel-quad of the text; otherwise each state has its
// idle triangle. Exactly one triangle per frame, always.
// ------------------------------------------------------------------------
require math
require ../engine/api.das
require ../engine/pixfont.das
require ../engine/sound.das
require ../engine/sfx.das
require ../engine/space.das
require ../game/game_shared.das
require ../game/menu.das
require ../game/tts.das
require ../game/catch_sim.das
require ../game/theater.das
require ../game/shmup_sim.das
require ../maze/maze_sim.das
require ../maze/maze_render.das

var mpos = float2(640.0, 400.0)
var frame = 0

// keyboard state fed by the engine shell (maze movement and menu nav)
var gm_move_fwd = 0.0
var gm_move_side = 0.0
var gm_move_turn = 0.0
var gm_menu_up_edge = false
var gm_menu_down_edge = false
var gm_menu_start_edge = false

enum TriIntroPhase {
    start
    juggling
    moving
    talking1
    talking2
    waiting
    purring
    tank
    letsplay
    tags
}

var tri_phase = TriIntroPhase.start
var tri_phase_start = 0.0
var tri_open_a = float2(300.0, 500.0)
var tri_open_b = float2(200.0, 600.0)
var tri_open_c = float2(400.0, 600.0)
var tri_open_base_a = float2(300.0, 500.0)
var tri_open_base_b = float2(200.0, 600.0)
var tri_open_base_c = float2(400.0, 600.0)
var tri_open_sound = ""

// the idle triangle of a state: centered at (cx, cy), size/angle, flat color
def gm_tri(cx, cy, sz, ang : float; col : float3) {
    let a = tri_vert(cx, cy, sz, ang, 0)
    let b = tri_vert(cx, cy, sz, ang, 1)
    let c = tri_vert(cx, cy, sz, ang, 2)
    I3.tri(a.x, a.y, b.x, b.y, c.x, c.y, col)
}

def gm_open_save {
    tri_open_base_a = tri_open_a
    tri_open_base_b = tri_open_b
    tri_open_base_c = tri_open_c
}

def gm_open_phase(p : TriIntroPhase) {
    tri_phase = p
    tri_phase_start = time_now
    if (p == TriIntroPhase.start) {
        // The original starts with the red triangle itself, not a title
        // card. Keep it visible for the full three-second intro beat.
        scan_on = false
        scan_cycles = false
    } elif (p == TriIntroPhase.tags) {
        build_scan("CLICK TO PLAY", -1, I3.scr_h() - 120, 5, true)
        scan_cycles = true
    } else {
        scan_on = false
    }
}

def gm_open_request_sound(name : string) {
    if (key_exists(clips, name)) {
        vs_request(name)
        tri_open_sound = name
    } else {
        tri_open_sound = ""
    }
}

def gm_open_init {
    let sw = float(I3.scr_w()) / 1280.0
    let sh = float(I3.scr_h()) / 800.0
    tri_open_a = float2(300.0 * sw, 500.0 * sh)
    tri_open_b = float2(200.0 * sw, 600.0 * sh)
    tri_open_c = float2(400.0 * sw, 600.0 * sh)
    gm_open_save()
    gm_open_phase(TriIntroPhase.start)
}

def gm_open_update(clicked : bool) {
    let t = time_now
    let elapsed = time_now - tri_phase_start
    let sw = float(I3.scr_w()) / 1280.0
    let sh = float(I3.scr_h()) / 800.0
    if (tri_phase == TriIntroPhase.start) {
        if (elapsed >= 3.0) {
            gm_open_phase(TriIntroPhase.juggling)
        }
    } elif (tri_phase == TriIntroPhase.juggling) {
        // The original's three-vertex juggling motion, expressed as one
        // triangle (the 2026 renderer intentionally submits one polygon).
        var seed : uint = uint(abs(sin(t)) * 1000000.0) + 1u
        let jitter = random_float(seed)
        tri_open_a.y = tri_open_a.y + sin(t) * ((jitter * 20.0 + 235.0 + tri_open_a.x * 0.5) / 100.0) * sh
        let swing = abs(sin(elapsed * 1.5))
        tri_open_b.x = tri_open_b.x + ((600.0 * sw + jitter) - tri_open_b.x) * swing
        tri_open_a.x = 300.0 * sw + (100.0 * sw - 300.0 * sw) * cos(t)
        if (elapsed >= 6.0) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.moving)
        }
    } elif (tri_phase == TriIntroPhase.moving) {
        let k = elapsed / 10.0
        tri_open_a.x = tri_open_a.x + (640.0 * sw - tri_open_a.x) * k
        tri_open_a.y = tri_open_a.y + (100.0 * sh - tri_open_a.y) * k
        tri_open_b.x = tri_open_b.x + (200.0 * sw - tri_open_b.x) * k
        tri_open_b.y = tri_open_b.y + (600.0 * sh - tri_open_b.y) * k
        tri_open_c.x = tri_open_c.x + (1080.0 * sw - tri_open_c.x) * k
        tri_open_c.y = tri_open_c.y + (600.0 * sh - tri_open_c.y) * k
        if (elapsed >= 10.0) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.talking1)
            gm_open_request_sound("tri_sussy")
        }
    } elif (tri_phase == TriIntroPhase.talking1) {
        let bounce = sin(t * 15.0) * 100.0 * sh
        tri_open_a = tri_open_base_a + float2(0.0, bounce)
        tri_open_b = tri_open_base_b + float2(0.0, -bounce)
        tri_open_c = tri_open_base_c + float2(0.0, -bounce)
        if (elapsed >= 2.8) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.talking2)
            gm_open_request_sound("tri_dance")
        }
    } elif (tri_phase == TriIntroPhase.talking2) {
        let d = elapsed > 0.05 ? elapsed : 0.05
        tri_open_a = tri_open_base_a + float2(cos(t * 100.0) * 10.0 / d, sin(t * 15.0) * 100.0 * sh + cos(t * 90.0) * 10.0 / d)
        tri_open_b = tri_open_base_b + float2(cos(t * 260.0) * 10.0 / d, -sin(t * 15.0) * 100.0 * sh / d)
        tri_open_c = tri_open_base_c + float2(cos(t * 187.0) * 10.0 / d, -sin(t * 15.0) * 100.0 * sh + cos(t * 165.0) * 10.0 / d)
        if (elapsed >= 8.2) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.waiting)
        }
    } elif (tri_phase == TriIntroPhase.waiting) {
        tri_open_a = tri_open_base_a
        tri_open_b = tri_open_base_b
        tri_open_c = tri_open_base_c
        let center = (tri_open_base_a + tri_open_base_b + tri_open_base_c) / 3.0
        // Slightly forgiving hit margin so the visible target is easy to
        // click even when the cursor lands near an edge.
        let ha = center + (tri_open_base_a - center) * 1.08
        let hb = center + (tri_open_base_b - center) * 1.08
        let hc = center + (tri_open_base_c - center) * 1.08
        if (clicked && tri_intersect(ha.x, ha.y, hb.x, hb.y, hc.x, hc.y, mpos)) {
            sfx_play("click")
            gm_open_phase(TriIntroPhase.purring)
            gm_open_request_sound("tri_purr")
        }
    } elif (tri_phase == TriIntroPhase.purring) {
        // A clear, immediate visual confirmation: the triangle visibly
        // throbs while the original purr clip plays.
        let center = (tri_open_base_a + tri_open_base_b + tri_open_base_c) / 3.0
        let pulse = 1.0 + 0.11 * sin(elapsed * 10.0)
        tri_open_a = center + (tri_open_base_a - center) * pulse
        tri_open_b = center + (tri_open_base_b - center) * pulse
        tri_open_c = center + (tri_open_base_c - center) * pulse
        if ((tri_open_sound != "" && voice_cur != tri_open_sound) || (tri_open_sound == "" && elapsed >= 2.0) || elapsed >= 12.0) {
            gm_open_phase(TriIntroPhase.tank)
            gm_open_request_sound("tri_thank")
        }
    } elif (tri_phase == TriIntroPhase.tank) {
        let k = elapsed / 5.0
        tri_open_a.x = tri_open_a.x + (640.0 * sw - tri_open_a.x) * k
        tri_open_a.y = tri_open_a.y + (100.0 * sh - tri_open_a.y) * k
        tri_open_b.x = tri_open_b.x + (200.0 * sw - tri_open_b.x) * k
        tri_open_b.y = tri_open_b.y + (600.0 * sh - tri_open_b.y) * k
        tri_open_c.x = tri_open_c.x + (1080.0 * sw - tri_open_c.x) * k
        tri_open_c.y = tri_open_c.y + (600.0 * sh - tri_open_c.y) * k
        if (elapsed >= 5.0) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.letsplay)
            gm_open_request_sound("tri_letsplay")
        }
    } elif (tri_phase == TriIntroPhase.letsplay) {
        tri_open_a.x = tri_open_a.x + sin(sin(t)) * sw
        tri_open_a.y = tri_open_a.y + cos(cos(t)) * sh
        if (elapsed >= 2.0) {
            gm_open_save()
            gm_open_phase(TriIntroPhase.tags)
        }
    } elif (tri_phase == TriIntroPhase.tags && clicked) {
        sfx_play("click")
        gm_start_menu(0)
    }
}

def gm_open_draw {
    if ((tri_phase == TriIntroPhase.start || tri_phase == TriIntroPhase.tags) && scan_on) {
        trace_stamp()
    } else {
        var col = float3(1.0, 0.2, 0.2)
        if (tri_phase == TriIntroPhase.talking2) {
            col = float3(0.55 + 0.45 * sin(time_now * 2.1), 0.55 + 0.45 * sin(time_now * 2.7), 0.55 + 0.45 * sin(time_now * 3.3))
        } elif (tri_phase == TriIntroPhase.purring) {
            let glow = 0.65 + 0.35 * (0.5 + 0.5 * sin((time_now - tri_phase_start) * 10.0))
            col = float3(0.2, glow, 0.8)
        }
        I3.tri(tri_open_a.x, tri_open_a.y, tri_open_b.x, tri_open_b.y, tri_open_c.x, tri_open_c.y, col)
    }
}

def gm_menu_announce {
    // These existing voice lines explain the two main modes while the
    // selection changes; maze gets a clear UI chime instead.
    if (menu_sel == 0) {
        say("intro")
    } elif (menu_sel == 1) {
        say("shoot")
    } else {
        sfx_play("chime")
    }
}

def gm_start_menu(sel : int) {
    gs = GameState.menu
    scan_on = false
    I3.bg(0.0, 0.0, 0.0)
    menu_set(sel)
    gm_menu_announce()
}

def gm_menu_draw {
    let sw = float(I3.scr_w())
    let sh = float(I3.scr_h())
    var cx = sw * 0.5
    var cy = sh * 0.52
    var size = 68.0
    var ang = time_now * 0.7
    var col = float3(1.0, 0.55, 0.12)
    if (menu_sel == 0) {
        // Catch: a warm, bobbing target triangle.
        cx = sw * 0.5 + sin(time_now * 1.7) * sw * 0.12
        cy = sh * 0.52 + sin(time_now * 3.4) * sh * 0.035
    } elif (menu_sel == 1) {
        // Shooter: a cool-colored ship that tracks the mouse.
        cx = mpos.x
        cy = sh * 0.82
        size = 54.0
        col = float3(0.2, 0.85, 1.0)
    } else {
        // Maze: a green compass-like pointer.
        cy = sh * 0.52
        size = 78.0
        ang = time_now * 0.25
        col = float3(0.3, 1.0, 0.45)
    }
    // Keep the one-triangle rule: the pointer is the only geometry, and
    // occasional scan frames let the selected text/status advance too.
    if (scan_on && frame % 24 == 0) {
        trace_stamp()
    } else {
        gm_tri(cx, cy, size, ang, col)
    }
}

def gm_go_menu {
    gm_start_menu(menu_sel)
}

def gm_start_catch {
    scan_on = false
    gs = GameState.catching
    reset_catch()
    catch_start = time_now
    say("intro")
}

def gm_start_shmup {
    // the intro line is about catching, so the shooter plays its own
    // line (piper, same narrator)
    scan_on = false
    gs = GameState.shmup
    reset_shmup()
    say("shoot")
}

def gm_start_maze {
    gs = GameState.maze
    scan_on = false
    mz_reset(7)
    mzr_setup()
}

def gm_start_selected {
    if (menu_sel == 0) {
        gm_start_catch()
    } elif (menu_sel == 1) {
        gm_start_shmup()
    } else {
        gm_start_maze()
    }
}

def gm_init {
    frame = 0
    time_now = 0.0
    gs = GameState.opening
    mpos = float2(640.0, 400.0)
    gm_move_fwd = 0.0
    gm_move_side = 0.0
    gm_move_turn = 0.0
    gm_menu_up_edge = false
    gm_menu_down_edge = false
    gm_menu_start_edge = false
    menu_sel = 0
    vs_reset()
    tri_open_sound = ""
    th_init_models()
    theater_trace = false
    theater_pt = 0.0
    gm_open_init()
}

def gm_frame(dt : float; mx, my : float; clicked, pulse : bool) {
    time_now = time_now + dt
    frame = frame + 1
    mpos = float2(mx, my)
    vs_tick(dt)
    if (gs == GameState.opening) {
        gm_open_update(clicked)
    } elif (gs == GameState.menu) {
        var acted = false
        if (gm_menu_up_edge) {
            menu_move(-1)
            gm_menu_announce()
            gm_menu_up_edge = false
            acted = true
        }
        if (gm_menu_down_edge) {
            menu_move(1)
            gm_menu_announce()
            gm_menu_down_edge = false
            acted = true
        }
        if (gm_menu_start_edge) {
            gm_menu_start_edge = false
            gm_start_selected()
            acted = true
        }
        if (acted == false && clicked) {
            sfx_play("click")
            let old_sel = menu_sel
            if (menu_click(mpos.x, mpos.y) == 1) {
                gm_start_selected()
            } elif (menu_sel != old_sel) {
                gm_menu_announce()
            }
        }
    } elif (gs == GameState.catching) {
        if (said_go == false && time_now - catch_start > 1.5) {
            said_go = true
            say("go")
        }
        update_catch(dt)
        if (clicked && gs == GameState.catching) {
            try_catch_click(mpos)
        }
    } elif (gs == GameState.win_cutscene) {
        if (clicked) {
            gs = GameState.theater
            load_model(0)
            scan_on = false
            theater_trace = false
            theater_pt = 0.0
            say("theater")
        }
    } elif (gs == GameState.theater) {
        update_theater(dt)
        if (clicked) {
            sfx_play("click")
            load_model((model_i + 1) % length(model_list))
            scan_on = false
            theater_trace = false
            theater_pt = 0.0
        }
    } elif (gs == GameState.shmup) {
        // the pulse key OR-accumulates: a tap or a hold during a scan
        // (the sim is frozen, the pulse is gated) must not be lost -
        // update_shmup consumes it on the first live frame
        sh_pulse_key = pulse || sh_pulse_key
        update_shmup(dt, mpos)
    } elif (gs == GameState.maze) {
        // the maze is a full game inside the same engine and the same
        // one-triangle frame: simulation + acoustics + scan stepping
        let fnow = frame
        sp_begin_frame(fnow)
        mz_update(dt, gm_move_fwd, gm_move_side, gm_move_turn)
        sp_tick(fnow)
        mz_scan_step()
        if (mz_win_wait && clicked) {
            sfx_play("click")
            mz_reset(mz_cur_seed + 1)
        }
    } elif (gs == GameState.gameover) {
        if (clicked) {
            sfx_play("click")
            gm_go_menu()
        }
    }
    // ---- the frame's one triangle (dispatch as the 2022 build)
    I3.frame() $() {
    // the maze advances its own scan in mz_scan_step; every other
    // state shares the theater trace helper
    if (gs != GameState.maze) {
        th_trace_frame()
    }
    if (gs == GameState.opening) {
        gm_open_draw()
    } elif (gs == GameState.menu) {
        gm_menu_draw()
    } elif (gs == GameState.catching) {
        if (scan_on) {
            trace_stamp()
        } elif (run_on) {
            let p = ring_pos()
            gm_tri(p.x, p.y, tri_size, tri_ang, float3(tri_cr, tri_cg, tri_cb))
        } else {
            var pc = corner_xy(0)
            if (run_from >= 0) {
                pc = corner_xy(run_to)
            } else {
                pc = float2(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.68)
            }
            gm_tri(pc.x, pc.y, tri_size, tri_ang, float3(tri_cr, tri_cg, tri_cb))
        }
    } elif (gs == GameState.win_cutscene) {
        if (scan_on) {
            trace_stamp()
        } else {
            let wpulse = 90.0 + sin(time_now * 5.0) * 20.0
            gm_tri(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.55, wpulse, time_now * 0.8, float3(1.0, 0.85, 0.3))
        }
    } elif (gs == GameState.theater) {
        th_draw()
    } elif (gs == GameState.shmup) {
        // wave/boss scans trace 1 px per frame; spawns pause meanwhile
        if (scan_on) {
            trace_stamp()
        } else {
            sh_draw(mpos)
        }
    } elif (gs == GameState.maze) {
        mzr_frame()
    } elif (gs == GameState.gameover) {
        if (scan_on) {
            trace_stamp()
        } else {
            gm_tri(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 30.0, 0.5, float3(0.5, 0.1, 0.1))
        }
    }
    }
}

def gm_shutdown {
}
