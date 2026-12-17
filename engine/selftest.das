options gen2
// ------------------------------------------------------------------------
// OneTri selftest - deterministic logic asserts, no window, no device.
// Run:  daslang engine/app.das -- -selftest
// Protocol mirrors the verified dasbox build: "SELFTEST <case> <got>
// (want <want>)" lines + final "SELFTEST done". Exit code 0 iff all pass.
// ------------------------------------------------------------------------
require ../engine/sound.das
require ../engine/sfx.das
require ../engine/space.das
require ../engine/space3d.das
require ../engine/tts_runtime.das
require ../engine/pixfont.das
require ../engine/api.das
require ../engine/input.das
require math
require strings
require ../game/game_shared.das
require ../game/menu.das
require ../game/tts.das
require ../game/catch_sim.das
require ../game/theater.das
require ../game/shmup_sim.das
require ../game/main.das
require ../maze/maze_sim.das
require daslib/fio

var st_fails = 0
// bossbot model: exact piecewise min clearance of the ship PATH from
// (bx0,by0) to (cx,cy) (speed 560 px/s) against every bullet and enemy
// over a 4 s horizon; the ship path is piece-linear (per-axis arrival
// times tm/tM), bullets fly straight, so each of the 3 pieces is a
// closed-form min of a squared distance
def p_traj2(cx, cy : float; bx0, by0 : float) : float {
    let H = 4.0
    var m2 = 1000000.0 * 1000000.0
    let txr = abs(cx - bx0) / 558.0
    let tyr = abs(cy - by0) / 558.0
    let tm = txr < tyr ? txr : tyr
    let tM = txr > tyr ? txr : tyr
    var vsx = 0.0
    var vsy = 0.0
    if (cx > bx0) { vsx = 558.0 } elif (cx < bx0) { vsx = -558.0 }
    if (cy > by0) { vsy = 558.0 } elif (cy < by0) { vsy = -558.0 }
    // piece velocities: [0,tm] both move, [tm,tM] the slower one, [tM,..] none
    var bi = 0
    while (bi < length(sh_ebx)) {
        var pvx = vsx
        var pvy = vsy
        var ta = 0.0
        var pi = 0
        while (pi < 3) {
            var tb = H
            if (pi == 0) { tb = tm < H ? tm : H } elif (pi == 1) { tb = tM < H ? tM : H }
            if (pi == 1) {
                if (txr < tyr) { pvx = 0.0 } else { pvy = 0.0 }
            } elif (pi == 2) {
                pvx = 0.0
                pvy = 0.0
            }
            if (tb > ta) {
                // ship position AT THE PIECE START (pieces 1/2 start with
                // an axis already parked at the candidate)
                var sx0 = bx0
                if (txr <= ta) { sx0 = cx } elif (vsx != 0.0) { sx0 = bx0 + vsx * ta }
                var sy0 = by0
                if (tyr <= ta) { sy0 = cy } elif (vsy != 0.0) { sy0 = by0 + vsy * ta }
                let A_x = sx0 - sh_ebx[bi]
                let A_y = sy0 - sh_eby[bi]
                let B_x = pvx - sh_ebvx[bi]
                let B_y = pvy - sh_ebvy[bi]
                let q = A_x * B_x + A_y * B_y
                let r = B_x * B_x + B_y * B_y
                var ts = 0.0
                if (r > 0.000001) {
                    ts = -q / r
                    if (ts < 0.0) { ts = 0.0 }
                    if (ts > tb - ta) { ts = tb - ta }
                }
                let dx = A_x + B_x * ts
                let dy = A_y + B_y * ts
                let f = dx * dx + dy * dy
                if (f < m2) { m2 = f }
            }
            ta = tb
            pi = pi + 1
        }
        bi = bi + 1
    }
    var ei = 0
    while (ei < length(sh_ex)) {
        var pvx = vsx
        var pvy = vsy
        var ta = 0.0
        var pi = 0
        while (pi < 3) {
            var tb = H
            if (pi == 0) { tb = tm < H ? tm : H } elif (pi == 1) { tb = tM < H ? tM : H }
            if (pi == 1) {
                if (txr < tyr) { pvx = 0.0 } else { pvy = 0.0 }
            } elif (pi == 2) {
                pvx = 0.0
                pvy = 0.0
            }
            if (tb > ta) {
                // ship position AT THE PIECE START (same fix as bullets)
                var sx0 = bx0
                if (txr <= ta) { sx0 = cx } elif (vsx != 0.0) { sx0 = bx0 + vsx * ta }
                var sy0 = by0
                if (tyr <= ta) { sy0 = cy } elif (vsy != 0.0) { sy0 = by0 + vsy * ta }
                let A_x = sx0 - sh_ex[ei]
                let A_y = sy0 - sh_ey[ei]
                let B_x = pvx - sh_evx[ei]
                let B_y = pvy - sh_ev[ei]
                let q = A_x * B_x + A_y * B_y
                let r = B_x * B_x + B_y * B_y
                var ts = 0.0
                if (r > 0.000001) {
                    ts = -q / r
                    if (ts < 0.0) { ts = 0.0 }
                    if (ts > tb - ta) { ts = tb - ta }
                }
                let dx = A_x + B_x * ts
                let dy = A_y + B_y * ts
                let f = dx * dx + dy * dy
                if (f < m2) { m2 = f }
            }
            ta = tb
            pi = pi + 1
        }
        ei = ei + 1
    }
    return sqrt(m2)
}

def st_eq(case_name : string; got, want : int) {
    if (got == want) {
        print("SELFTEST {case_name} {got} (want {want})\n")
    } else {
        st_fails ++
        print("SELFTEST {case_name} {got} (want {want}) FAILED\n")
    }
}

def st_voicestack {
    // clips: a = 3.0 s @100, b = 1.0 s @100 (frames)
    vs_reset()
    clear(clips)
    vs_register("a", 100, 300)
    vs_register("b", 100, 100)
    vs_request("a")
    vs_tick(1.0)                      // a at 100
    st_eq("voice play a", voice_pos, 100)
    vs_request("b")                   // interrupts a at 100
    st_eq("voice stack depth", length(voice_stack), 1)
    st_eq("voice cur b", voice_cur == "b" ? 1 : 0, 1)
    vs_tick(1.0)                      // b at 100 -> finishes, resumes a
    st_eq("voice resume a", voice_cur == "a" ? 1 : 0, 1)
    st_eq("voice resume pos", voice_pos, 100)
    vs_tick(2.0)                      // a 100+200=300 -> all done
    st_eq("voice all done", voice_playing ? 1 : 0, 0)
    st_eq("voice stack empty", length(voice_stack), 0)
    // double interrupt (LIFO order)
    vs_reset()
    vs_register("c", 100, 1000)
    vs_register("d", 100, 100)
    vs_register("e", 100, 100)
    vs_request("c")
    vs_tick(0.5)
    vs_request("d")                   // c suspended at 50
    vs_tick(0.5)
    vs_request("e")                   // d suspended at 50
    st_eq("lifo depth", length(voice_stack), 2)
    vs_tick(0.5)
    vs_tick(0.5)                      // e done -> d resumes at 50
    st_eq("lifo d", voice_cur == "d" ? 1 : 0, 1)
    st_eq("lifo d pos", voice_pos, 50)
    vs_tick(0.5)                      // d done -> c resumes at 50
    st_eq("lifo c", voice_cur == "c" ? 1 : 0, 1)
    st_eq("lifo c pos", voice_pos, 50)
}

def st_tts_runtime {
    // TTS ROADMAP (PLAN ADDENDUM #5): runtime synthesis via piper with a
    // persistent disk cache, played through the UNCHANGED voice stack.
    // The synthesizer is stubbed (a byte-copy of an existing clip), so
    // the cache/register/play/interrupt logic is tested headless and
    // deterministic - no piper needed, no network, no device.
    tts_stub = true
    tts_stub_calls = 0
    vs_reset()
    clear(clips)
    // hermetic: drop any wav left by a previous run (the disk cache is
    // persistent by design, the selftest must not depend on it)
    let stwav = tts_cache_wav(tts_clip_name("selftest runtime line"))
    let stpre = stat(stwav)
    if (stpre.is_valid) { remove(stwav) }
    // deterministic cache naming
    st_eq("tts name deterministic", tts_clip_name("hello world") == tts_clip_name("hello world") ? 1 : 0, 1)
    st_eq("tts name distinct", tts_clip_name("hello world") != tts_clip_name("hello there") ? 1 : 0, 1)
    st_eq("tts name prefix", starts_with(tts_clip_name("Test Line! 42"), "tts_") ? 1 : 0, 1)
    // cache miss -> stub synth -> decode -> register -> play
    let ok = tts_say_text("selftest runtime line")
    st_eq("tts say ok", ok ? 1 : 0, 1)
    st_eq("tts synth once", tts_stub_calls, 1)
    st_eq("tts playing", voice_playing ? 1 : 0, 1)
    st_eq("tts cur is clip", voice_cur == tts_last_clip ? 1 : 0, 1)
    st_eq("tts clip named", starts_with(tts_last_clip, "tts_") ? 1 : 0, 1)
    // instant cache hit: the second request must NOT synthesize again
    let ok2 = tts_say_text("selftest runtime line")
    st_eq("tts say again ok", ok2 ? 1 : 0, 1)
    st_eq("tts cache hit", tts_stub_calls, 1)
    // R8 interrupt + LIFO resume against a runtime clip: the runtime
    // line is suspended at its CURRENT position, the fixed "go" line
    // plays to the end, then the runtime line resumes at that offset
    vs_register("go", 22050, 22050)
    vs_tick(1.0 / 60.0)
    vs_tick(1.0 / 60.0)
    let pos_before = voice_pos
    vs_request("go")
    st_eq("tts interrupted", voice_cur == "go" ? 1 : 0, 1)
    var ticks = 0
    while (voice_playing && voice_cur != tts_last_clip && ticks < 6000) {
        vs_tick(1.0 / 60.0)
        ticks = ticks + 1
    }
    st_eq("tts resume cur", voice_cur == tts_last_clip ? 1 : 0, 1)
    st_eq("tts resume pos", voice_pos == pos_before ? 1 : 0, 1)
    st_eq("tts resume playing", voice_playing ? 1 : 0, 1)
    ticks = 0
    while (voice_playing && ticks < 6000) {
        vs_tick(1.0 / 60.0)
        ticks = ticks + 1
    }
    st_eq("tts finished", voice_playing ? 0 : 1, 1)
    st_eq("tts finite ticks", ticks < 6000 ? 1 : 0, 1)
    // leave a clean slate (and no generated wav in the workspace)
    tts_stub = false
    vs_reset()
    clear(clips)
    let stpost = stat(stwav)
    if (stpost.is_valid) { remove(stwav) }
}

def st_font {
    st_eq("tracepts", trace_count("TRIANGLE"), 72)
    st_eq("traceptsA", trace_count("A"), 10)
}

def st_polynull {
    // three frames through the null backend: counters must stay equal
    I3.init(RenderBackend.none)
    I3.shot("", -1)      // no screenshot in the selftest
    I3.frame() $() { I3.tri(0.0, 0.0, 10.0, 0.0, 0.0, 10.0, float3(1.0, 0.0, 0.0)) }
    I3.frame() $() { I3.tri(0.0, 0.0, 10.0, 0.0, 0.0, 10.0, float3(0.0, 1.0, 0.0)) }
    I3.frame() $() { I3.tri(0.0, 0.0, 10.0, 0.0, 0.0, 10.0, float3(0.0, 0.0, 1.0)) }
    st_eq("polynull", I3.poly_tris(), 3)
    st_eq("polyframes", I3.poly_frames(), 3)
}

def st_ring {
    // pinned geometry: the two reference ring radii of the 2022 build
    // (adjacent-corner run R 1818.8254, opposite-corner R 2657.4902),
    // reproduced by constructing runs with the exact center distances
    // (opposite-corner chord uses corner 2 = 1250,770)
    reset_catch()
    make_run(0, 1, 1713.4835800793, false)
    st_eq("ring adj R", int(run_r + 0.5), 1819)
    st_eq("ring adj dur", int(run_dur * 100.0 + 0.5), 340)
    reset_catch()
    make_run(0, 2, 2559.9324885236, false)
    st_eq("ring opp R", int(run_r + 0.5), 2657)
    // duration shrinks with catches and clamps at 1.7 s; size clamps 34
    reset_catch()
    caught = 5
    make_run(0, 1, 1713.4835800793, false)
    st_eq("ring dur 295", int(run_dur * 100.0 + 0.5), 295)
    caught = 25
    make_run(0, 1, 1713.4835800793, false)
    st_eq("ring dur clamp", int(run_dur * 100.0 + 0.5), 170)
    st_eq("ring size clamp", int(tri_size + 0.5), 34)
    reset_catch()
}

