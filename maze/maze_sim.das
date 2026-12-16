options gen2
// ------------------------------------------------------------------------
// Forest Maze - simulation. Deterministic procedural maze (iterative
// backtracker on a cell grid, project xorshift PRNG), free first-person
// movement with wall collision, timer, win detection, auto-solver for
// verification. Rendering: maze_render.das (dasOpenGL, CPU transform).
// Wall representation (world units = cell size, origin = maze corner):
//   mz_vw - vertical wall segments, (cw+1)*ch: seg (x,y) at world x = x,
//           spanning y..y+1
//   mz_hw - horizontal wall segments, cw*(ch+1): seg (x,y) at world
//           y = y, spanning x..x+1
// The exit is the farthest cell from the start (BFS diameter endpoint),
// marked by a glow pillar; win = reach it. Scans (start hint, win text)
// freeze the simulation while they trace (1 px per frame, then end).
// 2026-09-12 (ADDENDUM #10): the maze grew to 19x19 with OPEN AREAS -
// wall-free clearings, ponds (water cells: wading at 55% speed, no
// walls removed so connectivity never breaks) and scenery inside
// (a stone circle, bushes, boulders, birches, reeds - visual only, the
// walk-through kind, so the solver can never be blocked by them).
// ------------------------------------------------------------------------
require math
require ../engine/pixfont.das
require ../engine/sfx.das
require ../engine/space.das

// ---- maze grid
var mz_cw = 19
var mz_ch = 19
var mz_vw : array<int>
var mz_hw : array<int>
var mz_dex : array<int>          // BFS depth to the exit, per cell
var mz_seed : uint = 7u
var mz_cur_seed = 7
var mz_wet : array<int>          // 1 = water cell (slow wading)
var mz_rect : array<int>         // clearing rects: x0,y0,w,h per clearing

// ---- player
var fp_x = 0.5
var fp_y = 0.5
var fp_yaw = 0.0                 // CCW-positive, 0 = +x
var mz_time = 0.0
var mz_won = false

// ---- movement sound (ADDENDUM #29): only the real GL/audio shells
// enable this; headless selftests/goldens keep the simulation silent.
var mz_audio = false
var mz_step_acc = 0.0            // distance to the next footstep
var mz_scrape_acc = 0.0          // distance to the next wall scrape
var mz_impact_cd = 0.0           // body-check cooldown
var mz_contact_prev = false      // wall contact on the previous frame

def mz_audio_reset {
    mz_step_acc = 0.0
    mz_scrape_acc = 0.0
    mz_impact_cd = 0.0
    mz_contact_prev = false
}

// ---- force -> sound (user request: loudness follows the mechanical
// power that is actually converted into sound, not a fixed clip level).
// Constants are physical: body/foot mass, contact time, friction and
// the small radiation efficiencies of shoe/foliage/body contacts.
let MZ_BODY_MASS = 70.0          // kg
let MZ_STEP_EFF_MASS = 3.0       // kg, foot + lower-leg effective mass
let MZ_STEP_VERT_RATIO = 0.35    // foot-down speed / travel speed
let MZ_STEP_CONTACT_T = 0.030    // s
let MZ_STEP_RAD_EFF = 1.0e-5     // acoustic watts / mechanical watts
let MZ_WALL_TAU = 0.10           // s, compliant body/hedge contact
let MZ_FRICTION_MU = 0.60        // boot/cloth against foliage
let MZ_SCRAPE_RAD_EFF = 2.7e-6    // acoustic watts / friction watts
let MZ_THUD_RAD_EFF = 1.69e-4    // acoustic joules / kinetic joules
let MZ_THUD_PULSE_T = 0.20       // s, radiated impact pulse
let MZ_SPL_1M = 10.83            // Lw -> Lp at 1 m, full sphere

// acoustic power (W) -> source SPL at 1 m (the engine's source passport)
def public mz_acoustic_db(p_watt : float) : float {
    let p = p_watt > 1.0e-15 ? p_watt : 1.0e-15
    return 10.0 * log10(p / 1.0e-12) - MZ_SPL_1M
}

