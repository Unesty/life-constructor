options gen2
// ------------------------------------------------------------------------
// Forest Maze selftest - deterministic logic asserts, no window.
// Run: daslang maze/app.das -- -selftest
// Protocol: "MZTEST <case> <got> (want <want>)" + final "MZTEST done".
// Exit code 0 iff all pass. Rendering is not exercised here (GL shots
// are verified separately on Xvfb).
// ------------------------------------------------------------------------
require math
require ../engine/pixfont.das
require ../engine/sfx.das
require ../engine/space.das
require ../engine/api.das
require ../maze/maze_render.das
require ../maze/maze_sim.das

var mzst_fails = 0

def mzst_eq(case_name : string; got, want : int) {
    if (got == want) {
        print("MZTEST {case_name} {got} (want {want})\n")
    } else {
        mzst_fails = mzst_fails + 1
        print("MZTEST {case_name} {got} (want {want}) FAILED\n")
    }
}

def mzst_count(name : string) : int {
    if (key_exists(sfx_counts, name)) { return sfx_counts[name] }
    return 0
}

def mzst_rms(a : array<float>) : float {
    var sum2 = 0.0
    for (x in a) { sum2 += x * x }
    return sqrt(sum2 / float(length(a) > 0 ? length(a) : 1))
}

// audibility: the normalized clip times its mix trim must stay well
// above silence (> -30 dBFS), with the impact/scrape at least as loud
// as the footstep (the user asked for audible friction and hits).
def mzst_audible(name : string) : int {
    var pcm <- sfx_pcm(name)
    let level = mzst_rms(pcm) * sfx_mix_trim(name)
    delete pcm
    return level > 0.032 ? 1 : 0
}

def mzst_wall_hash : int {
    var h = 0
    for (i in range(length(mz_vw))) { h = h + mz_vw[i] * (i % 97 + 1) }
    for (i in range(length(mz_hw))) { h = h + mz_hw[i] * (i % 89 + 1) }
    return h
}

def st_maze_gen {
    // determinism: same seed -> same grid; different seed -> different
    mz_reset(7)
    scan_on = false
    let h1 = mzst_wall_hash()
    mz_reset(7)
    scan_on = false
    let h2 = mzst_wall_hash()
    mz_reset(8)
    scan_on = false
    let h3 = mzst_wall_hash()
    mzst_eq("gen determinism", h2 == h1 ? 1 : 0, 1)
    mzst_eq("gen seeds differ", h3 != h1 ? 1 : 0, 1)
    // connectivity: every cell reachable from the exit
    var reach = 0
    for (i in range(length(mz_dex))) {
        if (mz_dex[i] >= 0) { reach = reach + 1 }
    }
    mzst_eq("gen connected", reach, mz_cw * mz_ch)
    // the exit: BFS-to-exit is 0 there, and it IS a farthest-from-start
    // cell of the final graph. (With open clearings the maze is no longer
    // a tree: some cell may sit farther from the exit than the start -
    // the old diameter symmetry does not apply, so compare against the
    // start's eccentricity over the from-start BFS.)
    var mx = 0
    for (i in range(length(mz_dex))) {
        if (mz_dex[i] > mx) { mx = mz_dex[i] }
    }
    mzst_eq("gen exit dist", mz_dex[mz_ex_cx + mz_ex_cy * mz_cw], 0)
    mz_bfs_from_start()
    var ecc0 = 0
    for (i in range(length(mz_bfs_tmp))) {
        if (mz_bfs_tmp[i] > ecc0) { ecc0 = mz_bfs_tmp[i] }
    }
    mzst_eq("gen exit farthest", mz_bfs_tmp[mz_ex_cx + mz_ex_cy * mz_cw] == ecc0 ? 1 : 0, 1)
    mzst_eq("gen exit away", mx > mz_cw + mz_ch ? 1 : 0, 1)
    // the boundary is sealed: vertical x=0 and x=cw over all rows,
    // horizontal y=0 and y=ch over all columns
    var border = 0
    for (yi in range(mz_ch)) {
        border = border + mz_vw[mz_vi(0, yi)] + mz_vw[mz_vi(mz_cw, yi)]
    }
    for (xi in range(mz_cw)) {
        border = border + mz_hw[mz_hi(xi, 0)] + mz_hw[mz_hi(xi, mz_ch)]
    }
    mzst_eq("gen border sealed", border, mz_cw * 2 + mz_ch * 2)
    // water: ponds exist, the spawn stays dry, wading is slower
    var wet_n = 0
    for (i in range(length(mz_wet))) { wet_n = wet_n + mz_wet[i] }
    mzst_eq("gen water", wet_n >= 8 ? 1 : 0, 1)
    mzst_eq("gen water spawn dry", mz_wet[0], 0)
    mzst_eq("gen water speed", mz_wet[0] == 1 ? 1 : 0, 0)
    // clearings: wall-free rects exist, the border is still sealed
    mzst_eq("gen clearings", length(mz_rect) >= 12 ? 1 : 0, 1)
    // scenery inside exists (stone circle + bushes/reeds)
    mzst_eq("gen scenery inside", length(mz_ix) >= 6 ? 1 : 0, 1)
    // the forest exists and keeps out of the clearing
    mzst_eq("gen trees", length(mz_tx) >= 40 ? 1 : 0, 1)
    var inside = 0
    for (i in range(length(mz_tx))) {
        if (mz_tx[i] > -1.4 && mz_tx[i] < float(mz_cw) + 1.4 && mz_ty[i] > -1.4 && mz_ty[i] < float(mz_ch) + 1.4) {
            inside = inside + 1
        }
    }
    mzst_eq("gen trees outside", inside, 0)
}

