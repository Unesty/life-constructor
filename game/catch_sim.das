options gen2
// ------------------------------------------------------------------------
// OneTri catch mode - simulation. Ported from the verified 2022 build
// with unchanged formulas and constants (requirement R4):
// one triangle slides along a circle (center far outside the screen)
// from one corner to another; a click on it scores, an escape costs a
// life; win at 15 catches. 5 lives, colored by remaining lives.
// make_run is the deterministic core (exact corner pair + center
// distance in); start_run wraps it with PRNG choices.
// ------------------------------------------------------------------------
require math
require ../engine/api.das
require ../engine/pixfont.das
require ../engine/sound.das
require ../engine/sfx.das
require ../game/tts.das
require ../game/game_shared.das

var score = 0
var lives = 5
var combo = 0
var caught = 0
var target = 15
var catch_start = 0.0
var said_go = false
var last_miss_v = -100.0

// ring-run state
var run_on = false
var pause_t = 0.0
var run_from = -1
var run_to = 0
var run_cx = 0.0
var run_cy = 0.0
var run_r = 1000.0
var run_a0 = 0.0
var run_da = 1.0
var run_t = 0.0
var run_dur = 3.0
var tri_ang = 0.0
var tri_spin = 2.0
var tri_size = 54.0
var tri_cr = 1.0
var tri_cg = 0.36
var tri_cb = 0.36

def reset_catch {
    score = 0
    lives = 5
    combo = 0
    caught = 0
    run_on = false
    pause_t = 0.5
    run_from = -1
    catch_start = 0.0
    said_go = false
    last_miss_v = -100.0
}

// deterministic ring-run construction: exactly the 2022 formulas.
// adjacent runs bow into the screen (center opposite to the screen
// center); opposite-corner runs take a random side (here: explicit).
def make_run(from, to : int; dist : float; flip : bool) {
    let sc = corner_xy(from)
    let ec = corner_xy(to)
    let sx = sc.x
    let sy = sc.y
    let ex = ec.x
    let ey = ec.y
    // center on the chord's perpendicular bisector, far outside
    let dx = ex - sx
    let dy = ey - sy
    let len = sqrt(dx * dx + dy * dy) + 0.001
    var nx = -dy / len
    var ny = dx / len
    let mx = (sx + ex) * 0.5
    let my = (sy + ey) * 0.5
    var adjacent = false
    if (((from + 1) % 4 == to) || ((to + 1) % 4 == from)) {
        adjacent = true
    }
    if (adjacent) {
        // the arc must bow INTO the screen: center goes the other way
        let dot = nx * (float(I3.scr_w()) * 0.5 - mx) + ny * (float(I3.scr_h()) * 0.5 - my)
        if (dot > 0.0) {
            nx = -nx
            ny = -ny
        }
    } else {
        if (flip) {
            nx = -nx
            ny = -ny
        }
    }
    run_cx = mx + nx * dist
    run_cy = my + ny * dist
    let rx = sx - run_cx
    let ry = sy - run_cy
    run_r = sqrt(rx * rx + ry * ry)
    let a0 = atan2(sy - run_cy, sx - run_cx)
    let a1 = atan2(ey - run_cy, ex - run_cx)
    var d = a1 - a0
    if (d > 3.14159265) {
        d = d - 6.2831853
    }
    if (d < -3.14159265) {
        d = d + 6.2831853
    }
    // extend past both corners so it slides fully in and out
    let ext = 70.0 / run_r
    if (d > 0.0) {
        run_a0 = a0 - ext
        run_da = d + ext * 2.0
    } else {
        run_a0 = a0 + ext
        run_da = d - ext * 2.0
    }
    run_dur = 3.4 - float(caught) * 0.09
    if (run_dur < 1.7) {
        run_dur = 1.7
    }
    tri_size = 54.0 - float(caught) * 0.9
    if (tri_size < 34.0) {
        tri_size = 34.0
    }
    tri_spin = 1.2 + rndf() * 2.0
    if (rndf() < 0.5) {
        tri_spin = -tri_spin
    }
    tri_ang = 0.0
    // no HUD in catch mode: the triangle color IS the lives count
    if (lives >= 5) {
        tri_cr = 0.36; tri_cg = 1.0;  tri_cb = 0.56
    } elif (lives == 4) {
        tri_cr = 0.97; tri_cg = 1.0;  tri_cb = 0.3
    } elif (lives == 3) {
        tri_cr = 1.0;  tri_cg = 0.72; tri_cb = 0.3
    } elif (lives == 2) {
        tri_cr = 1.0;  tri_cg = 0.36; tri_cb = 0.36
    } else {
        tri_cr = 0.6;  tri_cg = 0.1;  tri_cb = 0.1
    }
    run_t = 0.0
    run_on = true
    run_from = from
    run_to = to
}