// shoe strike: peak normal force from the foot's downward impulse,
// then the mechanical power F*v during the contact.
def public mz_force_step_db(speed : float) : float {
    let vn = max(speed, 0.0) * MZ_STEP_VERT_RATIO
    let force = MZ_STEP_EFF_MASS * vn / MZ_STEP_CONTACT_T
    return mz_acoustic_db(MZ_STEP_RAD_EFF * force * vn)
}

// sliding friction: the normal force is the body impulse absorbed by
// the compliant hedge; only the tangential motion radiates as scrape.
def public mz_force_scrape_db(normal_speed, slide_speed : float) : float {
    let vn = max(normal_speed, 0.0)
    let vt = max(slide_speed, 0.0)
    let normal_force = MZ_BODY_MASS * vn / MZ_WALL_TAU
    let friction_force = MZ_FRICTION_MU * normal_force
    return mz_acoustic_db(MZ_SCRAPE_RAD_EFF * friction_force * vt)
}

// body-check: the lost normal kinetic energy is the impact energy;
// a fixed fraction is radiated over the short impact pulse.
def public mz_force_thud_db(impact_speed : float) : float {
    let v = max(impact_speed, 0.0)
    let energy = 0.5 * MZ_BODY_MASS * v * v
    return mz_acoustic_db(MZ_THUD_RAD_EFF * energy / MZ_THUD_PULSE_T)
}
var mz_win_wait = false          // win scan finished; click -> next maze
var mz_last_wet = 0              // 1 while wading (splash on the edge)

// ---- exit
var mz_ex_cx = 0
var mz_ex_cy = 0

// ---- forest OUTSIDE the maze clearing (visual only, like the 2022 pack)
// kind: 0-2 pines, 3 birch, 4 bush, 5 boulder, 6 reeds
var mz_tx : array<float>
var mz_ty : array<float>
var mz_th : array<float>
var mz_tc : array<int>

// ---- scenery INSIDE the maze (clearings + pond edges; visual only)
var mz_ix : array<float>
var mz_iy : array<float>
var mz_ih : array<float>
var mz_ik : array<int>

// ---- deterministic PRNG (project xorshift; NOT the 2022 PRNG)
def mz_rand : float {
    var x = mz_seed
    x ^= x << 13
    x ^= x >> 17
    x ^= x << 5
    mz_seed = x
    return float(x & 0x00ffffffu) / 16777216.0
}

def mz_vi(x, y : int) : int { return x + y * (mz_cw + 1) }
def mz_hi(x, y : int) : int { return x + y * mz_cw }

// ---- BFS depth to the exit over open segments
def mz_bfs_to_exit {
    resize(mz_dex, mz_cw * mz_ch)
    for (i in range(length(mz_dex))) { mz_dex[i] = -1 }
    var q : array<int>
    let e = mz_ex_cx + mz_ex_cy * mz_cw
    mz_dex[e] = 0
    push(q, e)
    var qi = 0
    while (qi < length(q)) {
        let c = q[qi]
        qi = qi + 1
        let cx = c % mz_cw
        let cy = c / mz_cw
        let nd = mz_dex[c] + 1
        if (cx > 0 && mz_vw[mz_vi(cx, cy)] == 0 && mz_dex[c - 1] == -1) {
            mz_dex[c - 1] = nd; push(q, c - 1)
        }
        if (cx < mz_cw - 1 && mz_vw[mz_vi(cx + 1, cy)] == 0 && mz_dex[c + 1] == -1) {
            mz_dex[c + 1] = nd; push(q, c + 1)
        }
        if (cy > 0 && mz_hw[mz_hi(cx, cy)] == 0 && mz_dex[c - mz_cw] == -1) {
            mz_dex[c - mz_cw] = nd; push(q, c - mz_cw)
        }
        if (cy < mz_ch - 1 && mz_hw[mz_hi(cx, cy + 1)] == 0 && mz_dex[c + mz_cw] == -1) {
            mz_dex[c + mz_cw] = nd; push(q, c + mz_cw)
        }
    }
}