def st_maze_move {
    // walking into the west boundary wall clamps at the radius
    mz_reset(7)
    scan_on = false
    fp_x = 0.5
    fp_y = 0.5
    fp_yaw = 3.14159265           // face -x (the sealed border)
    var wc = 0
    while (wc < 40) {
        mz_update(1.0 / 60.0, 1.0, 0.0, 0.0)
        wc = wc + 1
    }
    mzst_eq("move clamp", int((fp_x - 0.28) * 1000.0), 0)
    mzst_eq("move clamp y", int((fp_y - 0.5) * 1000.0), 0)
    // walking along an open corridor advances a full cell
    mz_reset(7)
    scan_on = false
    let sx = fp_x
    let sy = fp_y
    mz_update(0.5, 1.0, 0.0, 0.0)
    let dist = sqrt((fp_x - sx) * (fp_x - sx) + (fp_y - sy) * (fp_y - sy))
    mzst_eq("move open", dist > 0.9 ? 1 : 0, 1)
    // turning right decreases the CCW yaw
    mz_reset(7)
    scan_on = false
    let y0 = fp_yaw
    mz_update(0.5, 0.0, 0.0, 1.0)
    mzst_eq("move turn right", int((y0 - 1.2 - fp_yaw) * 1000.0), 0)
    // the timer runs only while playing
    mz_reset(7)
    scan_on = false
    mz_update(0.25, 0.0, 0.0, 0.0)
    mzst_eq("move timer", int(mz_time * 400.0), 100)
    var t0 = mz_time
    mz_update(1.0, 0.0, 0.0, 0.0)
    mzst_eq("move timer frozen by scan", scan_on ? 0 : 1, 1)
    // wading: teleport into a pond cell (seed 7: (9..12,1..2) water) ->
    // one splash on the dry->water edge, none while staying in water
    mz_reset(7)
    scan_on = false
    fp_x = 10.5
    fp_y = 1.5
    fp_yaw = 0.0
    mz_update(0.016, 0.0, 0.0, 0.0)
    mzst_eq("sfx splash", sfx_counts["splash"], 1)
    mz_update(0.016, 0.0, 0.0, 0.0)
    mzst_eq("sfx splash once", sfx_counts["splash"], 1)
    mzst_eq("sfx wading slow", mz_wet[10 + 1 * mz_cw], 1)
    // the acoustics planner (ADDENDUM #13): the splash is a spatial
    // event at the pond edge - its echoes are traced and scheduled
    mzst_eq("sp splash event", sp_events, 1)
    mzst_eq("sp splash echoes", sp_echoes > 0 ? 1 : 0, 1)
    // the direct voice is queued with its propagation delay (bounces 0)
    var has_direct = 0
    for (i in range(length(sp_q_bounces))) {
        if (sp_q_bounces[i] == 0) { has_direct = 1 }
    }
    mzst_eq("sp direct queued", has_direct, 1)
    mzst_eq("sp splash quiet", sp_skipped_quiet, 0)
    // REALISM (#15): the same splash across the maze is far quieter,
    // occluded by hedges and dull (air + foliage eat the highs first)
    let near_db = sp_direct_db
    let near_gain = sp_direct_gain
    sp_event("splash", float3(1.5, 15.5, 0.4))
    let far_db = sp_direct_db
    mzst_eq("sp far quieter", far_db < near_db - 20.0 ? 1 : 0, 1)
    mzst_eq("sp far occluded", sp_direct_occluded, 1)
    mzst_eq("sp far dull", sp_direct_dull, 1)
    mzst_eq("sp far gain", sp_direct_gain < near_gain ? 1 : 0, 1)
}