def start_run {
    var from = 0
    if (run_from < 0) {
        from = int(rndf() * 4.0)
        if (from > 3) { from = 3 }
        if (from < 0) { from = 0 }
    } else {
        from = run_to
    }
    let to = (from + 1 + int(rndf() * 3.0)) % 4
    let ms = float(I3.scr_w() > I3.scr_h() ? I3.scr_w() : I3.scr_h())
    make_run(from, to, (1.2 + rndf() * 1.2) * ms, rndf() < 0.5)
}

def ring_pos : float2 {
    let a = run_a0 + run_da * (run_t / run_dur)
    return float2(run_cx + cos(a) * run_r, run_cy + sin(a) * run_r)
}

def pause_after_scan(s : int) {
    // the MISS/gain scan must be visible: pause at least its trace time
    // (the per-letter tracing repeats every letter scan_pass_n times)
    let need = float(s * scan_pass_n) / 60.0 + 0.3
    if (need > pause_t) {
        pause_t = need
    }
}

def update_catch(dt : float) {
    if (run_on == false) {
        pause_t = pause_t - dt
        tri_ang = tri_ang + dt * 0.8
        if (pause_t <= 0.0) {
            scan_on = false
            start_run()
        }
        return
    }
    run_t = run_t + dt
    tri_ang = tri_ang + tri_spin * dt
    if (run_t >= run_dur) {
        // it reached the far corner: escaped
        run_on = false
        pause_t = 0.4
        lives = lives - 1
        combo = 0
        sfx_play("miss")
        build_scan("MISS", -1, -1, 6, false)
        scan_cycles = true   // sticky until the pause or the click ends it
        pause_after_scan(scan_n)
        if (time_now - last_miss_v > 6.0) {
            last_miss_v = time_now
            say("missed")
        }
        if (lives <= 0) {
            gs = GameState.gameover
            build_over_scan(score, 0, 0)
        }
    }
}

// mpos: current mouse position (module variable of main)
def try_catch_click(mpos : float2) {
    if (scan_on) {
        scan_on = false
        if (pause_t > 0.1) {
            pause_t = 0.1
        }
        return
    }
    if (run_on == false) {
        return
    }
    let p  = ring_pos()
    let v0 = tri_vert(p.x, p.y, tri_size, tri_ang, 0)
    let v1 = tri_vert(p.x, p.y, tri_size, tri_ang, 1)
    let v2 = tri_vert(p.x, p.y, tri_size, tri_ang, 2)
    if (tri_intersect(v0.x, v0.y, v1.x, v1.y, v2.x, v2.y, mpos)) {
        run_on = false
        pause_t = 0.4
        combo = combo + 1
        caught = caught + 1
        var gain = 100
        if (run_dur < 2.2) {
            gain = gain + 100
        } elif (run_dur < 2.8) {
            gain = gain + 50
        } else {
            gain = gain + 25
        }
        if (combo >= 2) {
            gain = gain + combo * 25
        }
        score = score + gain
        sfx_play("catch")
        if (combo >= 2) {
            build_scan("+{gain} X{combo}", -1, -1, 6, false)
        } else {
            build_scan("+{gain}", -1, -1, 6, false)
        }
        scan_cycles = true   // sticky until the pause or the click ends it
        pause_after_scan(scan_n)
        if (caught == 1) {
            say("praise1")
        } elif (caught == 8) {
            say("praise2")
        }
        if (caught >= target) {
            gs = GameState.win_cutscene
            sfx_play("winfx")
            build_win_scan(score)
            say("win")
        }
    } else {
        combo = 0
    }
}