// ---- generate the maze + the forest
def mz_generate {
    resize(mz_vw, (mz_cw + 1) * mz_ch)
    resize(mz_hw, mz_cw * (mz_ch + 1))
    for (i in range(length(mz_vw))) { mz_vw[i] = 1 }
    for (i in range(length(mz_hw))) { mz_hw[i] = 1 }
    // iterative backtracker from cell (0,0)
    var visited : array<int>
    resize(visited, mz_cw * mz_ch)
    for (i in range(length(visited))) { visited[i] = 0 }
    var stack : array<int>
    var cur = 0
    visited[0] = 1
    var total = mz_cw * mz_ch - 1
    while (total > 0) {
        let cx = cur % mz_cw
        let cy = cur / mz_cw
        var cands : array<int>
        if (cx > 0 && visited[cur - 1] == 0) { push(cands, 0) }
        if (cx < mz_cw - 1 && visited[cur + 1] == 0) { push(cands, 1) }
        if (cy > 0 && visited[cur - mz_cw] == 0) { push(cands, 2) }
        if (cy < mz_ch - 1 && visited[cur + mz_cw] == 0) { push(cands, 3) }
        if (length(cands) == 0) {
            cur = stack[length(stack) - 1]
            resize(stack, length(stack) - 1)
            continue
        }
        var ki = int(mz_rand() * float(length(cands)))
        if (ki >= length(cands)) { ki = length(cands) - 1 }
        let k = cands[ki]
        var nxt = cur
        if (k == 0) { mz_vw[mz_vi(cx, cy)] = 0; nxt = cur - 1 }
        elif (k == 1) { mz_vw[mz_vi(cx + 1, cy)] = 0; nxt = cur + 1 }
        elif (k == 2) { mz_hw[mz_hi(cx, cy)] = 0; nxt = cur - mz_cw }
        else { mz_hw[mz_hi(cx, cy + 1)] = 0; nxt = cur + mz_cw }
        visited[nxt] = 1
        push(stack, cur)
        cur = nxt
        total = total - 1
    }
    // ---- open areas: clearings (wall-free rects, interior only so the
    // border stays sealed; removing walls never disconnects). Carved
    // BEFORE the exit pick, so the exit stays the farthest cell of the
    // FINAL graph (the start/exit diameter invariant the tests hold).
    resize(mz_rect, 0)
    var cl = 0
    while (cl < 3) {
        let w = 2 + int(mz_rand() * 2.0)
        let h = 2 + int(mz_rand() * 2.0)
        let x0 = 2 + int(mz_rand() * float(mz_cw - 4 - w))
        let y0 = 2 + int(mz_rand() * float(mz_ch - 4 - h))
        push(mz_rect, x0)
        push(mz_rect, y0)
        push(mz_rect, w)
        push(mz_rect, h)
        for (dy in range(h)) {
            for (dx in range(w)) {
                if (dx < w - 1) { mz_vw[mz_vi(x0 + dx + 1, y0 + dy)] = 0 }
                if (dy < h - 1) { mz_hw[mz_hi(x0 + dx, y0 + dy + 1)] = 0 }
            }
        }
        cl = cl + 1
    }
    // exit = the farthest cell from the start over the final walls
    mz_ex_cx = 0
    mz_ex_cy = 0
    mz_bfs_from_start()
    var best = -1
    for (i in range(length(mz_bfs_tmp))) {
        if (mz_bfs_tmp[i] > best) {
            best = mz_bfs_tmp[i]
            mz_ex_cx = i % mz_cw
            mz_ex_cy = i / mz_cw
        }
    }
    // ---- ponds: 2x2 water cells (wading, no walls involved). Away from
    // the start (the first steps must stay dry for the movement tests)
    // and off the exit cell.
    resize(mz_wet, mz_cw * mz_ch)
    for (i in range(length(mz_wet))) { mz_wet[i] = 0 }
    var pn = 0
    var tries = 0
    while (pn < 3 && tries < 800) {
        tries = tries + 1
        let x0 = 1 + int(mz_rand() * float(mz_cw - 3))
        let y0 = 1 + int(mz_rand() * float(mz_ch - 3))
        var ok = true
        for (dy in range(2)) {
            for (dx in range(2)) {
                let cx = x0 + dx
                let cy = y0 + dy
                if (cx + cy < 4) { ok = false }
                if (cx == mz_ex_cx && cy == mz_ex_cy) { ok = false }
                if (mz_wet[cx + cy * mz_cw] == 1) { ok = false }
            }
        }
        if (ok == false) { continue }
        for (dy in range(2)) {
            for (dx in range(2)) {
                mz_wet[(x0 + dx) + (y0 + dy) * mz_cw] = 1
            }
        }
        pn = pn + 1
    }
    mz_bfs_to_exit()
    // ---- the forest around the maze: pines, birches, bushes, boulders
    resize(mz_tx, 0)
    resize(mz_ty, 0)
    resize(mz_th, 0)
    resize(mz_tc, 0)
    var placed = 0
    tries = 0
    while (placed < 120 && tries < 2000) {
        tries = tries + 1
        let x = -9.0 + mz_rand() * (float(mz_cw) + 18.0)
        let y = -9.0 + mz_rand() * (float(mz_ch) + 18.0)
        if (x > -1.4 && x < float(mz_cw) + 1.4 && y > -1.4 && y < float(mz_ch) + 1.4) {
            continue
        }
        push(mz_tx, x)
        push(mz_ty, y)
        push(mz_th, 2.0 + mz_rand() * 1.5)
        push(mz_tc, int(mz_rand() * 6.0))
        placed = placed + 1
    }
    // ---- scenery inside: a stone circle in the first clearing, bushes /
    // boulders / birches in the others, reeds at the pond edges. All
    // visual only - nothing inside the maze may block the solver.
    resize(mz_ix, 0)
    resize(mz_iy, 0)
    resize(mz_ih, 0)
    resize(mz_ik, 0)
    // stone circle: six boulders around the first clearing's center
    let rx = float(mz_rect[0]) + float(mz_rect[2]) * 0.5
    let ry = float(mz_rect[1]) + float(mz_rect[3]) * 0.5
    var k = 0
    while (k < 6) {
        let a = float(k) * 1.0471976
        push(mz_ix, rx + cos(a) * 0.7)
        push(mz_iy, ry + sin(a) * 0.7)
        push(mz_ih, 0.45 + mz_rand() * 0.15)
        push(mz_ik, 5)
        k = k + 1
    }
    // the other clearings: sparse scenery, kept near cell edges
    var ci = 1
    while (ci < 3) {
        let x0 = mz_rect[ci * 4]
        let y0 = mz_rect[ci * 4 + 1]
        let w = mz_rect[ci * 4 + 2]
        let h = mz_rect[ci * 4 + 3]
        for (dy in range(h)) {
            for (dx in range(w)) {
                if (mz_rand() < 0.5) { continue }
                push(mz_ix, float(x0 + dx) + 0.2 + mz_rand() * 0.6)
                push(mz_iy, float(y0 + dy) + 0.2 + mz_rand() * 0.6)
                push(mz_ih, 0.6 + mz_rand() * 0.9)
                // bush / boulder / birch mix
                let r2 = mz_rand()
                push(mz_ik, r2 < 0.45 ? 4 : (r2 < 0.8 ? 5 : 3))
            }
        }
        ci = ci + 1
    }
    // reeds in the ponds
    for (c in range(length(mz_wet))) {
        if (mz_wet[c] == 0 || mz_rand() < 0.45) { continue }
        let cx = c % mz_cw
        let cy = c / mz_cw
        push(mz_ix, float(cx) + 0.15 + mz_rand() * 0.7)
        push(mz_iy, float(cy) + 0.15 + mz_rand() * 0.7)
        push(mz_ih, 0.6 + mz_rand() * 0.35)
        push(mz_ik, 6)
    }
}