def st_catchplay {
    // voice clips under the tts names (fake lengths; logic only)
    vs_reset()
    clear(clips)
    vs_register("intro", 100, 1000)
    vs_register("go", 100, 1000)
    vs_register("praise1", 100, 1000)
    vs_register("praise2", 100, 1000)
    vs_register("missed", 100, 1000)
    vs_register("win", 100, 1000)
    vs_register("theater", 100, 1000)
    reset_catch()
    make_run(0, 1, 1713.4835800793, false)
    run_t = run_dur * 0.5
    tri_ang = 0.0
    try_catch_click(ring_pos())
    st_eq("catch caught", caught, 1)
    st_eq("catch score", score, 125)
    st_eq("catch voice", voice_cur == "praise1" ? 1 : 0, 1)
    scan_on = false
    make_run(0, 1, 1713.4835800793, false)
    run_t = run_dur * 0.5
    try_catch_click(ring_pos())
    st_eq("catch combo score", score, 300)
    caught = target - 1
    scan_on = false
    make_run(0, 1, 1713.4835800793, false)
    run_t = run_dur * 0.5
    try_catch_click(ring_pos())
    st_eq("catch win state", gs == GameState.win_cutscene ? 1 : 0, 1)
    st_eq("catch win voice", voice_cur == "win" ? 1 : 0, 1)
    gs = GameState.catching
    vs_reset()
    reset_catch()
    lives = 2
    run_on = true
    run_t = run_dur
    update_catch(0.016)
    st_eq("catch escape lives", lives, 1)
    run_on = true
    run_t = run_dur
    update_catch(0.016)
    st_eq("catch escape lives2", lives, 0)
    st_eq("catch gameover", gs == GameState.gameover ? 1 : 0, 1)
    gs = GameState.opening
}

def st_models {
    th_init_models()
    load_model(0)
    st_eq("model0", tri_count, 12)
    st_eq("model0 name", model_name == "CUBE" ? 1 : 0, 1)
    load_model(1)
    st_eq("model1", tri_count, 6)
    load_model(2)
    st_eq("model2", tri_count, 8)
    load_model(3)
    st_eq("model3", tri_count, 20)
    // parser fixture: 2 quads + 1 triangle = 5 triangles after the fan
    // triangulation (exercises n-gon faces and the v/vt/vn slash form)
    fwrite("models/__fixture.obj", "v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1/1 2/1 3/1 4/1\nf 4/1 3/1 2/1 1/1\nf 1 2 3\n")
    load_obj("models/__fixture.obj")
    st_eq("fixture5", tri_count, 5)
    load_obj("models/nope.obj")
    st_eq("missing", tri_count, 0)
    // NOTE: load_model PANICS on a missing model (loud failure); the
    // loader-level tri_count == 0 is what the gameplay path checks
    // cycling: 70 updates on the cube -> index 70 % 12, no label yet
    load_model(0)
    theater_pt = 0.0
    theater_trace = false
    var i = 0
    while (i < 70) {
        update_theater(1.0 / 60.0)
        i = i + 1
    }
    st_eq("cycle idx", tri_idx, 10)
    st_eq("cycle trace off", theater_trace ? 1 : 0, 0)
    // label: at 4 s the one-shot trace starts and ends by itself
    theater_pt = 3.995
    update_theater(1.0 / 60.0)
    st_eq("label on", theater_trace ? 1 : 0, 1)
    st_eq("label scan", scan_n > 0 ? 1 : 0, 1)
    var guard = 0
    var gs_save = gs
    gs = GameState.theater
    while (theater_trace && guard < 10000) {
        th_trace_frame()
        guard = guard + 1
    }
    gs = gs_save
    st_eq("label ends", theater_trace ? 1 : 0, 0)
    st_eq("label polys back", tri_count > 0 ? 1 : 0, 1)
}

// park g_seed so the NEXT kill roll (max chance 0.34) finds no drop:
// deterministic injections stay the only actors (used before every
// injection whose kill must not spawn a pickup)
def st_no_drop_seed {
    var sd : uint = 1u
    while (sd < 1000000u) {
        g_seed = sd
        if (rndf() >= 0.34) { return }
        sd = sd + 1u
    }
    g_seed = 7u
}

// no background actors: consume the wave spawn queue and clear the
// field (a reset_shmup always starts wave 1, which spawns up to the
// alive cap during a test)
def st_drain_wave {
    sq_i = length(sq_t)
    while (length(sh_ex) > 0) {
        remove_enemy(0)
    }
}

def st_wave_banner {
    // the wave banner shows once per game (wave 1); later levels start
    // silently - no repeated "WAVE n" at every level start
    let seed0 = g_seed
    reset_shmup()
    st_eq("wave1 banner", scan_on ? 1 : 0, 1)
    scan_on = false
    scan_n = 0
    start_wave(2)
    st_eq("wave2 silent", scan_on ? 1 : 0, 0)
    start_wave(5)
    st_eq("boss banner", scan_on ? 1 : 0, 1)
    scan_on = false
    scan_n = 0
    reset_shmup()
    g_seed = seed0
}