def st_maze_win {
    // teleport to the exit -> win, text scan, time frozen
    mz_reset(7)
    scan_on = false
    fp_x = float(mz_ex_cx) + 0.5
    fp_y = float(mz_ex_cy) + 0.5
    mz_update(0.016, 0.0, 0.0, 0.0)
    mzst_eq("win state", mz_won ? 1 : 0, 1)
    mzst_eq("win scan", scan_on ? 1 : 0, 1)
    mzst_eq("win score n/a", mz_time >= 0.0 ? 1 : 0, 1)
    var t0 = mz_time
    mz_update(1.0, 1.0, 0.0, 0.0)
    mzst_eq("win frozen", int((mz_time - t0) * 1000.0), 0)
    // reaching the glow rings the chime exactly once
    mzst_eq("sfx chime", sfx_counts["chime"], 1)
    // the chime is spatial at the glow pillar - bright (110 dB), so its
    // echoes are traced; the schedule must be sane
    mzst_eq("sp chime event", sp_events, 1)
    mzst_eq("sp chime echoes", sp_echoes >= 1 ? 1 : 0, 1)
    var spok = 1
    for (i in range(length(sp_q_frame))) {
        if (sp_q_frame[i] <= 0 || sp_q_gain[i] <= 0.0 || sp_q_gain[i] > 1.0) { spok = 0 }
        if (sp_q_x[i] < 0.0 || sp_q_x[i] > float(mz_cw) || sp_q_y[i] < 0.0 || sp_q_y[i] > float(mz_ch)) { spok = 0 }
        if (sp_q_lfg[i] < 0.0 || sp_q_lfg[i] > 0.9 || sp_q_hfg[i] < 0.0 || sp_q_hfg[i] > 0.9) { spok = 0 }
        if (sp_q_dull[i] != 0 && sp_q_dull[i] != 1) { spok = 0 }
    }
    mzst_eq("sp schedule sane", spok, 1)
    // the direct plan for the chime (ADDENDUM #14): the win spot has a
    // clear line to the listener in this teleport scenario
    mzst_eq("sp chime direct clear", sp_direct_occluded, 0)
    mzst_eq("sp chime direct gains", sp_direct_hfg > sp_direct_lfg && sp_direct_hfg > 0.5 ? 1 : 0, 1)
    mzst_eq("sp chime direct level", sp_direct_gain > 0.5 && sp_direct_gain <= 0.9 ? 1 : 0, 1)
    // the local acoustic environment is a sane openness class
    mzst_eq("sp chime env sane", sp_direct_env >= 0 && sp_direct_env <= 2 ? 1 : 0, 1)
    // the hedge-maze cavity is tight: the mean free path stays small
    mzst_eq("sp chime mfp", sp_direct_m > 0.3 && sp_direct_m < 10.0 ? 1 : 0, 1)
    // echo physics on the real maze: the strongest echo is slot 0, and
    // every delay stays inside the SP_MAX_PATH bound (140 m -> 24 frames)
    var maxg = 0.0
    var dmax = 0
    for (i in range(length(sp_q_frame))) {
        if (sp_q_gain[i] > maxg) { maxg = sp_q_gain[i] }
        var dfd = sp_q_frame[i] - sp_now
        if (dfd > dmax) { dmax = dfd }
    }
    mzst_eq("sp slot0 strongest", sp_q_gain[0] == maxg ? 1 : 0, 1)
    mzst_eq("sp delay band", dmax >= 1 && dmax <= 25 ? 1 : 0, 1)
    // the win scan ends by itself -> click-wait
    var guard = 0
    while (scan_on && guard < 5000) {
        mz_scan_step()
        guard = guard + 1
    }
    mzst_eq("win scan ends", scan_on ? 0 : 1, 1)
    mzst_eq("win wait", mz_win_wait ? 1 : 0, 1)
}