var mz_bfs_tmp : array<int>

def mz_bfs_from_start {
    resize(mz_bfs_tmp, mz_cw * mz_ch)
    for (i in range(length(mz_bfs_tmp))) { mz_bfs_tmp[i] = -1 }
    var q : array<int>
    mz_bfs_tmp[0] = 0
    push(q, 0)
    var qi = 0
    while (qi < length(q)) {
        let c = q[qi]
        qi = qi + 1
        let cx = c % mz_cw
        let cy = c / mz_cw
        let nd = mz_bfs_tmp[c] + 1
        if (cx > 0 && mz_vw[mz_vi(cx, cy)] == 0 && mz_bfs_tmp[c - 1] == -1) {
            mz_bfs_tmp[c - 1] = nd; push(q, c - 1)
        }
        if (cx < mz_cw - 1 && mz_vw[mz_vi(cx + 1, cy)] == 0 && mz_bfs_tmp[c + 1] == -1) {
            mz_bfs_tmp[c + 1] = nd; push(q, c + 1)
        }
        if (cy > 0 && mz_hw[mz_hi(cx, cy)] == 0 && mz_bfs_tmp[c - mz_cw] == -1) {
            mz_bfs_tmp[c - mz_cw] = nd; push(q, c - mz_cw)
        }
        if (cy < mz_ch - 1 && mz_hw[mz_hi(cx, cy + 1)] == 0 && mz_bfs_tmp[c + mz_cw] == -1) {
            mz_bfs_tmp[c + mz_cw] = nd; push(q, c + mz_cw)
        }
    }
}

