options gen2
// ------------------------------------------------------------------------
// OneTri shared game state and helpers:
//   - GameState machine (the 2022 states + menu/maze) + current state
//   - logical time (frozen in verification)
//   - deterministic PRNG (project-defined xorshift; the dasbox 2022
//     PRNG is not replicated - verification pins geometry, not PRNG
//     output)
//   - triangle geometry, screen corners (margin 30; 0 = top-left,
//     1 = top-right, 2 = bottom-right, 3 = bottom-left)
//   - the three full-screen scan builders (title / win / gameover)
// ------------------------------------------------------------------------
require math
require ../engine/api.das
require ../engine/pixfont.das

// ---- state machine
enum GameState {
    title
    catching
    win_cutscene
    theater
    gameover
    shmup
    menu
    maze
}

var gs : GameState = GameState.title
var time_now = 0.0

// ---- deterministic PRNG (seed is fixed at 7 - the 2022 pack value)
var g_seed : uint = 7u

def random_float(var seed : uint&) : float {
    var x = seed
    x ^= x << 13
    x ^= x >> 17
    x ^= x << 5
    seed = x
    return float(x & 0x00ffffffu) / 16777216.0
}

def rndf : float {
    return random_float(g_seed)
}

// ---- triangle geometry
def tri_area(x1, y1, x2, y2, x3, y3 : float) : float {
    return abs((x1 * (y2 - y3) + x2 * (y3 - y1) + x3 * (y1 - y2)) / 2.0)
}

// same area test as the 2022 build, with a 1 px tolerance so the fast
// triangle stays clickable (the original 1e-10 tolerance never passed
// on floats)
def tri_intersect(x1, y1, x2, y2, x3, y3 : float; pos : float2) : bool {
    let A  = tri_area(x1, y1, x2, y2, x3, y3)
    let A1 = tri_area(pos.x, pos.y, x2, y2, x3, y3)
    let A2 = tri_area(x1, y1, pos.x, pos.y, x3, y3)
    let A3 = tri_area(x1, y1, x2, y2, pos.x, pos.y)
    return abs(A - A1 - A2 - A3) < 1.0
}

def tri_vert(px, py, size, ang : float; k : int) : float2 {
    let a = ang + float(k) * 6.2831853 / 3.0 - 1.5707963
    return float2(px + cos(a) * size, py + sin(a) * size)
}

def corner_xy(c : int) : float2 {
    let SW = float(I3.scr_w())
    let SH = float(I3.scr_h())
    let m = 30.0
    if (c == 1) {
        return float2(SW - m, m)
    } elif (c == 2) {
        return float2(SW - m, SH - m)
    } elif (c == 3) {
        return float2(m, SH - m)
    }
    return float2(m, m)
}

// ---- full-screen scans (text and scales as the 2022 build)
def build_title_scan {
    build_scan("TRIANGLE", -1, 60, 10, false)
    build_scan("1 POLYGON ONLY", -1, 180, 5, true)
    build_scan("LEFT CATCH RIGHT SHOOT", -1, 260, 4, true)
    build_scan("CLICK TO START", -1, I3.scr_h() - 120, 5, true)
    scan_cycles = true   // sticky: loops the line until the click
}

def build_win_scan(final_score : int) {
    build_scan("YOU WIN", -1, 60, 10, false)
    build_scan("SCORE {final_score}", -1, 200, 5, true)
    build_scan("CLICK FOR THEATER", -1, I3.scr_h() - 120, 5, true)
    scan_cycles = true   // sticky: loops the line until the click
}

def build_over_scan(final_score : int; kills, wave : int) {
    build_scan("GAME OVER", -1, 60, 10, false)
    build_scan("SCORE {final_score}", -1, 200, 5, true)
    if (kills > 0) {
        build_scan("KILLS {kills} W{wave}", -1, 290, 5, true)
    }
    scan_cycles = true   // sticky: loops the line until the click
    build_scan("CLICK TO RETRY", -1, I3.scr_h() - 120, 5, true)
}