def st_shmup {
    // 1. reset: lives 3, score 0, kills 0
    time_now = 5.0
    reset_shmup()
    st_eq("shmup reset", lives * 1000 + score * 10 + sh_kills, 3000)
    st_eq("shmup wave1 scan", scan_on ? 1 : 0, 1)
    scan_on = false
    st_eq("shmup wave1 queue", length(sq_t) > 0 ? 1 : 0, 1)
    st_eq("shmup wave1 kind", sh_wave_kind(sh_wave) == WaveKind.v_form ? 1 : 0, 1)
    // suppress timers so injections are the only actors
    sh_fire_t = time_now + 10.0
    // 2. bullet hit: overlap -> drone kill, score +100, both removed
    // (kills roll drops since v3 - park the PRNG past the drop chance
    // so the injections stay the only actors)
    st_no_drop_seed()
    push(sh_ex, 402.0)
    push(sh_ey, 300.0)
    push(sh_ev, 100.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup hit", sh_kills * 10000 + score * 10 + length(sh_bx) * 2 + length(sh_ex), 11000)
    // 3. weaver takes 2 hits (250 pts on the second)
    st_no_drop_seed()
    push(sh_ex, 402.0)
    push(sh_ey, 300.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.weaver)
    push(sh_ehp, 2)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup weaver1", sh_ehp[0] * 10 + length(sh_ex), 11)
    push(sh_bx, sh_ex[0])
    push(sh_by, sh_ey[0])
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup weaver2", score, 350)
    // 4. ram: tank on the ship -> one life, invulnerability, enemy gone
    st_no_drop_seed()
    push(sh_ex, 100.0)
    push(sh_ey, 700.0)
    push(sh_ev, 100.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.tank)
    push(sh_ehp, 3)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup ram", lives * 100 + length(sh_ex), 200)
    st_eq("shmup inv", time_now < sh_inv_t ? 1 : 0, 1)
    // 5. death: last life lost -> gameover (after the invulnerability)
    time_now = time_now + 2.0
    lives = 1
    var gs_save = gs
    st_no_drop_seed()
    push(sh_ex, 100.0)
    push(sh_ey, 700.0)
    push(sh_ev, 100.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup death", (gs == GameState.gameover ? 1 : 0) * 10 + lives, 10)
    st_eq("shmup death kills line", sh_kills > 0 ? 1 : 0, 1)
    gs = gs_save
    // 6. gunner fires an aimed shot at the ship
    time_now = time_now + 2.0
    reset_shmup()
    scan_on = false
    sh_fire_t = time_now + 10.0
    push(sh_ex, 100.0)
    push(sh_ey, 650.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.gunner)
    push(sh_ehp, 2)
    push(sh_eft, time_now)
    push(sh_eg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("shmup gunner fire", length(sh_ebx) * 10 + (sh_ebvy[0] > 200.0 ? 1 : 0), 11)
    // 7. graze: a bullet passes the 40 px ring without a hit -> +25 once
    var s0 = score
    push(sh_ebx, 640.0)
    push(sh_eby, 430.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, -230.0)
    push(sh_ebg, 0)
    update_shmup(0.016, float2(640.0, 400.0))
    st_eq("shmup graze", score - s0, 25)
    st_eq("shmup graze once", sh_grazes, 1)
    // 8. slot cycle: 1 ship + 2 enemies + 1 bullet + 1 enemy bullet -> 10
    reset_shmup()
    scan_on = false
    push(sh_ex, 100.0)
    push(sh_ey, 100.0)
    push(sh_ev, 100.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    push(sh_ex, 200.0)
    push(sh_ey, 100.0)
    push(sh_ev, 100.0)
    push(sh_evx, 0.0)
    push(sh_eph, 1.0)
    push(sh_et, ShEnemyType.weaver)
    push(sh_ehp, 2)
    push(sh_eft, time_now + 10.0)
    push(sh_eg, 0)
    push(sh_bx, 300.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    push(sh_ebx, 400.0)
    push(sh_eby, 300.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 230.0)
    push(sh_ebg, 0)
    st_eq("shmup cycle", sh_slot(0, 5) + sh_slot(1, 5) + sh_slot(2, 5) + sh_slot(3, 5) + sh_slot(4, 5), 10)
    reset_shmup()
    scan_on = false
}

def st_shmup_boss {
    // boss wave: spawn, inject hits, kill -> +2000, +1 life, praise voice,
    // then the wave-clear flow rolls into wave 6
    time_now = 100.0
    reset_shmup()
    scan_on = false
    sh_fire_t = time_now + 10.0
    sh_wave = 5
    start_wave(5)
    scan_on = false
    st_eq("boss pending", sh_boss_pending ? 1 : 0, 1)
    var f0 = 0
    while (sh_boss_on == false && f0 < 300) {
        time_now = time_now + 1.0 / 60.0
        update_shmup(1.0 / 60.0, float2(100.0, 700.0))
        f0++
    }
    st_eq("boss up", sh_boss_on ? 1 : 0, 1)
    st_eq("boss mhp", sh_boss_mhp, 30)
    st_eq("boss phase1", sh_boss_phase(), 1)
    var s0 = score
    var l0 = lives
    var c0 = sh_pulse_charges
    var guard = 0
    var enrage_seen = 0
    while (sh_boss_on && guard < 60) {
        if (scan_on) { enrage_seen = 1; scan_on = false; sh_scan_t = -1.0 }
        push(sh_bx, sh_boss_x)
        push(sh_by, sh_boss_y)
        push(sh_bvx, 0.0)
        push(sh_bvy, -560.0)
        time_now = time_now + 1.0 / 60.0
        update_shmup(1.0 / 60.0, float2(100.0, 700.0))
        guard++
    }
    st_eq("boss enrage seen", enrage_seen, 1)
    st_eq("boss dead", sh_boss_on ? 1 : 0, 0)
    st_eq("boss score", score - s0, 3500)   // 3000 kill + 500 clear bonus
    st_eq("boss life", lives - l0, 1)
    st_eq("boss pulse charge", sh_pulse_charges - c0, 1)
    st_eq("boss praise", (voice_cur == "praise1" || voice_cur == "praise2") ? 1 : 0, 1)
    st_eq("boss clear", sh_clearing ? 1 : 0, 1)
    st_eq("boss clear bonus", (score - s0 - 3000) / 100, 5)
    var f2 = 0
    // drain until wave 6 actually starts (the clear/next-wave scans'
    // length depends on the tracing pass count - do not hardcode it)
    while (sh_wave < 6 && f2 < 3000) {
        time_now = time_now + 1.0 / 60.0
        update_shmup(1.0 / 60.0, float2(1180.0, 750.0))
        f2++
    }
    st_eq("boss next wave", sh_wave, 6)
    st_eq("boss next queue", length(sq_t) > 0 ? 1 : 0, 1)
    st_eq("boss next tier", sh_tier, 1)
    vs_reset()
    clear(clips)
    reset_shmup()
    scan_on = false
}

def st_shmup_boss2 {
    // enrage freeze + the body as a ram hazard
    time_now = 500.0
    reset_shmup()
    sh_fire_t = time_now + 99.0
    sh_wave = 5
    start_wave(5)
    scan_on = false
    sh_scan_t = -1.0
    var f0 = 0
    while (sh_boss_on == false && f0 < 300) {
        time_now = time_now + 1.0 / 60.0
        update_shmup(1.0 / 60.0, float2(100.0, 700.0))
        f0++
    }
    st_eq("boss2 up", sh_boss_on ? 1 : 0, 1)
    st_eq("boss2 phase1", sh_boss_phase(), 1)
    // drop hp into the enrage window (9/30 <= 1/3) -> the one-shot scan
    // freezes combat
    sh_boss_hp = 9
    time_now = time_now + 1.0 / 60.0
    update_shmup(1.0 / 60.0, float2(100.0, 700.0))
    st_eq("boss2 enraged scan", scan_on ? 1 : 0, 1)
    st_eq("boss2 phase seen", sh_boss_phase_seen, 3)
    var st0 = sh_time
    time_now = time_now + 1.0 / 60.0
    update_shmup(1.0 / 60.0, float2(100.0, 700.0))
    st_eq("boss2 frozen", int(sh_time * 1000.0), int(st0 * 1000.0))
    scan_on = false
    sh_scan_t = -1.0
    // the 84 px body is a hazard: putting the ship on the boss costs a
    // life (fan/ring suppressed for determinism)
    var l0 = lives
    sh_boss_ft = time_now + 10.0
    sh_boss_ring_t = time_now + 10.0
    time_now = time_now + 2.0
    sh_inv_t = -99.0
    update_shmup(1.0 / 60.0, float2(sh_boss_x, sh_boss_y))
    st_eq("boss2 contact", lives - l0, -1)
    st_eq("boss2 contact inv", time_now < sh_inv_t ? 1 : 0, 1)
    st_eq("boss2 alive", sh_boss_on ? 1 : 0, 1)
    vs_reset()
    clear(clips)
    reset_shmup()
    scan_on = false
}

def st_shmup_e2e {
    // Full shmup flow through the REAL dispatcher (gm_frame), null backend,
    // deterministic xorshift PRNG (the game's own rndf/g_seed). Covers:
    // title -> right-click entry -> say("shoot") -> autofire -> spawning ->
    // autopilot kills -> forced last-life loss -> gameover scan -> retry
    // to title, plus the 1-polygon discipline across every drawn frame.
    I3.init(RenderBackend.none)
    I3.shot("", -1)      // no screenshot in the selftest
    vs_reset()
    clear(clips)
    vs_register("intro", 100, 1000)
    vs_register("go", 100, 1000)
    vs_register("praise1", 100, 1000)
    vs_register("praise2", 100, 1000)
    vs_register("missed", 100, 1000)
    vs_register("theater", 100, 1000)
    vs_register("win", 100, 1000)
    vs_register("shoot", 100, 1000)
    gm_init()
    st_eq("e2e boot opening", gs == GameState.opening ? 1 : 0, 1)
    // This focused shmup regression bypasses the long narrative opening,
    // then tests the same real menu dispatcher used after its final prompt.
    gm_start_menu(1)
    st_eq("e2e menu", gs == GameState.menu ? 1 : 0, 1)
    gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
    st_eq("e2e enter shmup", gs == GameState.shmup ? 1 : 0, 1)
    st_eq("e2e voice shoot", voice_cur == "shoot" ? 1 : 0, 1)
    st_eq("e2e reset", lives * 100 + score, 300)
    // wave 1 drones: wait out the intro scan, then autopilot - hover
    // under the lowest enemy; bullets rising through the enemy column
    // kill it (sway amplitude ~13 px < bullet radius 20 px)
    var kills0 = sh_kills
    var guard = 0
    var seen_enemy = 0
    var seen_bullet = 0
    var in_shmup = true
    while (guard < 7200 && sh_kills - kills0 < 3) {
        var tx = 640.0
        var ty = 400.0
        if (length(sh_ex) > 0) {
            seen_enemy = 1
            var best = 0
            var bey = -1.0
            for (i in range(length(sh_ex))) {
                if (sh_ey[i] > bey) { bey = sh_ey[i]; best = i }
            }
            tx = sh_ex[best]
            ty = bey + 60.0
        }
        if (length(sh_bx) > 0) { seen_bullet = 1 }
        gm_frame(1.0 / 60.0, tx, ty, false, false)
        if (gs != GameState.shmup) { in_shmup = false; break }
        guard++
    }
    st_eq("e2e enemy seen", seen_enemy, 1)
    st_eq("e2e bullet seen", seen_bullet, 1)
    st_eq("e2e kills", sh_kills - kills0 >= 3 ? 1 : 0, 1)
    st_eq("e2e survived", in_shmup ? 1 : 0, 1)
    st_eq("e2e wave still 1", sh_wave, 1)
    if (in_shmup) {
        // deterministic last-life loss: enemy right under the ship (25 px,
        // inside the 28 px ram radius, below the bullet spawn line so a
        // rising bullet cannot steal the kill)
        lives = 1
        sh_shield = 0
        time_now = time_now + 2.0
        sh_inv_t = -99.0
        st_no_drop_seed()
        push(sh_ex, mpos.x)
        push(sh_ey, mpos.y + 25.0)
        push(sh_ev, 100.0)
        push(sh_evx, 0.0)
        push(sh_eph, 0.0)
        push(sh_et, ShEnemyType.drone)
        push(sh_ehp, 1)
        push(sh_eft, time_now + 10.0)
        push(sh_eg, 0)
        gm_frame(1.0 / 60.0, mpos.x, mpos.y, false, false)
        st_eq("e2e gameover", gs == GameState.gameover ? 1 : 0, 1)
        st_eq("e2e over score", (score - sh_kills * 100) % 25, 0)
        st_eq("e2e over scan", scan_on ? 1 : 0, 1)
        var f2 = 0
        while (f2 < 10) {
            gm_frame(1.0 / 60.0, 640.0, 400.0, false, false)
            f2++
        }
        st_eq("e2e over sticky", gs == GameState.gameover ? 1 : 0, 1)
        // click -> menu (the central hub since ADDENDUM #28)
        gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
        st_eq("e2e retry", gs == GameState.menu ? 1 : 0, 1)
        st_eq("e2e menu scan", scan_on ? 1 : 0, 1)
    }
    // exactly one polygon per frame through the whole flow
    st_eq("e2e polys", I3.poly_tris() == I3.poly_frames() ? 1 : 0, 1)
    // leave a clean slate for anything that runs after
    vs_reset()
    clear(clips)
    gm_init()
    scan_on = false
}

def st_tri_opening {
    lmb_reset()
    st_eq("mouse first press", lmb_pressed(true) ? 1 : 0, 1)
    st_eq("mouse held not repeat", lmb_pressed(true) ? 1 : 0, 0)
    st_eq("mouse release", lmb_pressed(false) ? 1 : 0, 0)
    st_eq("mouse second press", lmb_pressed(true) ? 1 : 0, 1)
    lmb_reset()
    I3.init(RenderBackend.none)
    gm_init()
    st_eq("tri opening boot", gs == GameState.opening ? 1 : 0, 1)
    st_eq("tri logo phase", tri_phase == TriIntroPhase.start ? 1 : 0, 1)
    st_eq("tri start no title text", scan_on ? 1 : 0, 0)
    for (i in range(181)) { gm_frame(1.0 / 60.0, 640.0, 400.0, false, false) }
    st_eq("tri intro 3s", tri_phase == TriIntroPhase.juggling ? 1 : 0, 1)
    for (i in range(361)) { gm_frame(1.0 / 60.0, 640.0, 400.0, false, false) }
    st_eq("tri juggling", tri_phase == TriIntroPhase.moving ? 1 : 0, 1)
    time_now = tri_phase_start + 10.01
    gm_frame(1.0 / 60.0, 640.0, 400.0, false, false)
    st_eq("tri moving", tri_phase == TriIntroPhase.talking1 ? 1 : 0, 1)
    time_now = tri_phase_start + 2.81
    gm_frame(1.0 / 60.0, 640.0, 400.0, false, false)
    st_eq("tri talking1", tri_phase == TriIntroPhase.talking2 ? 1 : 0, 1)
    time_now = tri_phase_start + 8.21
    gm_frame(1.0 / 60.0, 640.0, 400.0, false, false)
    st_eq("tri dance", tri_phase == TriIntroPhase.waiting ? 1 : 0, 1)
    gm_frame(1.0 / 60.0, 640.0, 430.0, true, false)
    st_eq("tri click purr", tri_phase == TriIntroPhase.purring ? 1 : 0, 1)
    gm_frame(1.0 / 60.0, 640.0, 430.0, false, false)
    st_eq("tri purr visual response", abs(tri_open_a.y - tri_open_base_a.y) > 0.1 ? 1 : 0, 1)
    time_now = tri_phase_start + 2.01
    gm_frame(1.0 / 60.0, 640.0, 430.0, false, false)
    st_eq("tri purr done", tri_phase == TriIntroPhase.tank ? 1 : 0, 1)
    time_now = tri_phase_start + 5.01
    gm_frame(1.0 / 60.0, 640.0, 430.0, false, false)
    st_eq("tri thank", tri_phase == TriIntroPhase.letsplay ? 1 : 0, 1)
    time_now = tri_phase_start + 2.01
    gm_frame(1.0 / 60.0, 640.0, 430.0, false, false)
    st_eq("tri tags", tri_phase == TriIntroPhase.tags ? 1 : 0, 1)
    gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
    st_eq("tri menu handoff", gs == GameState.menu ? 1 : 0, 1)
    st_eq("tri poly invariant", I3.poly_tris() == I3.poly_frames() ? 1 : 0, 1)
    gm_init()
    scan_on = false
}

def st_menu {
    // After the tri.das opening's final prompt, the original game menu
    // remains the hub. UP/DOWN switches games; centre starts one.
    let seed0 = g_seed
    gm_init()
    st_eq("menu boot opening", gs == GameState.opening ? 1 : 0, 1)
    st_eq("menu catch explanation", menu_help(0) == "CLICK TRIANGLE TO CATCH" ? 1 : 0, 1)
    st_eq("menu shooter explanation", menu_help(1) == "MOVE MOUSE AUTO FIRE" ? 1 : 0, 1)
    st_eq("menu maze explanation", menu_help(2) == "WASD MOVE MOUSE LOOK" ? 1 : 0, 1)
    gm_start_menu(0)
    // CATCH preselected by the opening handoff
    st_eq("menu opens", gs == GameState.menu ? 1 : 0, 1)
    st_eq("menu left sel", menu_sel, 0)
    st_eq("menu scan", scan_on ? 1 : 0, 1)
    // top button -> previous (wraps to FOREST MAZE)
    gm_frame(1.0 / 60.0, 640.0, 50.0, true, false)
    st_eq("menu up", menu_sel, 2)
    // bottom button -> next (wraps back to CATCH)
    gm_frame(1.0 / 60.0, 640.0, 750.0, true, false)
    st_eq("menu down", menu_sel, 0)
    // bottom twice -> FOREST MAZE, centre starts the embedded maze
    gm_frame(1.0 / 60.0, 640.0, 750.0, true, false)
    gm_frame(1.0 / 60.0, 640.0, 750.0, true, false)
    st_eq("menu maze sel", menu_sel, 2)
    let mt = I3.poly_tris()
    let mf = I3.poly_frames()
    gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
    st_eq("menu maze start", gs == GameState.maze ? 1 : 0, 1)
    st_eq("menu maze grid", mz_cw, 19)
    st_eq("menu maze player", fp_x > 0.4 && fp_x < 0.6 ? 1 : 0, 1)
    st_eq("menu maze polys", I3.poly_tris() - mt - (I3.poly_frames() - mf), 0)
    // a few live maze frames keep the one-triangle discipline
    for (i in range(10)) {
        gm_frame(1.0 / 60.0, 640.0, 400.0, false, false)
    }
    st_eq("menu maze run", I3.poly_tris() == I3.poly_frames() ? 1 : 0, 1)
    // ADDENDUM #30: the embedded maze uses the same movement voices as
    // the standalone one. The synthetic contacts are deterministic and
    // never touch the sim; in a real GL shell mz_update supplies them.
    mz_audio = true
    mz_audio_reset()
    let st0 = key_exists(sfx_counts, "step") ? sfx_counts["step"] : 0
    mz_audio_frame(1.0 / 60.0, 0.8, 0.0, 0.0, 2.6, fp_x, fp_y)
    st_eq("menu maze step", (key_exists(sfx_counts, "step") ? sfx_counts["step"] : 0) - st0, 1)
    let ht0 = key_exists(sfx_counts, "thud") ? sfx_counts["thud"] : 0
    let sr0 = key_exists(sfx_counts, "scrape") ? sfx_counts["scrape"] : 0
    mz_audio_frame(1.0 / 60.0, 0.4, 1.0, 2.0, 2.0, fp_x, fp_y)
    st_eq("menu maze thud", (key_exists(sfx_counts, "thud") ? sfx_counts["thud"] : 0) - ht0, 1)
    st_eq("menu maze scrape", (key_exists(sfx_counts, "scrape") ? sfx_counts["scrape"] : 0) - sr0, 1)
    st_eq("menu maze thud echo", sfx_db_of("thud") >= 100.0 ? 1 : 0, 1)
    // ADDENDUM #31: the same movement clips are force-driven in the
    // embedded shell - a harder contact is louder, a soft one is quiet.
    st_eq("menu maze force step", mz_force_step_db(2.6) > mz_force_step_db(1.0) ? 1 : 0, 1)
    st_eq("menu maze force scrape", mz_force_scrape_db(2.6, 2.6) > mz_force_scrape_db(0.5, 2.6) ? 1 : 0, 1)
    st_eq("menu maze force thud", mz_force_thud_db(2.6) > mz_force_thud_db(1.0) ? 1 : 0, 1)
    sp_set_listener(fp_x, fp_y, 0.55, fp_yaw, 1.0 / 60.0)
    sp_event_level("thud", float3(fp_x, fp_y, 0.5), mz_force_thud_db(1.0))
    let weak_scale = sp_direct_scale
    sp_event_level("thud", float3(fp_x, fp_y, 0.5), mz_force_thud_db(2.6))
    st_eq("menu maze force scale", sp_direct_scale > weak_scale * 2.0 ? 1 : 0, 1)
    sp_reset()
    mz_audio = false
    mz_audio_reset()
    // ESC path (the shell calls gm_go_menu) returns to the menu
    gm_go_menu()
    st_eq("menu back", gs == GameState.menu ? 1 : 0, 1)
    st_eq("menu back scan", scan_on ? 1 : 0, 1)
    // CATCH starts without the menu scan leaking into the game
    gm_start_menu(0)
    gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
    st_eq("menu catch start", gs == GameState.catching ? 1 : 0, 1)
    st_eq("menu catch scan", scan_on ? 1 : 0, 0)
    // right half preselects SHOOTER; centre starts it
    gm_start_menu(1)
    st_eq("menu right sel", menu_sel, 1)
    gm_frame(1.0 / 60.0, 640.0, 400.0, true, false)
    st_eq("menu shmup start", gs == GameState.shmup ? 1 : 0, 1)
    // leave a clean slate for the tests that follow
    gm_init()
    scan_on = false
    g_seed = seed0
}

// R1 across EVERY state, executed: drive gm_frame through opening ->
// menu -> catching -> win_cutscene -> theater -> shmup (forced death) ->
// gameover -> menu and require exactly ONE triangle per frame the
// whole way (the 2026-09-12 engine-wide rule: 1 tri / 1 buffer /
// 1 shader / 1 pass, clear = the only exception).
def st_poly_all {
    gm_init()
    // Exercise the opening-to-menu handoff without simulating its full
    // 30-second cinematic in this cross-state polygon regression.
    gm_open_phase(TriIntroPhase.tags)
    var seen_opening = 0
    var seen_menu = 0
    var seen_catch = 0
    var seen_win = 0
    var seen_theater = 0
    var seen_shmup = 0
    var seen_over = 0
    var mx = 0.0
    var my = 0.0
    var clicked = false
    var forced_shmup = false
    var over_clicks = 0
    let t_tris = I3.poly_tris()
    let t_frames = I3.poly_frames()
    var frame = 0
    while (frame < 9000) {
        clicked = false
        if (gs == GameState.opening) {
            seen_opening = 1
            mx = 100.0
            my = 400.0
            if (frame == 40) { clicked = true }
        } elif (gs == GameState.menu) {
            seen_menu = 1
            mx = 640.0
            my = 400.0
            if (frame % 20 == 0) { clicked = true }
        } elif (gs == GameState.catching) {
            seen_catch = 1
            if (run_on) {
                let p = ring_pos()
                mx = p.x
                my = p.y
            } elif (run_from >= 0) {
                let pc = corner_xy(run_to)
                mx = pc.x
                my = pc.y
            } else {
                mx = float(I3.scr_w()) * 0.5
                my = float(I3.scr_h()) * 0.68
            }
            if (frame > 100 && frame % 20 == 0) { clicked = true }
        } elif (gs == GameState.win_cutscene) {
            seen_win = 1
            if (frame % 40 == 0) { clicked = true }
        } elif (gs == GameState.theater) {
            seen_theater = 1
            if (frame % 40 == 0) { clicked = true }
            if (model_i == 2) {
                gs = GameState.shmup
                reset_shmup()
                forced_shmup = true
            }
        } elif (gs == GameState.shmup) {
            seen_shmup = 1
            mx = 640.0
            my = 700.0
            if (forced_shmup && frame % 60 == 0) {
                lives = 1              // the next hit ends the run
                sh_shield = 0          // a drop shield must not eat it
            }
        } elif (gs == GameState.gameover) {
            seen_over = 1
            over_clicks = over_clicks + 1
            if (over_clicks > 30 && over_clicks % 20 == 0) { clicked = true }
        }
        gm_frame(1.0 / 60.0, mx, my, clicked, false)
        frame = frame + 1
        if (frame > 40 && seen_opening + seen_menu + seen_catch + seen_win + seen_theater + seen_shmup + seen_over == 7 && over_clicks > 40) {
            break
        }
    }
    st_eq("poly-all states 7", seen_opening + seen_menu + seen_catch + seen_win + seen_theater + seen_shmup + seen_over, 7)
    st_eq("poly-all diff", I3.poly_tris() - t_tris - (I3.poly_frames() - t_frames), 0)
}

def st_shmup_more {
    // v3 features: wave kinds, splitters, drops, pickup effects, graze
    // chain, the pulse, pincer drift, tier-2 gunner pairs, and the boss
    // empty-array regression (bullet_gone flag)
    time_now = 900.0
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    // 1. wave-kind cycle over the non-boss waves
    st_eq("more kind 1", sh_wave_kind(1) == WaveKind.v_form ? 1 : 0, 1)
    st_eq("more kind 4", sh_wave_kind(4) == WaveKind.rush ? 1 : 0, 1)
    st_eq("more kind 6", sh_wave_kind(6) == WaveKind.pincer ? 1 : 0, 1)
    st_eq("more kind 7", sh_wave_kind(7) == WaveKind.v_form ? 1 : 0, 1)
    // 2. splitter death -> two opposite splinters, +300
    st_no_drop_seed()
    push(sh_ex, 400.0)
    push(sh_ey, 300.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.splitter)
    push(sh_ehp, 2)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    var s0 = score
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more splitter kill", (score - s0) * 10 + length(sh_ex), 3002)
    st_eq("more splinter drift", sh_evx[0] * sh_evx[1] < 0.0 ? 1 : 0, 1)
    st_eq("more splinter hp", sh_ehp[0] * 10 + sh_ehp[1], 11)
    // 3. splinter kill: +50 and NEVER a drop roll
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    g_seed = 3u
    push(sh_ex, 400.0)
    push(sh_ey, 300.0)
    push(sh_ev, 0.0)
    push(sh_evx, 85.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.splinter)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    s0 = score
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more splinter kill", (score - s0) * 10 + length(sh_pux), 500)
    // 4. drops: seed the kill so it MUST drop, predict the type roll
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    var sd : uint = 1u
    while (sd < 1000000u) {
        g_seed = sd
        if (rndf() < 0.34) { break }
        sd = sd + 1u
    }
    let r2 = rndf()          // the same roll the kill will consume
    var want_type = ShPower.spread
    if (r2 >= 0.80) { want_type = ShPower.life } elif (r2 >= 0.35) { want_type = ShPower.shield }
    g_seed = sd              // rewind: chance roll r1, then type roll r2
    push(sh_ex, 400.0)
    push(sh_ey, 300.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.tank)
    push(sh_ehp, 3)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more drop", length(sh_pux), 1)
    st_eq("more drop type", sh_put[0] == want_type ? 1 : 0, 1)
    // 5. pickup effects: shield on, overcharge +150, spread window,
    //    three-way autofire, life and its cap conversion
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    time_now = time_now + 2.0
    push(sh_pux, 100.0)
    push(sh_puy, 700.0)
    push(sh_put, ShPower.shield)
    push(sh_pup, 0.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more shield on", sh_shield, 1)
    st_eq("more shield eaten", length(sh_pux), 0)
    push(sh_pux, 100.0)
    push(sh_puy, 700.0)
    push(sh_put, ShPower.shield)
    push(sh_pup, 0.0)
    s0 = score
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more shield overcharge", (score - s0) * 10 + sh_shield, 1501)
    push(sh_pux, 100.0)
    push(sh_puy, 700.0)
    push(sh_put, ShPower.spread)
    push(sh_pup, 0.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more spread on", time_now < sh_spread_t ? 1 : 0, 1)
    sh_fire_t = time_now
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more spread volley", length(sh_bx) * 10 + length(sh_bvy), 33)
    st_eq("more spread angle", sh_bvx[1] * sh_bvx[2] < 0.0 ? 1 : 0, 1)
    st_eq("more lives", lives, 3)
    push(sh_pux, 100.0)
    push(sh_puy, 700.0)
    push(sh_put, ShPower.life)
    push(sh_pup, 0.0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more life", lives, 4)
    lives = 5
    push(sh_pux, 100.0)
    push(sh_puy, 700.0)
    push(sh_put, ShPower.life)
    push(sh_pup, 0.0)
    s0 = score
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more life cap", (lives - 5) * 1000 + (score - s0), 500)
    // 6. the shield absorbs a bullet hit and a ram
    sh_shield = 1
    sh_inv_t = -99.0
    var l0 = lives
    push(sh_ebx, 100.0)
    push(sh_eby, 700.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 230.0)
    push(sh_ebg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more shield bullet", (lives - l0) * 10 + sh_shield, 0)
    st_eq("more shield inv", time_now < sh_inv_t ? 1 : 0, 1)
    time_now = time_now + 2.0
    sh_inv_t = -99.0
    sh_shield = 1
    st_no_drop_seed()
    st_drain_wave()
    push(sh_ex, 100.0)
    push(sh_ey, 700.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more shield ram", (lives - l0) * 10 + sh_shield * 10 + length(sh_ex), 0)
    // 7. graze chain: three quick grazes score 25 + 50 + 75
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    push(sh_ebx, 640.0)
    push(sh_eby, 436.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ebx, 603.0)
    push(sh_eby, 400.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ebx, 677.0)
    push(sh_eby, 400.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    s0 = score
    update_shmup(0.016, float2(640.0, 400.0))
    st_eq("more chain", (score - s0) * 100 + sh_grazes * 10 + sh_chain, 15033)
    // 8. the pulse: charges, spark conversion, damage, cooldown
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    time_now = time_now + 2.0
    st_no_drop_seed()
    st_drain_wave()
    push(sh_ebx, 640.0)
    push(sh_eby, 600.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ebx, 500.0)
    push(sh_eby, 700.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ebx, 640.0)
    push(sh_eby, 750.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ebx, 100.0)
    push(sh_eby, 100.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    push(sh_ex, 640.0)
    push(sh_ey, 500.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    s0 = score
    sh_pulse_key = true
    update_shmup(0.016, float2(640.0, 700.0))
    // 130 pts (3 sparks + the drone) plus the wave-clear bonus the drain
    // enables (the pulse emptied the field), 1 far bullet left
    st_eq("more pulse", (score - s0) * 10 + length(sh_ebx) * 100 + length(sh_ex) + sh_pulse_charges, 2400)
    st_eq("more pulse used", time_now >= sh_pulse_t ? 1 : 0, 1)
    sh_pulse_key = true
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more pulse cooldown", sh_pulse_charges, 0)
    // 8b. a press during a scan is buffered: not spent while the field
    // is frozen, fires on the first live frame after the scan
    sh_pulse_charges = 2
    build_scan("BOSS INCOMING", -1, 260, 5, false)
    sh_scan_t = 0.0
    scan_on = scan_n > 0
    sh_pulse_key = true
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more pulse buffered", sh_pulse_charges, 2)
    scan_on = false
    sh_scan_t = -1.0
    time_now = time_now + 1.0   // past the 0.55 s ring cooldown
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more pulse unfreezes", sh_pulse_charges, 1)
    // 9. pincer wave: every queue entry carries drift
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    start_wave(6)
    scan_on = false
    sh_scan_t = -1.0
    st_eq("more pincer queue", length(sq_t) > 0 ? 1 : 0, 1)
    var nd = 0
    for (i in range(length(sq_t))) {
        if (sq_vx[i] != 0.0) { nd = nd + 1 }
    }
    st_eq("more pincer drift", nd == length(sq_t) ? 1 : 0, 1)
    // 10. tier-2 gunner fires an aimed PAIR
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    sh_tier = 2
    push(sh_ex, 100.0)
    push(sh_ey, 650.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.gunner)
    push(sh_ehp, 2)
    push(sh_eft, time_now)
    push(sh_eg, 0)
    update_shmup(0.016, float2(100.0, 700.0))
    st_eq("more gunner pair", length(sh_ebx), 2)
    // 11. boss regression: the LAST bullet hitting an enemy must not run
    // the boss overlap check on the emptied bullet array (the 2026-09-12
    // empty-array abort; bullet_gone flag)
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    sh_boss_on = true
    sh_boss_mhp = 30
    sh_boss_hp = 30
    sh_boss_x = 640.0
    sh_boss_y = 200.0
    sh_boss_ft = time_now + 99.0
    sh_boss_ring_t = time_now + 99.0
    st_no_drop_seed()
    push(sh_ex, 400.0)
    push(sh_ey, 300.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    push(sh_bx, 400.0)
    push(sh_by, 300.0)
    push(sh_bvx, 0.0)
    push(sh_bvy, -560.0)
    // exactly ONE bullet in flight: when it dies on the enemy the bullet
    // array is EMPTY - the old code then ran the boss overlap check and
    // indexed sh_bx[0] out of bounds (runtime abort while the boss lives)
    time_now = time_now + 1.0 / 60.0
    update_shmup(1.0 / 60.0, float2(100.0, 700.0))
    st_eq("more boss flag hp", sh_boss_hp, 30)       // untouched by the bug path
    st_eq("more boss flag gone", length(sh_bx), 0)   // array drained, no abort
    st_eq("more boss flag on", sh_boss_on ? 1 : 0, 1)
    // 12. boss fan aim regression: the fan aims from the MUZZLE. A ship
    // 400 px to the right at muzzle height must be HIT (the old
    // center-origin aim passed ~30 px below it - graze only, forever).
    // Bullets deal HALF damage since 2026-09-12 #2, so the life goes on
    // the SECOND hit - wait for it
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    sh_time = 0.0
    sh_boss_on = true
    sh_boss_mhp = 30
    sh_boss_hp = 30
    sh_boss_ft = time_now
    sh_boss_ring_t = time_now + 99.0
    sh_boss_add_t = time_now + 99.0
    sh_boss_phase_seen = 1
    let bt2 = 1.0 / 60.0
    let px2 = 640.0 + sin(bt2 * 0.9) * 260.0 + 400.0
    let py2 = 130.0 + sin(bt2 * 1.7) * 40.0 + 30.0
    var lf = lives
    var fguard = 0
    while (fguard < 500 && lives == lf) {
        time_now = time_now + 1.0 / 60.0
        update_shmup(1.0 / 60.0, float2(px2, py2))
        fguard++
    }
    st_eq("more fan aim", lf - lives, 1)
    // 13. enemy bullets deal HALF damage: wound first, life second;
    // a ram still costs the WHOLE life and clears the wound. A far-away
    // parked enemy keeps the field non-empty, so no wave-clear scan
    // freezes the sim mid-test
    reset_shmup()
    scan_on = false
    sh_scan_t = -1.0
    sh_fire_t = time_now + 99.0
    time_now = time_now + 2.0
    st_no_drop_seed()
    st_drain_wave()
    push(sh_ex, 100.0)
    push(sh_ey, 100.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    var lh = lives
    push(sh_ebx, 640.0)
    push(sh_eby, 700.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more half hurt", (lh - lives) * 10 + sh_hurt, 1)
    st_eq("more half inv", time_now < sh_inv_t ? 1 : 0, 1)
    time_now = time_now + 1.0   // past the 0.5 s wound invulnerability
    push(sh_ebx, 640.0)
    push(sh_eby, 700.0)
    push(sh_ebvx, 0.0)
    push(sh_ebvy, 0.0)
    push(sh_ebg, 0)
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more half life", (lh - lives) * 10 + sh_hurt, 10)
    time_now = time_now + 2.0   // past the 1.5 s life-loss invulnerability
    sh_inv_t = -99.0
    sh_hurt = 1                 // pre-wounded: the ram must clear it
    st_no_drop_seed()
    push(sh_ex, 640.0)
    push(sh_ey, 700.0)
    push(sh_ev, 0.0)
    push(sh_evx, 0.0)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.drone)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    update_shmup(0.016, float2(640.0, 700.0))
    st_eq("more ram full", (lh - lives) * 10 + sh_hurt, 20)
    vs_reset()
    clear(clips)
    reset_shmup()
    scan_on = false
}

def st_shmup_boss_clear {
    // PASSABILITY PROOF (user 2026-09-12: the boss was too hard; it
    // must be beatable, and the playthrough verifies that forever): a
    // speed-limited autopilot (560 px/s cursor - human-plausible, not a
    // teleport) with lead-aim and exact 2-D trajectory dodging (every
    // candidate position is validated along the whole flight path, not
    // just at the destination) must beat the tier-1 boss through ALL
    // THREE phases with lives to spare. The panic pulse - a normal game
    // mechanic - fires only when NO safe position exists at all.
    I3.init(RenderBackend.none)
    I3.shot("", -1)
    vs_reset()
    clear(clips)
    vs_register("intro", 100, 1000)
    vs_register("go", 100, 1000)
    vs_register("praise1", 100, 1000)
    vs_register("praise2", 100, 1000)
    vs_register("missed", 100, 1000)
    vs_register("theater", 100, 1000)
    vs_register("win", 100, 1000)
    vs_register("shoot", 100, 1000)
    gm_init()
    gs = GameState.shmup
    reset_shmup()
    start_wave(5)          // the tier-1 boss
    var bot_x = 640.0
    var bot_y = 640.0
    var prev_bx = sh_boss_x
    var boss_seen = false
    var killed = false
    var seen_p3 = false
    var frames = 0
    var pulse_now = false
    while (frames < 9000 && gs == GameState.shmup) {
        var tx = 640.0
        var ty = 640.0
        if (sh_boss_on) {
            boss_seen = true
            if (sh_boss_phase_seen == 3) { seen_p3 = true }
            // lead the moving boss: estimate its vx, aim ahead by the
            // bullet flight time to its y (a fair "decent player" aim)
            let bvx = (sh_boss_x - prev_bx) * 60.0
            let flight = (bot_y - sh_boss_y) / 560.0
            let want_x0 = sh_boss_x + bvx * flight
            let want_y0 = sh_boss_y + 430.0 < 560.0 ? 560.0 : (sh_boss_y + 430.0 > 760.0 ? 760.0 : sh_boss_y + 430.0)
            // 2-D candidate grid: pick the position whose whole PATH is
            // safe, nearest to the aim (fallback: the clearest spot)
            var best_cx = -1.0
            var best_cy = -1.0
            var best_d = 1000000.0
            var best_x = want_x0
            var best_y = want_y0
            var best_cl = -1.0
            var cy2 = 560.0
            while (cy2 <= 761.0) {
                var cx2 = 200.0
                while (cx2 <= 1081.0) {
                    let cl = p_traj2(cx2, cy2, bot_x, bot_y)
                    if (cl >= 34.0) {
                        let d = abs(cx2 - want_x0) + abs(cy2 - want_y0) * 0.5
                        if (d < best_d) { best_d = d; best_cx = cx2; best_cy = cy2 }
                    }
                    if (cl > best_cl) { best_cl = cl; best_x = cx2; best_y = cy2 }
                    cx2 = cx2 + 60.0
                }
                cy2 = cy2 + 110.0
            }
            let clh = p_traj2(bot_x, bot_y, bot_x, bot_y)
            if (clh >= 34.0) {
                let d = abs(bot_x - want_x0) + abs(bot_y - want_y0) * 0.5
                if (d < best_d) { best_d = d; best_cx = bot_x; best_cy = bot_y }
            }
            if (clh > best_cl) { best_cl = clh; best_x = bot_x; best_y = bot_y }
            if (best_cx < 0.0 && sh_pulse_charges > 0) {
                // saturated field: the panic ring clears the bubble
                pulse_now = true
                print("bossbot pulse f={frames}\n")
            }
            tx = best_cx < 0.0 ? best_x : best_cx
            ty = best_cy < 0.0 ? best_y : best_cy
        }
        if (tx < 60.0) { tx = 60.0 }
        if (tx > 1220.0) { tx = 1220.0 }
        // speed-limited cursor: 560 px/s = 9.3 px per 60 fps frame
        var dx = tx - bot_x
        if (dx > 9.3) { dx = 9.3 } elif (dx < -9.3) { dx = -9.3 }
        var dy = ty - bot_y
        if (dy > 9.3) { dy = 9.3 } elif (dy < -9.3) { dy = -9.3 }
        bot_y = bot_y + dy
        bot_x = bot_x + dx
        prev_bx = sh_boss_x
        gm_frame(1.0 / 60.0, bot_x, bot_y, false, pulse_now)
        pulse_now = false
        frames = frames + 1
        if (boss_seen && sh_boss_on == false) {
            killed = true
            break
        }
    }
    st_eq("bossbot beaten", killed ? 1 : 0, 1)
    st_eq("bossbot all phases", seen_p3 ? 1 : 0, 1)
    st_eq("bossbot survived", gs == GameState.gameover ? 0 : 1, 1)
    st_eq("bossbot lives margin", lives >= 2 ? 1 : 0, 1)
    st_eq("bossbot in time", frames < 9000 ? 1 : 0, 1)
    st_eq("bossbot polys", I3.poly_tris() == I3.poly_frames() ? 1 : 0, 1)
    print("bossbot stats: frames={frames} lives={lives} grazes={sh_grazes} score={score}\n")
    // leave a clean slate for anything that runs after
    vs_reset()
    clear(clips)
    gm_init()
    scan_on = false
}

// ---- sound effects (ADDENDUM #11): synthesis sanity + trigger wiring.
// Headless: the dispatch hook is silent here, the counters are exact.
def st_sfx {
    // synthesis: every clip is non-empty, quiet-peak (no clipping),
    // and within its expected duration
    sfx_warm_all()
    var all_ok = 1
    var total_frames = 0
    var names = ["click", "shoot", "hit", "boom", "hurt", "graze",
                 "catch", "miss", "wave", "winfx", "splash", "chime"]
    for (nm in names) {
        var pcm = sfx_pcm(nm)
        total_frames += length(pcm)
        var peak = 0.0
        for (i in range(length(pcm))) {
            let a = pcm[i] < 0.0 ? -pcm[i] : pcm[i]
            if (a > peak) { peak = a }
        }
        if (length(pcm) <= 0 || peak < 0.05 || peak > 1.0) { all_ok = 0 }
    }
    st_eq("sfx synth", all_ok, 1)
    st_eq("sfx synth volume", total_frames > 1000 ? 1 : 0, 1)
    // SIMILAR LOUDNESS (ADDENDUM #12): every clip is normalized to the
    // same RMS target - the spread across the set stays small
    var rmax = 0.0
    var rmin = 100.0
    for (nm in names) {
        var pcm = sfx_pcm(nm)
        var sum2 = 0.0
        for (i in range(length(pcm))) { sum2 += pcm[i] * pcm[i] }
        let rms = sqrt(sum2 / float(length(pcm)))
        if (rms > rmax) { rmax = rms }
        if (rms < rmin) { rmin = rms }
    }
    st_eq("sfx balance", rmax < rmin * 1.6 ? 1 : 0, 1)
    // MUFFLED VARIANT (ADDENDUM #14): the dull copy is the same length,
    // quiet-peak, and synthesizes headless (no device needed)
    var dull_pcm = sfx_pcm_dull("chime")
    st_eq("sfx dull len", length(dull_pcm) == length(sfx_pcm("chime")) ? 1 : 0, 1)
    var dpeak = 0.0
    for (i in range(length(dull_pcm))) {
        let a = dull_pcm[i] < 0.0 ? -dull_pcm[i] : dull_pcm[i]
        if (a > dpeak) { dpeak = a }
    }
    st_eq("sfx dull peak", dpeak > 0.05 && dpeak <= 1.0 ? 1 : 0, 1)
    // FOREST AIR (ADDENDUM #18): the wind loop is deterministic (the
    // noise seed is saved/restored), 4 s at 22050, quiet bed, and the
    // dull variant does not exceed the clear peak
    var wind = sfx_wind_pcm()
    st_eq("sfx wind len", length(wind), 88200)
    var wpeak = 0.0
    for (i in range(length(wind))) {
        let a = wind[i] < 0.0 ? -wind[i] : wind[i]
        if (a > wpeak) { wpeak = a }
    }
    st_eq("sfx wind peak", wpeak > 0.1 && wpeak <= 0.6 ? 1 : 0, 1)
    var wdull = sfx_wind_dull_pcm()
    st_eq("sfx wind dull len", length(wdull), 88200)
    var wdpeak = 0.0
    for (i in range(length(wdull))) {
        let a = wdull[i] < 0.0 ? -wdull[i] : wdull[i]
        if (a > wdpeak) { wdpeak = a }
    }
    st_eq("sfx wind dull peak", wdpeak > 0.05 && wdpeak <= wpeak + 0.01 ? 1 : 0, 1)
    var wagain = sfx_wind_pcm()
    st_eq("sfx wind deterministic", wagain[0] == wind[0] && wagain[44100] == wind[44100] ? 1 : 0, 1)
    // trigger counters: exact increments, deterministic
    var t0 = sfx_total
    sfx_play("shoot")
    st_eq("sfx total", sfx_total - t0, 1)
    st_eq("sfx last", sfx_last == "shoot" ? 1 : 0, 1)
    let c0 = sfx_counts["shoot"]
    sfx_play("shoot")
    st_eq("sfx count", sfx_counts["shoot"] - c0, 1)
    // the flow above already fired the wired effects: the catch play
    // section caught (catch), missed (miss), the bot shot/killed/grazed/
    // was hurt/cleared waves (shoot/hit/boom/graze/hurt/wave >= 1)
    st_eq("sfx flow catch", sfx_counts["catch"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow miss", sfx_counts["miss"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow shoot", sfx_counts["shoot"] > 1 ? 1 : 0, 1)
    st_eq("sfx flow hit", sfx_counts["hit"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow boom", sfx_counts["boom"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow graze", sfx_counts["graze"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow hurt", sfx_counts["hurt"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow wave", sfx_counts["wave"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow winfx", sfx_counts["winfx"] > 0 ? 1 : 0, 1)
    st_eq("sfx flow click", sfx_counts["click"] > 0 ? 1 : 0, 1)
    // the physical voice passport (ADDENDUM #13): every clip carries a
    // source SPL and a brightness; the loud ones can echo
    st_eq("sfx db splash", sfx_db_of("splash") >= 100.0 ? 1 : 0, 1)
    st_eq("sfx db chime", sfx_db_of("chime") == 110.0 ? 1 : 0, 1)
    st_eq("sfx db quiet", sfx_db_of("miss") < 100.0 ? 1 : 0, 1)
    st_eq("sfx bright order", sfx_bright_of("chime") > sfx_bright_of("splash") ? 1 : 0, 1)
}

def st_cube_at(var vwc, hwc : array<int>; cw, cx, cy : int) {
    vwc[cx + cy * (cw + 1)] = 1
    vwc[cx + 1 + cy * (cw + 1)] = 1
    hwc[cx + cy * cw] = 1
    hwc[cx + (cy + 1) * cw] = 1
}

def st_space3d {
    // 3D FRACTAL ACOUSTICS (ADDENDUM #25): a real Menger sponge and a
    // volumetric tracer (3D LOS + 3D edge diffraction + top-2).
    sp3_reset()
    sp3_menger1(0.0, 0.0, 0.0, 3.0)
    st_eq("sp3 menger l1", sp3_count(), 20)
    sp3_reset()
    sp3_menger2(0.0, 0.0, 0.0, 3.0)
    st_eq("sp3 menger l2", sp3_count(), 400)
    sp3_reset()
    sp3_menger3(0.0, 0.0, 0.0, 3.0)
    st_eq("sp3 menger l3", sp3_count(), 8000)
    sp3_reset()
    sp3_menger1(0.0, 0.0, 0.0, 3.0)
    // central cross channels are empty; a cube row is solid
    st_eq("sp3 chan z", sp3_los(1.5, 1.5, -1.0, 1.5, 1.5, 4.0) ? 1 : 0, 1)
    st_eq("sp3 chan x", sp3_los(-1.0, 1.5, 1.5, 4.0, 1.5, 1.5) ? 1 : 0, 1)
    st_eq("sp3 solid row", sp3_los(-1.0, 0.5, 0.5, 4.0, 0.5, 0.5) ? 1 : 0, 0)
    // deep shadow: transmission only, 3D symmetry + reciprocity
    let f1 = sp3_field(82.0, 0.45, 0.5, -2.0, 0.5, 0.5, 5.0, 0.5)
    let f2 = sp3_field(82.0, 0.45, -2.0, 0.5, 0.5, 5.0, 0.5, 0.5)
    let f3 = sp3_field(82.0, 0.45, 0.5, -2.0, 2.5, 0.5, 5.0, 2.5)
    let f4 = sp3_field(82.0, 0.45, 0.5, 5.0, 0.5, 0.5, -2.0, 0.5)
    st_eq("sp3 shadow", f1.occluded == 1 && f1.nbox == 3 && f1.npaths == 0 && f1.direct_db > 40.0 && f1.direct_db < 50.0 ? 1 : 0, 1)
    st_eq("sp3 sym xy", (f1.direct_db - f2.direct_db) * (f1.direct_db - f2.direct_db) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp3 sym z", (f1.direct_db - f3.direct_db) * (f1.direct_db - f3.direct_db) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp3 recip", (f1.direct_db - f4.direct_db) * (f1.direct_db - f4.direct_db) < 1.0e-8 ? 1 : 0, 1)
    // over the top: the direct is blocked by the top cubes, but the
    // top edge re-radiates a real 3D diffracted path (z = 3)
    let f5 = sp3_field(82.0, 0.45, 0.5, -2.0, 3.2, 0.5, 5.0, 2.5)
    st_eq("sp3 over top", f5.nbox == 3 && f5.npaths >= 1 && (f5.p1z - 3.0) * (f5.p1z - 3.0) < 1.0e-6 && f5.direct_db > 50.0 ? 1 : 0, 1)
    let f6 = sp3_field(82.0, 0.45, -2.0, 0.5, 3.2, 5.0, 0.5, 2.5)
    st_eq("sp3 over top2", f6.npaths == 2 && f6.p1z > 2.9 && f6.direct_db > 50.0 ? 1 : 0, 1)
    // diagonal: two distinct edge arrivals, both audible
    let f7 = sp3_field(82.0, 0.45, 0.5, -2.0, 0.5, 5.0, 5.0, 0.5)
    st_eq("sp3 diag", f7.npaths == 2 && f7.p1db > 45.0 && f7.p2db > 45.0 ? 1 : 0, 1)
    st_eq("sp3 diag distinct", (f7.p1x - f7.p2x) * (f7.p1x - f7.p2x) + (f7.p1y - f7.p2y) * (f7.p1y - f7.p2y) + (f7.p1z - f7.p2z) * (f7.p1z - f7.p2z) > 1.0e-6 ? 1 : 0, 1)
    // open control: nothing crossed, no edge paths, full level
    sp3_reset()
    let f8 = sp3_field(82.0, 0.45, 0.5, -2.0, 0.5, 0.5, 5.0, 0.5)
    st_eq("sp3 open", f8.nbox == 0 && f8.npaths == 0 && f8.direct_db > 64.0 ? 1 : 0, 1)
    // level 2 (400 cubes): the recursion OPENS the row that was solid
    // in level 1 (sub-sponge central channels) and the top edges still
    // re-radiate - the fractal is not a scaled copy
    sp3_reset()
    sp3_menger2(0.0, 0.0, 0.0, 3.0)
    let g1 = sp3_field(82.0, 0.45, 0.5, -2.0, 3.2, 0.5, 5.0, 2.5)
    st_eq("sp3 l2 over", g1.nbox == 6 && g1.npaths == 2 && g1.p1z > 2.9 && g1.direct_db > 55.0 ? 1 : 0, 1)
    let g2 = sp3_field(82.0, 0.45, 0.5, -2.0, 0.5, 0.5, 5.0, 0.5)
    st_eq("sp3 l2 chan", g2.nbox == 0 && g2.npaths == 0 ? 1 : 0, 1)
    sp3_reset()
}

def st_space {
    // unit: DDA cast in a sealed 2x2 box (all grid lines walled)
    sp_reset()
    var vw : array<int>
    var hw : array<int>
    resize(vw, 3 * 2)
    resize(hw, 2 * 3)
    for (i in range(length(vw))) { vw[i] = 1 }
    for (i in range(length(hw))) { hw[i] = 1 }
    sp_set_world(2, 2, vw, hw)
    let h = sp_cast(1.0, 1.0, 1.0, 0.0)
    st_eq("sp cast dist", h.t > 0.99 && h.t < 1.01 ? 1 : 0, 1)
    st_eq("sp cast point", int(h.hx * 1000.0), 2000)
    st_eq("sp cast axis", h.axis, 0)
    st_eq("sp los clear", sp_los(0.2, 0.2, 0.8, 0.8) ? 1 : 0, 1)
    st_eq("sp los blocked", sp_los(0.5, 0.5, 0.5, 1.5) ? 0 : 1, 1)
    // integration: a 3x1 corridor (open inside, sealed at both ends) -
    // the chime (110 dB) echoes with multiple bounces at real-sound delays
    sp_reset()
    resize(vw, 4 * 1)
    resize(hw, 3 * 2)
    for (i in range(length(vw))) { vw[i] = 1 }
    for (i in range(length(hw))) { hw[i] = 1 }
    vw[1] = 0
    vw[2] = 0
    sp_set_world(3, 1, vw, hw)
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(0.5, 0.5, 0.6))
    st_eq("sp event counted", sp_events, 1)
    st_eq("sp echoes planned", sp_echoes >= 2 ? 1 : 0, 1)
    var mb = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] >= 2) { mb = 1 }
    }
    st_eq("sp multi bounce", mb, 1)
    st_eq("sp echo delayed", sp_q_frame[0] > 100 ? 1 : 0, 1)
    st_eq("sp echo gain", sp_q_gain[0] > 0.0 && sp_q_gain[0] <= 1.0 ? 1 : 0, 1)
    st_eq("sp echo in world", sp_q_x[0] >= 0.0 && sp_q_x[0] <= 3.0 ? 1 : 0, 1)
    st_eq("sp echo bands", sp_q_lfg[0] > 0.0 && sp_q_hfg[0] > 0.0 ? 1 : 0, 1)
    st_eq("sp echo dull flag", sp_q_dull[0] == 0 || sp_q_dull[0] == 1 ? 1 : 0, 1)
    // the direct-sound plan (ADDENDUM #14): the straight shot runs down
    // the OPEN corridor -> clear, not occluded, not dull
    st_eq("sp direct occluded", sp_direct_occluded, 0)
    st_eq("sp direct dull", sp_direct_dull, 0)
    st_eq("sp direct gains", sp_direct_lfg > 0.0 && sp_direct_hfg > 0.0 ? 1 : 0, 1)
    // release: a big tick moves the whole queue into the due flats
    let nq = length(sp_q_frame)
    sp_tick(100000)
    st_eq("sp tick releases", length(sp_d_frame), nq)
    // determinism: the same scenario -> the same schedule
    sp_reset()
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(0.5, 0.5, 0.6))
    st_eq("sp deterministic n", length(sp_q_frame), nq)
    let f0 = sp_q_frame[0]
    let g0 = sp_q_gain[0]
    let b0 = sp_q_bounces[0]
    sp_reset()
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(0.5, 0.5, 0.6))
    st_eq("sp deterministic f0", sp_q_frame[0], f0)
    st_eq("sp deterministic g0", sp_q_gain[0] == g0 ? 1 : 0, 1)
    st_eq("sp deterministic b0", sp_q_bounces[0], b0)
    // physics (two-band, ADDENDUM #14): dark timbres lose the high band
    // to foliage faster; bright timbres keep their highs; highs die in
    // the air faster than the rumble; occlusion caps at two lines
    st_eq("sp dark hedge hf", sp_hedge_hf_db(0.15) > sp_hedge_lf_db(0.15) ? 1 : 0, 1)
    st_eq("sp bright hedge hf", sp_hedge_hf_db(0.95) < sp_hedge_hf_db(0.15) ? 1 : 0, 1)
    st_eq("sp bright air hf", sp_air_hf_db(0.95, 30.0) > sp_air_lf_db(30.0) ? 1 : 0, 1)
    // ISO 9613-1 atmosphere: realistic dB/km, humidity physics, and a
    // brightness-dependent high band
    st_eq("sp air iso lf", sp_air_lf_db(1000.0) > 1.0 && sp_air_lf_db(1000.0) < 3.0 ? 1 : 0, 1)
    st_eq("sp air iso hf", sp_air_hf_db(0.45, 1000.0) > 10.0 && sp_air_hf_db(0.45, 1000.0) < 30.0 ? 1 : 0, 1)
    st_eq("sp air bright", sp_air_hf_db(0.95, 1000.0) > sp_air_hf_db(0.45, 1000.0) ? 1 : 0, 1)
    sp_set_atmosphere(20.0, 20.0)
    let air_dry_hf = sp_air_hf_db(0.95, 1000.0)
    let air_dry_lf = sp_air_lf_db(1000.0)
    sp_set_atmosphere(20.0, 50.0)
    let air_wet_hf = sp_air_hf_db(0.95, 1000.0)
    let air_wet_lf = sp_air_lf_db(1000.0)
    st_eq("sp air dry hf", air_dry_hf > air_wet_hf ? 1 : 0, 1)
    st_eq("sp air dry lf", air_dry_lf < air_wet_lf ? 1 : 0, 1)
    st_eq("sp occl cap", sp_occlude_db(5) == sp_occlude_db(2) ? 1 : 0, 1)
    st_eq("sp occl one", sp_occlude_db(1) == 9.0 ? 1 : 0, 1)
    // the 100 dB threshold: a quiet clip never traces at all
    sp_reset()
    sp_begin_frame(100)
    sp_event("miss", float3(0.5, 0.5, 0.6))
    st_eq("sp quiet skip", sp_skipped_quiet, 1)
    st_eq("sp quiet no echo", sp_echoes, 0)
    sp_reset()

    // ---- REALISM BATTERY (ADDENDUM #15): every check measures a law of
    // physics on hand-built geometry with hand-computed expectations
    // 1) inverse spreading: an 82 dB source at 1 m reads ~82 dB SPL and
    //    every doubling of the distance costs ~6 dB
    var vw5 : array<int>
    var hw5 : array<int>
    resize(vw5, 30)
    resize(hw5, 30)
    for (i in range(30)) { vw5[i] = 0 }
    for (i in range(30)) { hw5[i] = 0 }
    for (y in range(5)) { vw5[y * 6] = 1 }
    for (y in range(5)) { vw5[5 + y * 6] = 1 }
    for (x in range(5)) { hw5[x] = 1 }
    for (x in range(5)) { hw5[x + 25] = 1 }
    sp_set_world(5, 5, vw5, hw5)
    sp_set_listener(0.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("miss", float3(1.5, 0.5, 0.6))
    let db1 = sp_direct_db
    st_eq("sp real direct gain", sp_direct_gain > 0.8 && sp_direct_gain < 0.95 ? 1 : 0, 1)
    sp_event("miss", float3(2.5, 0.5, 0.6))
    let db2 = sp_direct_db
    sp_event("miss", float3(4.5, 0.5, 0.6))
    let db4 = sp_direct_db
    st_eq("sp real spread abs", db1 > 81.0 && db1 < 83.0 ? 1 : 0, 1)
    st_eq("sp real ruler x2", (db1 - db2) > 5.4 && (db1 - db2) < 6.6 ? 1 : 0, 1)
    st_eq("sp real ruler x4", (db2 - db4) > 5.4 && (db2 - db4) < 6.6 ? 1 : 0, 1)
    st_eq("sp real open path", sp_direct_occluded, 0)
    // 2) occlusion: one hedge line costs ~9 dB and dulls the timbre,
    //    two cost ~18, three are capped at two
    for (y in range(5)) { vw5[2 + y * 6] = y == 1 ? 1 : 0 }
    sp_set_world(5, 5, vw5, hw5)
    sp_set_listener(1.5, 1.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 1.5, 0.6))
    let occ1_db = sp_direct_db
    let occ1_o = sp_direct_occluded
    let occ1_d = sp_direct_dull
    let occ1_gap = 20.0 * log10(sp_direct_hfg / sp_direct_lfg)
    sp_event("miss", float3(1.5, 2.5, 0.6))
    let free1_db = sp_direct_db
    let free1_gap = 20.0 * log10(sp_direct_hfg / sp_direct_lfg)
    vw5[3 + 6] = 1
    sp_set_world(5, 5, vw5, hw5)
    sp_event("miss", float3(3.5, 1.5, 0.6))
    let occ2_db = sp_direct_db
    sp_event("miss", float3(1.5, 3.5, 0.6))
    let free2_db = sp_direct_db
    vw5[4 + 6] = 1
    sp_set_world(5, 5, vw5, hw5)
    sp_event("miss", float3(4.5, 1.5, 0.6))
    let occ3_db = sp_direct_db
    sp_event("miss", float3(1.5, 4.5, 0.6))
    let free3_db = sp_direct_db
    st_eq("sp real occl flag", occ1_o == 1 && occ1_d == 1 ? 1 : 0, 1)
    st_eq("sp real occl one", (free1_db - occ1_db) > 8.6 && (free1_db - occ1_db) < 10.4 ? 1 : 0, 1)
    // foliage passes highs WORSE: the HF/LF gap shrinks behind a hedge
    st_eq("sp real occl hf", free1_gap - occ1_gap > 1.0 ? 1 : 0, 1)
    st_eq("sp real occl two", (free2_db - occ2_db) > 17.3 && (free2_db - occ2_db) < 20.8 ? 1 : 0, 1)
    // three lines cost the same as two: the cap (same-distance controls)
    st_eq("sp real occl cap", ((free3_db - occ3_db) - (free2_db - occ2_db)) > -0.3 && ((free3_db - occ3_db) - (free2_db - occ2_db)) < 0.3 ? 1 : 0, 1)
    // EDGE DIFFRACTION (ADDENDUM #20): a single-segment wall crossed
    // right at its free end bends the sound around - the clear->occluded
    // step is ~5-6 dB (not the 9.7 dB transmission step), BOTH direct
    // arrivals are queued (transmitted + diffracted), and the diffracted
    // one carries more lows than highs
    sp_reset()
    var vwd : array<int>
    var hwd : array<int>
    resize(vwd, 30)
    resize(hwd, 30)
    for (i in range(30)) { vwd[i] = 0 }
    for (i in range(30)) { hwd[i] = 0 }
    for (y in range(5)) { vwd[y * 6] = 1 }
    for (y in range(5)) { vwd[5 + y * 6] = 1 }
    for (x in range(5)) { hwd[x] = 1 }
    for (x in range(5)) { hwd[x + 25] = 1 }
    for (y in range(5)) { vwd[2 + y * 6] = y == 1 ? 1 : 0 }
    sp_set_world(5, 5, vwd, hwd)
    sp_set_listener(1.5, 1.05, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 1.05, 0.6))
    let dfr_db = sp_direct_db
    var dfr_b0 = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) { dfr_b0 = dfr_b0 + 1 }
    }
    let dfr_l = sp_q_lfg[1]
    let dfr_h = sp_q_hfg[1]
    // the diffracted wave re-radiates FROM THE EDGE: the second direct
    // entry carries the corner position (x=2, y=1 in this setup)
    let dfr_x = sp_q_x[1]
    let dfr_y = sp_q_y[1]
    // the second distinct path (the crest over the wall segment: the
    // far corner path is longer than the 1.3 m crest detour here)
    let dfr_x2 = sp_q_x[2]
    let dfr_y2 = sp_q_y[2]
    let dfr_z2 = sp_q_z[2]
    // the clear control runs at the SAME distance through the open row
    // (y=2.05 crosses x=2 through the unwalled segment (2,2))
    sp_reset()
    sp_set_world(5, 5, vwd, hwd)
    sp_set_listener(1.5, 2.05, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 2.05, 0.6))
    let clr_db = sp_direct_db
    st_eq("sp real diff smooth", (clr_db - dfr_db) > 3.0 && (clr_db - dfr_db) < 8.0 ? 1 : 0, 1)
    // both free ends of the wall re-radiate: transmitted + TWO
    // diffracted arrivals (ADDENDUM #23)
    st_eq("sp real diff two", dfr_b0, 3)
    // the second path is the CREST over the wall at SP_HEDGE_H
    st_eq("sp real diff edge2", (dfr_x2 - 2.0) * (dfr_x2 - 2.0) + (dfr_y2 - 1.05) * (dfr_y2 - 1.05) + (dfr_z2 - SP_HEDGE_H) * (dfr_z2 - SP_HEDGE_H) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp real diff lows", dfr_l > dfr_h ? 1 : 0, 1)
    st_eq("sp real diff edge", (dfr_x - 2.0) * (dfr_x - 2.0) + (dfr_y - 1.0) * (dfr_y - 1.0) < 1.0e-8 ? 1 : 0, 1)
    // OVER-THE-TOP DIFFRACTION (ADDENDUM #22): a wall with NO free ends
    // still lets a second direct arrival in - over the crest: it sits
    // on the wall line at SP_HEDGE_H and is bass-heavy; through-foliage
    // transmission stays louder at this short range
    sp_reset()
    for (y in range(5)) { vwd[2 + y * 6] = 1 }
    sp_set_world(5, 5, vwd, hwd)
    sp_set_listener(1.5, 2.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 2.5, 0.6))
    var top_b0 = 0
    var top_i = -1
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            top_b0 = top_b0 + 1
            if (top_b0 == 2) { top_i = i }
        }
    }
    st_eq("sp real diff top", top_b0, 2)
    st_eq("sp real diff top z", top_i >= 0 && (sp_q_z[top_i] - SP_HEDGE_H) * (sp_q_z[top_i] - SP_HEDGE_H) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp real diff top pos", top_i >= 0 && (sp_q_x[top_i] - 2.0) * (sp_q_x[top_i] - 2.0) + (sp_q_y[top_i] - 2.5) * (sp_q_y[top_i] - 2.5) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp real diff top lows", top_i >= 0 && sp_q_lfg[top_i] > sp_q_hfg[top_i] ? 1 : 0, 1)
    st_eq("sp real diff top under", top_i >= 0 && sp_q_gain[top_i] < sp_direct_gain ? 1 : 0, 1)
    // PINNA FRONT-BACK CUE (ADDENDUM #22): highs are shadowed behind
    // the head - 0 dB ahead/side, up to 2.5 dB at 180 deg; the rear HF
    // loss lowers the level and (stacked on air) trips the dull flag
    st_eq("sp real pinna fn", int(sp_pinna_hf_db(-1.0) * 100.0 + 0.5), 250)
    st_eq("sp real pinna fn0", int(sp_pinna_hf_db(1.0) * 100.0 + 0.5) + int(sp_pinna_hf_db(0.0) * 100.0 + 0.5), 0)
    sp_reset()
    for (y in range(5)) { vwd[2 + y * 6] = 0 }
    sp_set_world(5, 5, vwd, hwd)
    sp_set_listener(1.5, 2.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("chime", float3(2.5, 2.5, 1.0))
    let pin_f_hf = sp_direct_hfg
    let pin_f_db = sp_direct_db
    let pin_f_dull = sp_direct_dull
    sp_event("chime", float3(0.5, 2.5, 1.0))
    let pin_r_hf = sp_direct_hfg
    let pin_r_db = sp_direct_db
    let pin_r_dull = sp_direct_dull
    let pin_gap = 20.0 * log10(pin_f_hf / pin_r_hf)
    st_eq("sp real pinna rear", pin_gap > 2.3 && pin_gap < 2.7 ? 1 : 0, 1)
    st_eq("sp real pinna rear db", pin_f_db - pin_r_db > 0.5 ? 1 : 0, 1)
    st_eq("sp real pinna near", pin_f_dull == 0 && pin_r_dull == 0 ? 1 : 0, 1)
    sp_event("chime", float3(1.5, 3.5, 1.0))
    let pin_s_hf = sp_direct_hfg
    st_eq("sp real pinna side", (pin_s_hf - pin_f_hf) * (pin_s_hf - pin_f_hf) < 1.0e-8 ? 1 : 0, 1)
    // at 40 m the ISO air HF deficit stacks on the pinna shadow: the
    // rear chime trips the dull flag while the front one stays clear
    var vwl : array<int>
    var hwl : array<int>
    resize(vwl, 84 * 5)
    resize(hwl, 83 * 6)
    for (i in range(length(vwl))) { vwl[i] = 0 }
    for (i in range(length(hwl))) { hwl[i] = 0 }
    for (y in range(5)) { vwl[y * 84] = 1 }
    for (y in range(5)) { vwl[83 + y * 84] = 1 }
    for (x in range(83)) { hwl[x] = 1 }
    for (x in range(83)) { hwl[x + 83 * 5] = 1 }
    sp_set_world(83, 5, vwl, hwl)
    sp_set_listener(41.5, 2.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("chime", float3(81.5, 2.5, 1.0))
    let pin_ff_dull = sp_direct_dull
    sp_event("chime", float3(1.5, 2.5, 1.0))
    let pin_fr_dull = sp_direct_dull
    st_eq("sp real pinna dull", pin_ff_dull == 0 && pin_fr_dull == 1 ? 1 : 0, 1)
    // CUBIC BREAKWATER (ADDENDUM #23): a 2x2 m wall cube in an open
    // field - trace how sound rounds it: no leaks through the cube,
    // mirror-symmetric shadow, corner + crest arrivals, a front-face
    // echo for loud sources only, and a bounded sweep into the shadow
    var vwq : array<int>
    var hwq : array<int>
    resize(vwq, 12 * 11)
    resize(hwq, 11 * 12)
    for (i in range(length(vwq))) { vwq[i] = 0 }
    for (i in range(length(hwq))) { hwq[i] = 0 }
    vwq[4 + 4 * 12] = 1
    vwq[4 + 5 * 12] = 1
    vwq[6 + 4 * 12] = 1
    vwq[6 + 5 * 12] = 1
    hwq[4 + 4 * 11] = 1
    hwq[5 + 4 * 11] = 1
    hwq[4 + 6 * 11] = 1
    hwq[5 + 6 * 11] = 1
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(8.5, 5.0, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.0, 1.0))
    let cb_db = sp_direct_db
    var cb_n0 = 0
    var cb_x0 = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            cb_n0 = cb_n0 + 1
            cb_x0 = sp_q_x[i]
        }
    }
    st_eq("sp real cube shadow", cb_db > 40.0 && cb_db < 50.0 ? 1 : 0, 1)
    st_eq("sp real cube occl", sp_direct_occluded, 1)
    // no phantom edge path through the solid cube: the shadow has only
    // the transmitted direct (position = the source)
    st_eq("sp real cube noleak", cb_n0 == 1 && (cb_x0 - 2.5) * (cb_x0 - 2.5) < 1.0e-8 ? 1 : 0, 1)
    // mirror-symmetric listeners: identical level AND identical arrivals
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(8.5, 3.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.0, 1.0))
    let cb_c_db = sp_direct_db
    var cb_c_n0 = 0
    var cb_c_ey = 0.0
    var cb_c_es = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            cb_c_n0 = cb_c_n0 + 1
            cb_c_es = cb_c_es + sp_q_gain[i] * sp_q_gain[i]
            cb_c_ey = sp_q_y[i]
        }
    }
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(8.5, 6.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.0, 1.0))
    let cb_d_db = sp_direct_db
    var cb_d_n0 = 0
    var cb_d_ey = 0.0
    var cb_d_es = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            cb_d_n0 = cb_d_n0 + 1
            cb_d_es = cb_d_es + sp_q_gain[i] * sp_q_gain[i]
            cb_d_ey = sp_q_y[i]
        }
    }
    st_eq("sp real cube mirror", (cb_c_db - cb_d_db) * (cb_c_db - cb_d_db) < 1.0e-8 ? 1 : 0, 1)
    st_eq("sp real cube mirror n", cb_c_n0 == 2 && cb_d_n0 == 2 ? 1 : 0, 1)
    st_eq("sp real cube mirror e", (cb_c_es - cb_d_es) * (cb_c_es - cb_d_es) < 1.0e-12 ? 1 : 0, 1)
    st_eq("sp real cube mirror y", (cb_c_ey - 4.0) * (cb_c_ey - 4.0) < 1.0e-8 && (cb_d_ey - 6.0) * (cb_d_ey - 6.0) < 1.0e-8 ? 1 : 0, 1)
    // diagonal zone: transmitted + corner + crest (3 arrivals)
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(6.5, 3.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.0, 1.0))
    var cb_dg_n0 = 0
    var cb_dg_zc = 0.0
    var cb_dg_zt = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            cb_dg_n0 = cb_dg_n0 + 1
            if (sp_q_z[i] > 1.2) { cb_dg_zt = sp_q_z[i] }
            else { cb_dg_zc = sp_q_z[i] }
        }
    }
    st_eq("sp real cube diag", cb_dg_n0 == 3 && (cb_dg_zc - 1.0) * (cb_dg_zc - 1.0) < 1.0e-8 && (cb_dg_zt - SP_HEDGE_H) * (cb_dg_zt - SP_HEDGE_H) < 1.0e-8 ? 1 : 0, 1)
    // front face: clear direct, and a wall echo only for loud sources
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(3.5, 5.0, 0.55, 0.0, 1.0 / 60.0)
    sp_event("chime", float3(2.5, 5.0, 1.0))
    var cb_f_n1 = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 1) { cb_f_n1 = cb_f_n1 + 1 }
    }
    st_eq("sp real cube front", sp_direct_occluded == 0 && cb_f_n1 == 1 ? 1 : 0, 1)
    sp_reset()
    sp_set_world(11, 11, vwq, hwq)
    sp_set_listener(3.5, 5.0, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.0, 1.0))
    var cb_fm_n1 = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 1) { cb_fm_n1 = cb_fm_n1 + 1 }
    }
    st_eq("sp real cube quiet", sp_direct_occluded == 0 && cb_fm_n1 == 0 ? 1 : 0, 1)
    // FRACTAL BREAKWATER (ADDENDUM #24): the same cube replicated into
    // a 3x3 lattice (level 1, center missing) - the central shadow is
    // as deep as a solid block (transmission cap), while the edge
    // zones are far more transparent (many cube corners re-radiate)
    // and the inter-cube channel is OPEN
    var vwf : array<int>
    var hwf : array<int>
    resize(vwf, 16 * 15)
    resize(hwf, 15 * 16)
    for (i in range(length(vwf))) { vwf[i] = 0 }
    for (i in range(length(hwf))) { hwf[i] = 0 }
    for (gy in range(3)) {
        for (gx in range(3)) {
            if (gx != 1 || gy != 1) {
                st_cube_at(vwf, hwf, 15, 4 + gx * 2, 4 + gy * 2)
            }
        }
    }
    // central shadow: transmission-capped, no phantom path
    sp_reset()
    sp_set_world(15, 15, vwf, hwf)
    sp_set_listener(11.5, 6.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 6.5, 1.0))
    let fr_db = sp_direct_db
    var fr_n0 = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) { fr_n0 = fr_n0 + 1 }
    }
    st_eq("sp real frac shadow", fr_db > 38.0 && fr_db < 48.0 && fr_n0 == 1 && sp_direct_occluded == 1 ? 1 : 0, 1)
    // mirror pair: equal, and much more transparent than the center
    sp_reset()
    sp_set_world(15, 15, vwf, hwf)
    sp_set_listener(11.5, 5.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 6.5, 1.0))
    let fr_a_db = sp_direct_db
    var fr_a_n0 = 0
    var fr_a_ey = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            fr_a_n0 = fr_a_n0 + 1
            fr_a_ey = sp_q_y[i]
        }
    }
    sp_reset()
    sp_set_world(15, 15, vwf, hwf)
    sp_set_listener(11.5, 7.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 6.5, 1.0))
    let fr_b_db = sp_direct_db
    var fr_b_n0 = 0
    var fr_b_ey = 0.0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) {
            fr_b_n0 = fr_b_n0 + 1
            fr_b_ey = sp_q_y[i]
        }
    }
    st_eq("sp real frac mirror", (fr_a_db - fr_b_db) * (fr_a_db - fr_b_db) < 1.0e-8 && fr_a_n0 == 2 && fr_b_n0 == 2 ? 1 : 0, 1)
    st_eq("sp real frac edge", fr_a_db > fr_db + 5.0 && (fr_a_ey - 6.0) * (fr_a_ey - 6.0) < 1.0e-8 && (fr_b_ey - 7.0) * (fr_b_ey - 7.0) < 1.0e-8 ? 1 : 0, 1)
    // the inter-cube channel is open
    sp_reset()
    sp_set_world(15, 15, vwf, hwf)
    sp_set_listener(11.5, 5.5, 0.55, 0.0, 1.0 / 60.0)
    sp_event("miss", float3(2.5, 5.5, 1.0))
    st_eq("sp real frac gap", sp_direct_occluded == 0 && sp_direct_db > 60.0 ? 1 : 0, 1)
    // 3) echo delay is real 343 m/s rounded to frames: every corridor
    //    path is under 6 m, so nothing arrives later than ~1 frame, and
    //    the tail quiets down with every bounce
    var vw3 : array<int>
    var hw3 : array<int>
    resize(vw3, 4)
    resize(hw3, 6)
    for (i in range(4)) { vw3[i] = 1 }
    for (i in range(6)) { hw3[i] = 1 }
    vw3[1] = 0
    vw3[2] = 0
    sp_reset()
    sp_set_world(3, 1, vw3, hw3)
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(0.5, 0.5, 0.6))
    var mind = 1000
    var maxg = 0.0
    var maxg1 = 0.0
    var maxg2 = 0.0
    var maxg3 = 0.0
    var ndiff = 0
    var maxg_diff = 0.0
    for (i in range(length(sp_q_frame))) {
        var dfd = sp_q_frame[i] - 100
        if (dfd < mind) { mind = dfd }
        if (sp_q_gain[i] > maxg) { maxg = sp_q_gain[i] }
        let nb2 = sp_q_bounces[i]
        if (nb2 >= 5) {
            ndiff = ndiff + 1
            if (sp_q_gain[i] > maxg_diff) { maxg_diff = sp_q_gain[i] }
        } elif (nb2 == 1 && sp_q_gain[i] > maxg1) { maxg1 = sp_q_gain[i] }
        elif (nb2 == 2 && sp_q_gain[i] > maxg2) { maxg2 = sp_q_gain[i] }
        elif (nb2 == 3 && sp_q_gain[i] > maxg3) { maxg3 = sp_q_gain[i] }
    }
    st_eq("sp real slot0 strongest", sp_q_gain[0] == maxg ? 1 : 0, 1)
    st_eq("sp real delay min", mind, 1)
    // the DIRECT sound travels too (ADDENDUM #17): the direct entry
    // (bounces = 0) sits ahead of its echoes and arrives after exactly
    // the propagation delay (2.13 m -> 1 frame)
    var direct_idx = -1
    var echo_idx = -1
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0 && direct_idx < 0) { direct_idx = i }
        if (sp_q_bounces[i] > 0 && echo_idx < 0) { echo_idx = i }
    }
    st_eq("sp real direct first", direct_idx >= 0 && direct_idx < echo_idx ? 1 : 0, 1)
    st_eq("sp real travel", sp_q_frame[direct_idx] - 100, 1)
    st_eq("sp real tail depth", maxg2 > 0.0 && maxg3 > 0.0 ? 1 : 0, 1)
    st_eq("sp real tail order", maxg1 > maxg2 && maxg2 > maxg3 ? 1 : 0, 1)
    // GLOSSY SPECULAR LOBE (the audit loop, round 2): 0 dB on the mirror
    // direction, steep off-axis drop, capped; the mirror-direction echo
    // of the corridor end wall survives at full strength
    st_eq("sp real lobe mirror", int(sp_spec_lobe_db(1.0) * 100.0 + 0.5), 0)
    st_eq("sp real lobe offaxis", sp_spec_lobe_db(0.5) > 30.0 ? 1 : 0, 1)
    st_eq("sp real lobe cap", int(sp_spec_lobe_db(1.0e-5) + 0.5), 40)
    st_eq("sp real lobe mirror lives", maxg1 > 0.0 ? 1 : 0, 1)
    // the diffuse returns exist, sit below the direct peak, and carry
    // the scattered energy the hedges took away (energy conservation)
    st_eq("sp real diffuse exists", ndiff >= 1 ? 1 : 0, 1)
    st_eq("sp real diffuse below", maxg_diff < sp_direct_gain ? 1 : 0, 1)
    st_eq("sp real diffuse norm", SP_DIFFUSE_NORM == float(SP_RAYS) ? 1 : 0, 1)
    // RELEASE ROBUSTNESS: a later event's direct sound must not wait for
    // an earlier event's far echo (the old single-cursor tick stalled)
    sp_reset()
    var vw32b : array<int>
    var hw32b : array<int>
    resize(vw32b, 33 * 32)
    resize(hw32b, 32 * 33)
    for (i in range(length(vw32b))) { vw32b[i] = 0 }
    for (i in range(length(hw32b))) { hw32b[i] = 0 }
    for (y in range(32)) { vw32b[y * 33] = 1 }
    for (y in range(32)) { vw32b[32 + y * 33] = 1 }
    for (x in range(32)) { hw32b[x] = 1 }
    for (x in range(32)) { hw32b[x + 1024] = 1 }
    sp_set_world(32, 32, vw32b, hw32b)
    sp_set_listener(1.5, 16.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("boom", float3(1.5, 16.5, 0.6))   // echoes land up to ~24 frames later
    sp_begin_frame(101)
    sp_event("miss", float3(3.5, 16.5, 0.6))   // quiet: direct only, lands at 102
    sp_tick(102)
    var got_miss = 0
    for (i in range(length(sp_d_frame))) {
        if (sp_d_name[i] == "miss") { got_miss = 1 }
    }
    st_eq("sp release no stall", got_miss, 1)
    sp_reset()
    st_eq("sp real conserve lf", int((sp_hedge_kept_lf(0.3) + sp_hedge_sc_lf(0.3)) * 1000.0 + 0.5), 1000)
    st_eq("sp real conserve hf", int((sp_hedge_kept_hf(0.7) + sp_hedge_sc_hf(0.7)) * 1000.0 + 0.5), 1000)
    // 4) timbre physics: bright echoes keep their highs (the band ratio
    //    stays near or above unity), dark echoes turn bassy
    sp_reset()
    sp_set_world(3, 1, vw3, hw3)
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(0.5, 0.5, 0.6))
    let rc = sp_q_hfg[0] / sp_q_lfg[0]
    sp_reset()
    sp_set_world(3, 1, vw3, hw3)
    sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("boom", float3(0.5, 0.5, 0.6))
    let rb = sp_q_hfg[0] / sp_q_lfg[0]
    st_eq("sp real bright highs", rc > rb ? 1 : 0, 1)
    // 5) the high band dies with distance (air): a bright source 30 m
    //    away is far duller than the same source 2 m away
    sp_reset()
    var vw32 : array<int>
    var hw32 : array<int>
    resize(vw32, 33 * 32)
    resize(hw32, 32 * 33)
    for (i in range(length(vw32))) { vw32[i] = 0 }
    for (i in range(length(hw32))) { hw32[i] = 0 }
    for (y in range(32)) { vw32[y * 33] = 1 }
    for (y in range(32)) { vw32[32 + y * 33] = 1 }
    for (x in range(32)) { hw32[x] = 1 }
    for (x in range(32)) { hw32[x + 1024] = 1 }
    sp_set_world(32, 32, vw32, hw32)
    sp_set_listener(1.5, 16.5, 0.55, 0.0, 1.0 / 60.0)
    sp_begin_frame(100)
    sp_event("chime", float3(3.5, 16.5, 0.6))
    let gap2 = 20.0 * log10(sp_direct_hfg / sp_direct_lfg)
    sp_event("chime", float3(31.5, 16.5, 0.6))
    let gap30 = 20.0 * log10(sp_direct_hfg / sp_direct_lfg)
    st_eq("sp real hf dies", gap30 < gap2 - 1.5 ? 1 : 0, 1)
    // 8) local openness (ADDENDUM #16): a sealed box is tight, an open
    //    field is open, a mid field is mid
    st_eq("sp real env open", sp_openness(3.5, 16.5), 0)
    sp_reset()
    var vwb : array<int>
    var hwb : array<int>
    resize(vwb, 3 * 2)
    resize(hwb, 2 * 3)
    for (i in range(length(vwb))) { vwb[i] = 1 }
    for (i in range(length(hwb))) { hwb[i] = 1 }
    sp_set_world(2, 2, vwb, hwb)
    st_eq("sp real env tight", sp_openness(1.0, 1.0), 2)
    sp_reset()
    var vw7 : array<int>
    var hw7 : array<int>
    resize(vw7, 8 * 7)
    resize(hw7, 7 * 8)
    for (i in range(length(vw7))) { vw7[i] = 0 }
    for (i in range(length(hw7))) { hw7[i] = 0 }
    for (y in range(7)) { vw7[y * 8] = 1 }
    for (y in range(7)) { vw7[7 + y * 8] = 1 }
    for (x in range(7)) { hw7[x] = 1 }
    for (x in range(7)) { hw7[x + 49] = 1 }
    sp_set_world(7, 7, vw7, hw7)
    st_eq("sp real env mid", sp_openness(3.5, 3.5), 1)
    // mean free path physics (ADDENDUM #18): the open field caps at the
    // ray give-up distance, a mid field sits in the class window
    st_eq("sp real mfp open", sp_openness_m(3.5, 16.5) > 130.0 ? 1 : 0, 1)
    st_eq("sp real mfp mid", sp_openness_m(3.5, 3.5) > 3.0 && sp_openness_m(3.5, 3.5) < 8.0 ? 1 : 0, 1)
    // continuous ambient: decay grows with the mean free path, the first
    // reflection arrives after one mfp (6.86 m -> 20 ms), the wet level
    // sinks as the cavity opens
    st_eq("sp real amb decay up", sp_ambient_decay(8.0) > sp_ambient_decay(2.0) ? 1 : 0, 1)
    st_eq("sp real amb decay calc", int(sp_ambient_decay(6.86) * 1000.0 + 0.5), 399)
    st_eq("sp real amb delay", int(sp_ambient_delay(6.86) * 10000.0 + 0.5), 200)
    st_eq("sp real amb room down", sp_ambient_room(40.0) < sp_ambient_room(2.0) ? 1 : 0, 1)
    st_eq("sp real amb dec hf", sp_ambient_dec_hf(2.0) < sp_ambient_dec_hf(14.0) ? 1 : 0, 1)
    st_eq("sp real amb hf shelf", sp_ambient_roomhf(2.0) < sp_ambient_roomhf(20.0) ? 1 : 0, 1)
    // forest air: open clearings are windier and crisper
    st_eq("sp real wind order", sp_wind_gain(0) > sp_wind_gain(1) && sp_wind_gain(1) > sp_wind_gain(2) ? 1 : 0, 1)
    st_eq("sp real wind dull", sp_wind_dull_share(2) > sp_wind_dull_share(0) ? 1 : 0, 1)
    // 6) the 100 dB threshold over the whole passport: exactly the six
    //    loud clips echo, exactly the six quiet ones skip
    sp_reset()
    var names = ["click", "shoot", "hit", "boom", "hurt", "graze",
                 "catch", "miss", "wave", "winfx", "splash", "chime"]
    var n_loud = 0
    var n_quiet = 0
    for (nm in names) {
        sp_set_world(3, 1, vw3, hw3)
        sp_set_listener(2.5, 0.5, 0.55, 0.0, 1.0 / 60.0)
        sp_begin_frame(100)
        let eq0 = sp_skipped_quiet
        let ee0 = sp_echoes
        sp_event(nm, float3(0.5, 0.5, 0.6))
        if (sfx_db_of(nm) >= 100.0) {
            if (sp_echoes - ee0 >= 1) { n_loud = n_loud + 1 }
        } else {
            if (sp_skipped_quiet - eq0 == 1 && sp_echoes - ee0 == 0) { n_quiet = n_quiet + 1 }
        }
    }
    st_eq("sp real loud echo", n_loud, 6)
    st_eq("sp real quiet skip", n_quiet, 6)
    // 7) the listener velocity feeds the doppler: 0.343 m per frame is
    //    20.58 m/s
    sp_reset()
    sp_set_listener(0.0, 0.0, 0.55, 0.0, 1.0 / 60.0)
    sp_set_listener(0.343, 0.0, 0.55, 0.0, 1.0 / 60.0)
    st_eq("sp real head vel raw", int(sp_head_vel_raw.x * 100.0 + 0.5), 2058)
    st_eq("sp real head vel smooth", int(sp_head_vel.x * 100.0 + 0.5), 701)
    sp_reset()
}

def st_all : int {
    print("SELFTEST start\n")
    st_voicestack()
    st_ring()
    st_catchplay()
    st_models()
    st_shmup()
    st_wave_banner()
    st_shmup_boss()
    st_shmup_boss2()
    st_shmup_more()
    st_tts_runtime()
    st_font()
    st_polynull()
    st_shmup_e2e()
    st_sfx()
    st_space()
    st_space3d()
    st_tri_opening()
    st_menu()
    st_poly_all()
    // the gm_frame-driven playthrough runs LAST: it draws through the
    // real dispatcher and the poly counters are process-global (the
    // absolute-count asserts in st_polynull must stay clean)
    st_shmup_boss_clear()
    print("SELFTEST done\n")
    return st_fails
}