// ---- reset (new maze, deterministic seed)
def mz_reset(seed : int) {
    mz_cur_seed = seed
    mz_seed = uint(seed)
    mz_time = 0.0
    mz_won = false
    mz_win_wait = false
    mz_last_wet = 0
    mz_audio_reset()
    mz_generate()
    // fresh walls and a fresh echo schedule for every maze (ADDENDUM #13)
    sp_reset()
    sp_set_world(mz_cw, mz_ch, mz_vw, mz_hw)
    fp_x = 0.5
    fp_y = 0.5
    // face the first open step (the BFS-to-exit neighbor of the start)
    var fyaw = 0.0
    if (mz_dex[1] == 1) { fyaw = 0.0 }
    elif (mz_dex[mz_cw] == 1) { fyaw = 1.5707963 }
    else {
        // fallback: face the maze center
        fyaw = atan2(float(mz_ch) * 0.5 - fp_y, float(mz_cw) * 0.5 - fp_x)
    }
    fp_yaw = fyaw
    build_scan("FIND THE GLOW", -1, 360, 6, false)
    scan_on = scan_n > 0
    scan_i = 0
}

def mz_time_str : string {
    let t = int(mz_time * 10.0)
    return "{t / 10}.{t % 10}"
}

// ---- mouse look (user request): horizontal mouse motion turns the
// camera; LMB/RMB are handled by the shell as fwd +1/-1. The yaw is
// wrapped so long sessions do not lose precision in cos/sin.
let MZ_MOUSE_SENS = 0.0022

def mz_look(dx : float) {
    fp_yaw = fp_yaw - dx * MZ_MOUSE_SENS
    while (fp_yaw > 3.14159265) { fp_yaw = fp_yaw - 6.2831853 }
    while (fp_yaw < -3.14159265) { fp_yaw = fp_yaw + 6.2831853 }
}

// ---- movement update: fwd/side in [-1,1] (forward, strafe right),
// turn in [-1,1] (positive = turn right = clockwise). Frozen during
// scans and after the win.
// spatial sfx (ADDENDUM #13): the trigger goes to the mixer (3D voice),
// the same event goes to the acoustics planner (echo schedule + the
// direct-sound plan) - both are side-effect-free for the simulation
def mz_sfx_at(name : string; pos : float3) {
    // the planner FIRST: it fills the direct-sound plan for this event;
    // the dispatch triggered by sfx_play_at consumes it (same frame)
    sp_event(name, pos)
    sfx_play_at(name, pos)
}

// force-driven spatial sfx: the planner receives the level computed
// from the mechanical power; its scale carries that level to the voice.
def mz_sfx_force_at(name : string; pos : float3; source_db : float) {
    sp_event_level(name, pos, source_db)
    sfx_play_at(name, pos)
}