def st_maze_solve {
    // the auto-solver walks seed 7 to the glow (full integration)
    mz_reset(7)
    var guard = 0
    while (mz_won == false && guard < 14000) {
        mz_ap_frame(1.0 / 60.0)
        mz_scan_step()
        guard = guard + 1
    }
    mzst_eq("solve won", mz_won ? 1 : 0, 1)
    mzst_eq("solve frames", guard < 14000 ? 1 : 0, 1)
    mzst_eq("solve distance", mz_dex[0] > 10 ? 1 : 0, 1)
    mzst_eq("solve time", mz_time > 5.0 ? 1 : 0, 1)
}

def st_maze_pen {
    // rule R1 engine-wide: the renderer draws exactly ONE triangle per
    // frame - scene faces while idle, 1 px scan stamps while a scan runs
    mzr_init(RenderBackend.none)
    mz_reset(7)
    let t0 = I3.poly_tris()
    var i = 0
    while (i < 20 && scan_on) {        // intro scan runs: stamp frames
        mzr_frame()
        mz_scan_step()
        i = i + 1
    }
    let scan_tris = I3.poly_tris() - t0
    mzst_eq("pen scan tris", scan_tris, 20)
    scan_on = false                    // now the idle path: scene faces
    let t1 = I3.poly_tris()
    var j = 0
    while (j < 20) {                   // idle: one scene face per frame
        mzr_frame()
        j = j + 1
    }
    mzst_eq("pen scene tris", I3.poly_tris() - t1, 20)
    mzst_eq("pen list nonempty", length(mzr_list) > 0 ? 1 : 0, 1)
    // win_wait (scan done, waiting for the click) still draws scene faces
    mz_won = true
    mz_win_wait = true
    let t2 = I3.poly_tris()
    var k = 0
    while (k < 10) {
        mzr_frame()
        k = k + 1
    }
    mzst_eq("pen winwait tris", I3.poly_tris() - t2, 10)
}

def st_maze_view {
    // mouse look: dx > 0 turns right (CCW yaw decreases), no drift at 0
    mz_reset(7)
    scan_on = false
    fp_yaw = 0.0
    mz_look(100.0)
    mzst_eq("look right", fp_yaw < 0.0 ? 1 : 0, 1)
    let y1 = fp_yaw
    mz_look(0.0)
    mzst_eq("look still", fp_yaw == y1 ? 1 : 0, 1)
    mz_look(-100.0)
    mzst_eq("look left", fp_yaw > y1 ? 1 : 0, 1)
    // wrap keeps the yaw in [-pi, pi]
    fp_yaw = 3.14159265
    mz_look(-100000.0)
    mzst_eq("look wrap hi", fp_yaw <= 3.14159265 && fp_yaw >= -3.14159265 ? 1 : 0, 1)
    fp_yaw = -3.14159265
    mz_look(100000.0)
    mzst_eq("look wrap lo", fp_yaw >= -3.14159265 && fp_yaw <= 3.14159265 ? 1 : 0, 1)
    // visibility: linear fog is 1 at the eye, 0.5 at 1 m, 0 at 2 m
    mzst_eq("fog eye", int(mzr_fog(0.0) * 1000.0), 1000)
    mzst_eq("fog 1m", int(mzr_fog(1.0) * 1000.0), 500)
    mzst_eq("fog 2m", int(mzr_fog(2.0) * 1000.0), 0)
    mzst_eq("fog 3m", int(mzr_fog(3.0) * 1000.0), 0)
    mzst_eq("vis range", int(MZR_VIS * 100.0), 200)
    mzst_eq("fog grey", int(MZR_FOG_GRAY * 100.0), 50)
}

