options gen2
// ------------------------------------------------------------------------
// OneTri main - state machine and the per-frame single-triangle
// dispatch, ported from the verified 2022 build (requirements R1, R5,
// R7, R10; M4 adds the real theater; ADDENDUM #28 adds the game menu
// and embeds the Forest Maze as a selectable game).
//
// Boot: the original 2022 title scan (TRIANGLE / 1 POLYGON ONLY /
// LEFT CATCH RIGHT SHOOT / CLICK TO START) is unchanged. A click opens
// the menu; the clicked half preselects CATCH or SHOOTER, so the
// original split still has meaning. The menu shows one game at a time
// with UP/DOWN buttons; the centre starts it.
//
// States: title -> menu -> catching | shmup | maze, catching ->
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

// the idle triangle of a state: centered at (cx, cy), size/angle, flat color
def gm_tri(cx, cy, sz, ang : float; col : float3) {
    let a = tri_vert(cx, cy, sz, ang, 0)
    let b = tri_vert(cx, cy, sz, ang, 1)
    let c = tri_vert(cx, cy, sz, ang, 2)
    I3.tri(a.x, a.y, b.x, b.y, c.x, c.y, col)
}

def gm_start_menu(sel : int) {
    gs = GameState.menu
    scan_on = false
    I3.bg(0.0, 0.0, 0.0)
    menu_set(sel)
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
    gs = GameState.title
    mpos = float2(640.0, 400.0)
    gm_move_fwd = 0.0
    gm_move_side = 0.0
    gm_move_turn = 0.0
    gm_menu_up_edge = false
    gm_menu_down_edge = false
    gm_menu_start_edge = false
    menu_sel = 0
    vs_reset()
    th_init_models()
    theater_trace = false
    theater_pt = 0.0
    build_title_scan()
}

def gm_frame(dt : float; mx, my : float; clicked, pulse : bool) {
    time_now = time_now + dt
    frame = frame + 1
    mpos = float2(mx, my)
    vs_tick(dt)
    if (gs == GameState.title) {
        if (clicked) {
            sfx_play("click")
            // the original split: left half preselects CATCH, right
            // half SHOOTER; both lead to the menu first
            let sel = mpos.x < float(I3.scr_w()) * 0.5 ? 0 : 1
            gm_start_menu(sel)
        }
    } elif (gs == GameState.menu) {
        var acted = false
        if (gm_menu_up_edge) {
            menu_move(-1)
            gm_menu_up_edge = false
            acted = true
        }
        if (gm_menu_down_edge) {
            menu_move(1)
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
            if (menu_click(mpos.x, mpos.y) == 1) {
                gm_start_selected()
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
    if (gs == GameState.title) {
        if (scan_on) {
            trace_stamp()
        } else {
            gm_tri(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 40.0, time_now, float3(1.0, 1.0, 1.0))
        }
    } elif (gs == GameState.menu) {
        if (scan_on) {
            trace_stamp()
        } else {
            gm_tri(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 40.0, time_now, float3(1.0, 1.0, 1.0))
        }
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