// one frame of movement voices. Kept separate from the collision code
// so the deterministic selftest can drive it with synthetic contacts.
// impact_speed is the blocked NORMAL speed; slide_speed is the actual
// tangential speed (they differ when scraping along a hedge).
def mz_audio_frame(dt, moved, contact, impact_speed, slide_speed, px, py : float) {
    if (mz_audio == false) { return }
    if (moved > 0.0001) {
        mz_step_acc = mz_step_acc + moved
        if (mz_step_acc >= 0.70) {
            mz_step_acc = 0.0
            mz_sfx_force_at("step", float3(px, py, 0.25), mz_force_step_db(slide_speed))
        }
    }
    let touching = contact > 0.5
    if (touching && mz_contact_prev == false && impact_speed > 0.35 && mz_impact_cd <= 0.0) {
        mz_sfx_force_at("thud", float3(px, py, 0.5), mz_force_thud_db(impact_speed))
        mz_impact_cd = 0.45
    }
    if (touching && moved > 0.0005) {
        mz_scrape_acc = mz_scrape_acc + moved
        if (mz_scrape_acc >= 0.30) {
            mz_scrape_acc = 0.0
            mz_sfx_force_at("scrape", float3(px, py, 0.45), mz_force_scrape_db(impact_speed, slide_speed))
        }
    } elif (touching == false) {
        mz_scrape_acc = 0.0
    }
    mz_contact_prev = touching
    if (mz_impact_cd > 0.0) { mz_impact_cd = mz_impact_cd - dt }
}

def mz_update(dt : float; fwd, side, turn : float) {
    // the player IS the listener (ADDENDUM #13): feed the acoustics
    // planner every frame, even while frozen (won/scan)
    sp_set_listener(fp_x, fp_y, 0.55, fp_yaw, dt)
    if (mz_won || scan_on) { return }
    mz_time = mz_time + dt
    fp_yaw = fp_yaw - turn * 2.4 * dt
    let fx = cos(fp_yaw)
    let fy = sin(fp_yaw)
    // right = (sin yaw, -cos yaw): facing +x, right is -y (compass)
    let rx = fy
    let ry = -fx
    var mx = fx * fwd + rx * side
    var my = fy * fwd + ry * side
    let ml = sqrt(mx * mx + my * my)
    if (ml > 1.0) {
        mx = mx / ml
        my = my / ml
    }
    let MR = 0.28
    // wading through a pond is slow (the pond cells never have walls, so
    // the solver path stays valid - it just takes longer there)
    let ccx0 = int(fp_x)
    let ccy0 = int(fp_y)
    let MSPD = mz_wet[ccx0 + ccy0 * mz_cw] == 1 ? 1.45 : 2.6
    // axis-separated move + circle-vs-segment clamp. Keep the requested
    // and clamped positions: the difference is the wall contact that
    // drives the friction/impact sounds.
    let old_x = fp_x
    let old_y = fp_y
    var contact = false
    var contact_x = false
    var contact_y = false
    let req_vx = mx * MSPD
    let req_vy = my * MSPD
    var nx = fp_x + req_vx * dt
    let req_nx = nx
    for (xi in range(mz_cw + 1)) {
        for (yi in range(mz_ch)) {
            if (mz_vw[mz_vi(xi, yi)] == 0) { continue }
            if (fp_y > float(yi) - MR && fp_y < float(yi) + 1.0 + MR) {
                let xw = float(xi)
                if (nx > xw - MR && nx < xw + MR) {
                    if (nx > xw) { nx = xw + MR } else { nx = xw - MR }
                    contact = true
                    contact_x = true
                }
            }
        }
    }
    fp_x = nx
    // splash on the dry->water edge (the cell center is close enough)
    let cnow = int(fp_x) + int(fp_y) * mz_cw
    let wnow = mz_wet[cnow]
    if (wnow == 1 && mz_last_wet == 0) {
        mz_sfx_at("splash", float3(fp_x, fp_y, 0.4))
    }
    mz_last_wet = wnow
    var ny = fp_y + my * MSPD * dt
    let req_ny = ny
    for (yi in range(mz_ch + 1)) {
        for (xi in range(mz_cw)) {
            if (mz_hw[mz_hi(xi, yi)] == 0) { continue }
            if (fp_x > float(xi) - MR && fp_x < float(xi) + 1.0 + MR) {
                let yw = float(yi)
                if (ny > yw - MR && ny < yw + MR) {
                    if (ny > yw) { ny = yw + MR } else { ny = yw - MR }
                    contact = true
                    contact_y = true
                }
            }
        }
    }
    fp_y = ny
    // movement voices (GL/audio shells only): footsteps, friction while
    // sliding along a hedge, and a thump on the frame contact begins.
    let adx = fp_x - old_x
    let ady = fp_y - old_y
    let moved = sqrt(adx * adx + ady * ady)
    let blocked_x = req_nx - nx
    let blocked_y = req_ny - ny
    // Inelastic wall collision: the wall removes the REQUESTED velocity
    // component(s) pointing into it. Using penetration depth / dt would
    // underestimate the first impact and depend on the frame rate.
    var normal_v2 = 0.0
    if (contact_x && blocked_x * req_vx > 0.0) { normal_v2 = normal_v2 + req_vx * req_vx }
    if (contact_y && blocked_y * req_vy > 0.0) { normal_v2 = normal_v2 + req_vy * req_vy }
    let normal_speed = sqrt(normal_v2)
    let slide_speed = moved / (dt > 0.0001 ? dt : 0.0001)
    mz_audio_frame(dt, moved, contact ? 1.0 : 0.0, normal_speed, slide_speed, fp_x, fp_y)
    // win: reached the exit cell center
    let dx = fp_x - (float(mz_ex_cx) + 0.5)
    let dy = fp_y - (float(mz_ex_cy) + 0.5)
    if (dx * dx + dy * dy < 0.2025) {
        mz_won = true
        mz_sfx_at("chime", float3(float(mz_ex_cx) + 0.5, float(mz_ex_cy) + 0.5, 1.0))
        build_scan("MAZE SOLVED", -1, 300, 8, false)
        build_scan("TIME {mz_time_str()}", -1, 470, 5, true)
        build_scan("CLICK FOR NEXT MAZE", -1, 700, 4, true)
        scan_on = scan_n > 0
        scan_i = 0
    }
}

