options gen2
// ------------------------------------------------------------------------
// OneTri pixel font. A 3x5 glyph font packed 5 rows per glyph
// as decimal digits (each digit 0-7 = 3 bits, bottom row is the LAST
// decimal digit - ported 1:1 from the verified dasbox build so every
// glyph renders identically). build_scan turns a string into pixel-quad
// points; exactly ONE triangle of ONE pixel is stamped per frame
// (trace_tick + trace_stamp) - rule R1: text IS the moving triangle.
// ------------------------------------------------------------------------
require ../engine/api.das

var scan_x : array<int>
var scan_y : array<int>
var scan_s : array<int>
var scan_n = 0
var scan_i = 0
var scan_on = false
// ---- per-letter tracing (PLAN ADDENDUM #9: the text must read clearly).
// The dot traces ONE letter cell by cell; at the pass end it RETURNS IN
// THE REVERSE DIRECTION - walks back through the cells it just stamped
// (one hold frame at the bounce edge) - so the passes alternate
// direction: forward, back, forward, back. SCAN_PASS_N passes per
// letter, then the dot moves to the next letter; the count is even, so
// every letter ends traced at its FIRST cell. Every pass stamps exactly
// the letter's cells, hence scan_total = scan_n * scan_pass_n.
// scan_g0[g]/scan_gn[g] bound letter g's cells inside the scan arrays.
// One-shot scans (waves, boss, theater label, maze) end through
// scan_over after the last letter's last pass; sticky scans (title,
// gameover, win, catch notes) set scan_cycles and loop the whole line
// until a click or the pause ends them.
var scan_pass_n = 6
var scan_pass = 0
var scan_dir = 1
var scan_gi = 0
var scan_gl = 0
var scan_g0 : array<int>
var scan_gn : array<int>
var scan_cycles = false
var scan_over = false
var scan_total = 0

// one 3x5 glyph; g packs 5 rows as decimal digits (each 0-7)
def pf_glyph(ch : int) : int {
    var g = 0
    if (ch == 32) {        // space
        g = 0
    } elif (ch == 33) {    // !
        g = 20222
    } elif (ch == 43) {    // +
        g = 2720
    } elif (ch == 45) {    // -
        g = 700
    } elif (ch == 46) {    // .
        g = 20000
    } elif (ch == 47) {    // /
        g = 44211
    } elif (ch == 48) {    // 0
        g = 25552
    } elif (ch == 49) {    // 1
        g = 72262
    } elif (ch == 50) {    // 2
        g = 74216
    } elif (ch == 51) {    // 3
        g = 61216
    } elif (ch == 52) {    // 4
        g = 11755
    } elif (ch == 53) {    // 5
        g = 61647
    } elif (ch == 54) {    // 6
        g = 25643
    } elif (ch == 55) {    // 7
        g = 22217
    } elif (ch == 56) {    // 8
        g = 25252
    } elif (ch == 57) {    // 9
        g = 61352
    } elif (ch == 58) {    // :
        g = 2020
    } elif (ch == 62) {    // >
        g = 42124
    } elif (ch == 65) {    // A
        g = 55752
    } elif (ch == 66) {    // B
        g = 65656
    } elif (ch == 67) {    // C
        g = 34443
    } elif (ch == 68) {    // D
        g = 65556
    } elif (ch == 69) {    // E
        g = 74647
    } elif (ch == 70) {    // F
        g = 44647
    } elif (ch == 71) {    // G
        g = 35543
    } elif (ch == 72) {    // H
        g = 55755
    } elif (ch == 73) {    // I
        g = 72227
    } elif (ch == 74) {    // J
        g = 25111
    } elif (ch == 75) {    // K
        g = 55655
    } elif (ch == 76) {    // L
        g = 74444
    } elif (ch == 77) {    // M
        g = 55575
    } elif (ch == 78) {    // N
        g = 55556
    } elif (ch == 79) {    // O
        g = 75557
    } elif (ch == 80) {    // P
        g = 44656
    } elif (ch == 81) {    // Q
        g = 35552
    } elif (ch == 82) {    // R
        g = 55656
    } elif (ch == 83) {    // S
        g = 61243
    } elif (ch == 84) {    // T
        g = 22227
    } elif (ch == 85) {    // U
        g = 75555
    } elif (ch == 86) {    // V
        g = 25555
    } elif (ch == 87) {    // W
        g = 57555
    } elif (ch == 88) {    // X
        g = 55255
    } elif (ch == 89) {    // Y
        g = 22255
    } elif (ch == 90) {    // Z
        g = 74217
    }
    return g
}