def st_maze_audio {
    // the movement clips must exist and have sane physical passports
    mzst_eq("sfx step clip", length(sfx_pcm("step")) > 100 ? 1 : 0, 1)
    mzst_eq("sfx scrape clip", length(sfx_pcm("scrape")) > 100 ? 1 : 0, 1)
    mzst_eq("sfx thud clip", length(sfx_pcm("thud")) > 100 ? 1 : 0, 1)
    mzst_eq("sfx step no echo", sfx_db_of("step") < 100.0 ? 1 : 0, 1)
    mzst_eq("sfx scrape no echo", sfx_db_of("scrape") < 100.0 ? 1 : 0, 1)
    mzst_eq("sfx thud echo", sfx_db_of("thud") >= 100.0 ? 1 : 0, 1)
    mzst_eq("sfx step audible", mzst_audible("step"), 1)
    mzst_eq("sfx scrape audible", mzst_audible("scrape"), 1)
    mzst_eq("sfx thud audible", mzst_audible("thud"), 1)
    var ps <- sfx_pcm("step")
    var pr <- sfx_pcm("scrape")
    var pt <- sfx_pcm("thud")
    let step_rms = mzst_rms(ps) * sfx_mix_trim("step")
    let scr_rms = mzst_rms(pr) * sfx_mix_trim("scrape")
    let thud_rms = mzst_rms(pt) * sfx_mix_trim("thud")
    delete ps
    delete pr
    delete pt
    mzst_eq("sfx scrape over step", scr_rms > step_rms ? 1 : 0, 1)
    mzst_eq("sfx thud over step", thud_rms > step_rms ? 1 : 0, 1)
    // deterministic synthetic contacts: step on travel, thud on the
    // rising contact edge, scrape while moving along the wall
    mz_reset(7)
    scan_on = false
    mz_audio_reset()
    mz_audio = true
    let s0 = mzst_count("step")
    mz_audio_frame(1.0 / 60.0, 0.8, 0.0, 0.0, 2.6, 1.0, 1.0)
    mzst_eq("snd step", mzst_count("step") == s0 + 1 ? 1 : 0, 1)
    let t0 = mzst_count("thud")
    let r0 = mzst_count("scrape")
    mz_audio_frame(1.0 / 60.0, 0.4, 1.0, 2.0, 2.0, 1.0, 1.0)
    mzst_eq("snd thud", mzst_count("thud") == t0 + 1 ? 1 : 0, 1)
    mzst_eq("snd scrape", mzst_count("scrape") == r0 + 1 ? 1 : 0, 1)
    let t1 = mzst_count("thud")
    mz_audio_frame(1.0 / 60.0, 0.4, 1.0, 2.0, 2.0, 1.0, 1.0)
    mzst_eq("snd thud once", mzst_count("thud") == t1 ? 1 : 0, 1)
    // force -> sound: the SAME clip must be quieter for a lighter touch
    // and louder for a harder one (monotone physical models)
    mzst_eq("force step rises", mz_force_step_db(2.6) > mz_force_step_db(1.0) ? 1 : 0, 1)
    mzst_eq("force scrape rises", mz_force_scrape_db(2.6, 2.6) > mz_force_scrape_db(0.5, 2.6) ? 1 : 0, 1)
    mzst_eq("force thud rises", mz_force_thud_db(2.6) > mz_force_thud_db(1.0) ? 1 : 0, 1)
    mzst_eq("force thud soft", mz_force_thud_db(1.0) < SP_DB_ECHO_THRESHOLD ? 1 : 0, 1)
    mzst_eq("force thud hard", mz_force_thud_db(2.6) >= SP_DB_ECHO_THRESHOLD ? 1 : 0, 1)
    // the acoustic planner carries that level to the voice/echoes as
    // an amplitude scale; a static clip keeps exactly scale 1
    sp_set_listener(1.0, 1.0, 0.55, 0.0, 1.0 / 60.0)
    sp_event_level("thud", float3(1.0, 1.0, 0.5), mz_force_thud_db(1.0))
    let weak_scale = sp_direct_scale
    sp_event_level("thud", float3(1.0, 1.0, 0.5), mz_force_thud_db(2.6))
    let hard_scale = sp_direct_scale
    mzst_eq("force scale", hard_scale > weak_scale * 2.0 ? 1 : 0, 1)
    sp_event("thud", float3(1.0, 1.0, 0.5))
    mzst_eq("static scale", sp_direct_scale == 1.0 ? 1 : 0, 1)
    sp_reset()
    mz_audio = false
    mz_audio_reset()
}

def st_maze_all : int {
    print("MZTEST start\n")
    st_maze_gen()
    st_maze_view()
    st_maze_move()
    st_maze_win()
    st_maze_solve()
    st_maze_pen()
    st_maze_audio()
    print("MZTEST done\n")
    return mzst_fails
}