// ---- scans end by themselves in the maze (the title-scan cycles-forever
// rule belongs to OneTri; here the trace finishes and play resumes)
def mz_scan_step {
    if (scan_on == false) { return }
    trace_tick()   // per-letter tracing (ADDENDUM #9), ends via scan_over
    if (scan_over) {
        scan_on = false
        scan_i = 0
        if (mz_won) { mz_win_wait = true }
    }
}

// ---- auto-solver (verification + the null-backend golden run): steer to
// the BFS-to-exit neighbor, walk when aligned. Fully deterministic.
def mz_ap_frame(dt : float) {
    if (mz_won || scan_on) {
        mz_update(dt, 0.0, 0.0, 0.0)
        return
    }
    var cx = int(fp_x)
    var cy = int(fp_y)
    if (cx < 0) { cx = 0 }
    if (cx > mz_cw - 1) { cx = mz_cw - 1 }
    if (cy < 0) { cy = 0 }
    if (cy > mz_ch - 1) { cy = mz_ch - 1 }
    let cur = cx + cy * mz_cw
    // target: the neighbor one step closer to the exit; in the exit cell
    // itself - the pillar at its center (the win radius is 0.45)
    var bx = cx
    var by = cy
    if (mz_dex[cur] <= 0) {
        bx = mz_ex_cx
        by = mz_ex_cy
    } elif (cx > 0 && mz_vw[mz_vi(cx, cy)] == 0 && mz_dex[cur - 1] == mz_dex[cur] - 1) {
        bx = cx - 1
    } elif (cx < mz_cw - 1 && mz_vw[mz_vi(cx + 1, cy)] == 0 && mz_dex[cur + 1] == mz_dex[cur] - 1) {
        bx = cx + 1
    } elif (cy > 0 && mz_hw[mz_hi(cx, cy)] == 0 && mz_dex[cur - mz_cw] == mz_dex[cur] - 1) {
        by = cy - 1
    } elif (cy < mz_ch - 1 && mz_hw[mz_hi(cx, cy + 1)] == 0 && mz_dex[cur + mz_cw] == mz_dex[cur] - 1) {
        by = cy + 1
    }
    let tx = float(bx) + 0.5
    let ty = float(by) + 0.5
    var da = atan2(ty - fp_y, tx - fp_x) - fp_yaw
    while (da > 3.14159265) { da = da - 6.2831853 }
    while (da < -3.14159265) { da = da + 6.2831853 }
    var turn = -da * 5.0
    if (turn > 1.0) { turn = 1.0 }
    if (turn < -1.0) { turn = -1.0 }
    var fwd = 0.0
    if (da > -0.15 && da < 0.15) { fwd = 1.0 }
    mz_update(dt, fwd, 0.0, turn)
}