def build_scan(s : string; x0, y0, sc : int; append : bool) {
    if (append == false) {
        resize(scan_x, 0)
        resize(scan_y, 0)
        resize(scan_s, 0)
        resize(scan_g0, 0)
        resize(scan_gn, 0)
        scan_gl = 0
        scan_dir = 1
        scan_cycles = false
        scan_over = false
    }
    var w = length(s) * 4 * sc
    var ox = x0
    if (ox < 0) {
        ox = (I3.scr_w() - w) / 2
    }
    var oy = y0
    if (oy < 0) {
        oy = (I3.scr_h() - 5 * sc) / 2
    }
    var cx = 0
    for (ch in s) {
        let g = pf_glyph(ch)
        if (g != 0) {
            let gstart = length(scan_x)   // this letter's first cell
            var p10 = 1
            var r = 0
            while (r < 5) {
                let dig = (g / p10) % 10
                var cc = 0
                while (cc < 3) {
                    var need = 0
                    if (cc == 0) {
                        need = (dig / 4) % 2
                    } elif (cc == 1) {
                        need = (dig / 2) % 2
                    } else {
                        need = dig % 2
                    }
                    if (need == 1) {
                        push(scan_x, ox + (cx * 4 + cc) * sc)
                        push(scan_y, oy + r * sc)
                        push(scan_s, sc)
                    }
                    cc = cc + 1
                }
                p10 = p10 * 10
                r = r + 1
            }
            if (length(scan_x) > gstart) {    // a letter with pixels
                push(scan_g0, gstart)
                push(scan_gn, length(scan_x) - gstart)
                scan_gl = scan_gl + 1
            }
        }
        cx = cx + 1
    }
    scan_n = length(scan_x)
    scan_i = 0
    scan_gi = 0
    scan_pass = 0
    scan_total = scan_n * scan_pass_n
    scan_on = scan_n > 0
}

def trace_tick {
    if (scan_on == false || scan_gl == 0 || scan_over) {
        return
    }
    if (scan_gi >= scan_gl) {      // paranoia clamp
        scan_gi = 0
        scan_pass = 0
        scan_dir = 1
    }
    let g0   = scan_g0[scan_gi]
    let gend = g0 + scan_gn[scan_gi]
    let ni   = scan_i + scan_dir
    if (ni >= g0 && ni < gend) {
        scan_i = ni                // next cell along the current direction
        return
    }
    // the traversal reached the letter's edge: the pass is over. The
    // dot RETURNS IN THE REVERSE DIRECTION - it walks back through the
    // cells it just stamped; the bounce holds the edge cell for one
    // frame so every pass stamps exactly the letter's cells. Passes
    // alternate until SCAN_PASS_N of them; the count is even, so the
    // letter ends traced at its FIRST cell.
    scan_pass = scan_pass + 1
    if (scan_pass < scan_pass_n) {
        scan_dir = -scan_dir       // turn around, walk back
        return
    }
    scan_pass = 0
    scan_dir = 1
    scan_gi = scan_gi + 1
    if (scan_gi < scan_gl) {
        scan_i = scan_g0[scan_gi]  // next letter, from its first cell
        return
    }
    if (scan_cycles) {
        scan_gi = 0                // the whole line loops (sticky scans)
        scan_i = scan_g0[0]
        return
    }
    scan_gi = scan_gl - 1          // one-shot: hold on the last letter,
    scan_i = scan_g0[scan_gi]      // the consumer ends the scan
    scan_over = true
}

// The single triangle of the frame while text is on screen: one
// of one pixel-quad of the pixel font, exactly like the old build.
def trace_stamp {
    if (scan_on == false) {
        return
    }
    let ex = float(scan_x[scan_i])
    let ey = float(scan_y[scan_i])
    let s  = float(scan_s[scan_i])
    I3.tri(ex, ey, ex + s, ey, ex, ey + s, float3(1.0, 1.0, 1.0))
}

// helper for tests: how many pixel-tris a string expands to
def trace_count(s : string) : int {
    build_scan(s, -1, -1, 4, false)
    return scan_n
}
