options gen2
// ------------------------------------------------------------------------
// Forest Maze spatial acoustics (ADDENDUM #13): 3D sound with ray-traced
// echo. This module is PURE and deterministic - it needs no audio device.
// The maze simulation feeds the listener pose every frame and one-shot
// events (the spatial sfx_play_at calls); the planner traces rays over
// the wall grid (the same segment arrays the renderer collides with),
// collects mirror-bounce echo paths (up to 3 bounces), converts them to
// delayed 3D voices with real physics, and releases them frame by frame.
// Headless selftests assert the exact schedule; audio_out.das only
// renders what was already decided.
//
// Physics (dB SPL at the listener):
//   source    - per-clip real-world loudness (sfx_db_of, dB at 1 m);
//               clips quieter than SP_DB_ECHO_THRESHOLD never echo
//   spreading - -20*log10(path meters), an inverse-square point source
//   hedge     - each bounce keeps a specular fraction of the energy;
//               BRIGHT timbres scatter less (keep more of the specular
//               path), DARK bassy timbres scatter into the foliage
//   air       - (0.015 + 0.05*bright^2) dB per meter: highs die in the
//               air faster over long paths
//   arrival   - source - spreading - bounces*hedge - air; arrivals at or
//               above SP_ARRIVAL_FLOOR are scheduled
//   echo gain - relative to the direct sound at the listener, so the
//               normalized clip plays as the direct and the echo rides
//               on top at the physical level
//
// Echo delays use the real speed of sound (343 m/s) and are rounded to
// simulation frames (60 fps).
//
// IMPLEMENTATION NOTE: the candidate list and the schedule are PARALLEL
// FLAT ARRAYS (float/int/string), not arrays of structs. Chained member
// reads (elem.pos.x) on elements of struct arrays that contain a string
// field miscompile in this daslang build (a load in one statement of the
// same loop returned a different value than the print next to it), so
// the whole hot path works on scalars only.
// ------------------------------------------------------------------------

require math
require ../engine/sfx.das

// ---- tuning (all deterministic constants)
var public SP_SOUND = 343.0          // speed of sound, m/s
var public SP_FPS = 60.0             // simulation frames per second
var public SP_RAYS = 96              // rays per event (stratified fan)
var public SP_MAX_BOUNCE = 3         // echoes up to the 3rd bounce
var public SP_MAX_STEPS = 160        // DDA step guard per ray
var public SP_MAX_PATH = 140.0       // meters after which a ray gives up
var public SP_ECHO_CAP = 8           // strongest echoes kept per event
var public SP_ARRIVAL_FLOOR = 45.0   // dB SPL below which an echo is inaudible
var public SP_DB_ECHO_THRESHOLD = 100.0  // source SPL needed to echo at all
var public SP_OCCLUDE_DB = 9.0       // transmission loss through one hedge line (low band)
var public SP_OCCLUDE_HF_DB = 2.0    // foliage passes highs WORSE (extra HF loss per line)
var public SP_OCCLUDE_MAX = 2        // occlusion caps at two hedge lines
var public SP_DULL_DB = 3.0         // HF deficit that switches to the muffled clip
var public SP_HEDGE_H = 1.3         // hedge height (m): the walls are
                                     // FINITE - sound bends over the top
                                     // crest (ADDENDUM #22)
var public SP_PINNA_HF_DB = 2.5     // rear-hemisphere pinna HF shadow:
                                     // 0 dB front/side, up to this at
                                     // 180 deg (front-back cue)
var public SP_VEL_TAU = 0.04         // listener-velocity smoothing time constant, s
var public SP_DIFFUSE_NORM = 96.0    // diffuse-tail norm = SP_RAYS: the tail
                                     // entry is the TYPICAL ray's return, not
                                     // the (time-spread) total sum
var public SP_SPEC_EXP = 12          // glossy specular lobe exponent: an echo
                                     // off the mirror direction is penalized
                                     // -10*exp*log10(cos) dB (a rough hedge
                                     // reflects a lobe, not a mirror ray)

// ---- planner state (all public: selftests assert the schedule)
var public sp_head = float3(0., 0., 0.55)   // the player IS the listener
var public sp_yaw = 0.0                     // 0 = +x, CCW-positive
var public sp_head_vel = float3(0.)         // smoothed m/s (doppler feed)
var public sp_head_vel_raw = float3(0.)     // per-frame raw m/s (tests)
var public sp_now = 0                       // current simulation frame
var public sp_events = 0                    // spatial events seen
var public sp_echoes = 0                    // echoes planned (kept)
var public sp_diffuse = 0                   // aggregated diffuse tails planned
var public sp_skipped_quiet = 0             // events below the echo threshold

// the schedule (parallel flat arrays; index-aligned)
var public sp_q_frame : array<int>
var public sp_q_name : array<string>
var public sp_q_gain : array<float>
var public sp_q_x : array<float>
var public sp_q_y : array<float>
var public sp_q_z : array<float>
var public sp_q_bounces : array<int>
var public sp_q_path : array<float>

var public sp_q_lfg : array<float>   // per-band playback gains (timbre
var public sp_q_hfg : array<float>   // tilt + distance/air/bounce dulling)
var public sp_q_scale : array<float> // force/energy loudness multiplier
var public sp_q_dull : array<int>    // 1 = play the muffled clip variant
var public sp_q_rev : array<int>     // reverb class: 0 none (echo),
                                     // 1 adaptive ambient, 2 plain

// the direct-sound plan for the MOST RECENT event (same-frame contract:
// mz_sfx_at calls sp_event BEFORE sfx_play_at, and the audio layer
// consumes these fields in the dispatch that sfx_play_at triggers)
var public sp_direct_gain = 0.9      // playback gain of the direct voice
var public sp_direct_lfg = 0.9       // per-band gains (tilt + dulling
var public sp_direct_hfg = 0.9       // diagnostics and the dull switch)
// force/energy -> sound: a per-event amplitude multiplier. The clip's
// nominal source level keeps scale 1 (all legacy events are unchanged);
// a stronger mechanical excitation raises the whole voice and its echoes.
var public sp_direct_scale = 1.0     // scale of the most recent event
var public sp_event_scale = 1.0      // scale being scheduled right now
var public sp_direct_dull = 0
var public sp_direct_occluded = 0
var public sp_direct_db = 0.0        // arrival dB SPL of the direct sound
var public sp_direct_env = 0         // local openness at the event
                                     // (0 open, 1 mid, 2 tight)
var public sp_direct_m = 4.0         // mean free path at the event (m):
                                     // drives the continuous ambient

// released by this frame's tick (parallel flat arrays, index-aligned)
var public sp_d_frame : array<int>
var public sp_d_name : array<string>
var public sp_d_gain : array<float>
var public sp_d_x : array<float>
var public sp_d_y : array<float>
var public sp_d_z : array<float>
var public sp_d_lfg : array<float>
var public sp_d_hfg : array<float>
var public sp_d_scale : array<float>
var public sp_d_dull : array<int>
var public sp_d_rev : array<int>

var sp_have_prev = false

// ---- world (own copy of the wall bits; set again after every regen)
var sp_cw = 0
var sp_ch = 0
var sp_vw : array<int>
var sp_hw : array<int>

def public sp_set_world(cw, ch : int; vw, hw : array<int>) {
    sp_cw = cw
    sp_ch = ch
    resize(sp_vw, length(vw))
    resize(sp_hw, length(hw))
    for (i in range(length(vw))) { sp_vw[i] = vw[i] }
    for (i in range(length(hw))) { sp_hw[i] = hw[i] }
}

def public sp_reset {
    resize(sp_q_frame, 0)
    resize(sp_q_name, 0)
    resize(sp_q_gain, 0)
    resize(sp_q_x, 0)
    resize(sp_q_y, 0)
    resize(sp_q_z, 0)
    resize(sp_q_bounces, 0)
    resize(sp_q_path, 0)
    resize(sp_q_lfg, 0)
    resize(sp_q_hfg, 0)
    resize(sp_q_scale, 0)
    resize(sp_q_dull, 0)
    resize(sp_q_rev, 0)
    resize(sp_d_frame, 0)
    resize(sp_d_name, 0)
    resize(sp_d_gain, 0)
    resize(sp_d_x, 0)
    resize(sp_d_y, 0)
    resize(sp_d_z, 0)
    resize(sp_d_lfg, 0)
    resize(sp_d_hfg, 0)
    resize(sp_d_scale, 0)
    resize(sp_d_dull, 0)
    resize(sp_d_rev, 0)
    sp_direct_gain = 0.9
    sp_direct_lfg = 0.9
    sp_direct_hfg = 0.9
    sp_direct_scale = 1.0
    sp_event_scale = 1.0
    sp_direct_dull = 0
    sp_direct_occluded = 0
    sp_direct_db = 0.0
    sp_direct_env = 0
    sp_direct_m = 4.0
    sp_events = 0
    sp_echoes = 0
    sp_diffuse = 0
    sp_skipped_quiet = 0
    sp_now = 0
    sp_have_prev = false
    sp_head_vel = float3(0.)
    sp_head_vel_raw = float3(0.)
}

def public sp_set_listener(x, y, z, yaw : float; dt : float = 1.0 / 60.0) {
    let np = float3(x, y, z)
    if (sp_have_prev && dt > 1.0e-5) {
        let inst = (np - sp_head) / dt
        sp_head_vel_raw = inst
        // smooth the doppler feed: hand movement frame-to-frame jitters;
        // dt-scaled so the smoothing is frame-rate independent
        let alpha = 1.0 - exp(-dt / SP_VEL_TAU)
        sp_head_vel = sp_head_vel + (inst - sp_head_vel) * alpha
    }
    sp_have_prev = true
    sp_head = np
    sp_yaw = yaw
}

def public sp_begin_frame(frame : int) {
    sp_now = frame
}

// release everything scheduled for this frame or earlier into the due
// flats (they are re-cleared on every tick - audio consumes in between)
def public sp_tick(frame : int) {
    sp_now = frame
    resize(sp_d_frame, 0)
    resize(sp_d_name, 0)
    resize(sp_d_gain, 0)
    resize(sp_d_x, 0)
    resize(sp_d_y, 0)
    resize(sp_d_z, 0)
    resize(sp_d_lfg, 0)
    resize(sp_d_hfg, 0)
    resize(sp_d_scale, 0)
    resize(sp_d_dull, 0)
    resize(sp_d_rev, 0)
    // scan the WHOLE remaining queue each tick: events append out of
    // order (a far echo of an old event may sit behind a new event's
    // direct), so a single cursor would stall the release
    var i = 0
    while (i < length(sp_q_frame)) {
        if (sp_q_frame[i] <= frame) {
            push(sp_d_frame, sp_q_frame[i])
            push(sp_d_name, sp_q_name[i])
            push(sp_d_gain, sp_q_gain[i])
            push(sp_d_x, sp_q_x[i])
            push(sp_d_y, sp_q_y[i])
            push(sp_d_z, sp_q_z[i])
            push(sp_d_lfg, sp_q_lfg[i])
            push(sp_d_hfg, sp_q_hfg[i])
            push(sp_d_scale, sp_q_scale[i])
            push(sp_d_dull, sp_q_dull[i])
            push(sp_d_rev, sp_q_rev[i])
            // swap-remove from every queue flat (order of the kept
            // entries is preserved; the due order is append order)
            let last = length(sp_q_frame) - 1
            if (i < last) {
                sp_q_frame[i] = sp_q_frame[last]
                sp_q_name[i] = sp_q_name[last]
                sp_q_gain[i] = sp_q_gain[last]
                sp_q_x[i] = sp_q_x[last]
                sp_q_y[i] = sp_q_y[last]
                sp_q_z[i] = sp_q_z[last]
                sp_q_bounces[i] = sp_q_bounces[last]
                sp_q_path[i] = sp_q_path[last]
                sp_q_lfg[i] = sp_q_lfg[last]
                sp_q_hfg[i] = sp_q_hfg[last]
                sp_q_dull[i] = sp_q_dull[last]
                sp_q_rev[i] = sp_q_rev[last]
            }
            pop(sp_q_frame)
            pop(sp_q_name)
            pop(sp_q_gain)
            pop(sp_q_x)
            pop(sp_q_y)
            pop(sp_q_z)
            pop(sp_q_bounces)
            pop(sp_q_path)
            pop(sp_q_lfg)
            pop(sp_q_hfg)
            pop(sp_q_scale)
            pop(sp_q_dull)
            pop(sp_q_rev)
        } else {
            i = i + 1
        }
    }
}

// ---- physics pieces (public: unit-asserted in the selftest)
def sp_vi(x, y : int) : int { return x + y * (sp_cw + 1) }
def sp_hi(x, y : int) : int { return x + y * sp_cw }

// ---- two-band physics (ADDENDUM #14): levels are computed separately
// for the low (rumble) and the high (detail) band - air and foliage eat
// the high band FIRST, so distant and occluded sources dull out, not
// just quiet down. The clip timbre tilt is encoded as band ENERGY FRACTIONS that sum to
// 1 (the incoherent band sum must reconstruct the source level, not
// exceed it): bright timbres carry most energy in the high band, dark
// ones in the low band; 0.5 is the neutral 50/50 split
def public sp_band_lf_db(bright : float) : float {
    var f = 1.25 - 1.5 * bright
    if (f < 0.05) { f = 0.05 }
    if (f > 0.95) { f = 0.95 }
    return 10.0 * log10(f)
}

def public sp_band_hf_db(bright : float) : float {
    var f = 1.25 - 1.5 * bright
    if (f < 0.05) { f = 0.05 }
    if (f > 0.95) { f = 0.95 }
    return 10.0 * log10(1.0 - f)
}

// one hedge bounce: the energy splits into the SPECULAR part (kept -
// drives the discrete echo level) and the SCATTERED part (the diffuse
// field - drives the aggregated tail); kept + scattered == 1 exactly
def public sp_hedge_kept_lf(bright : float) : float {
    return 0.28 + 0.22 * bright
}

def public sp_hedge_kept_hf(bright : float) : float {
    return 0.14 + 0.36 * bright
}

def public sp_hedge_sc_lf(bright : float) : float {
    return 1.0 - sp_hedge_kept_lf(bright)
}

def public sp_hedge_sc_hf(bright : float) : float {
    return 1.0 - sp_hedge_kept_hf(bright)
}

def public sp_hedge_lf_db(bright : float) : float {
    // specular energy kept by one hedge bounce (low band); dark timbres
    // scatter into the foliage
    return -10.0 * log10(sp_hedge_kept_lf(bright))
}

def public sp_hedge_hf_db(bright : float) : float {
    // the high band scatters much harder on every bounce
    return -10.0 * log10(sp_hedge_kept_hf(bright))
}

// ---- atmospheric absorption (ADDENDUM #26): ISO 9613-1 air
// attenuation for the two bands (300 Hz rumble, and a brightness-
// dependent high band 1.2..5.2 kHz), driven by temperature and
// relative humidity. The classic-game "highs die with distance" is
// now a real physical quantity: ~1.6 dB/km at 300 Hz and ~18 dB/km at
// 3 kHz for the standard 20 C / 50% atmosphere (the old flat 0.015 /
// 0.1 dB/m were ~10x too strong).
var public sp_air_temp_c = 20.0       // degrees Celsius
var public sp_air_humidity = 50.0     // relative humidity, %
var public sp_air_pressure = 101.325  // kPa
var sp_air_lf_k = 0.0                 // dB/m at 300 Hz (cached)
var sp_air_ready = false
var sp_air_last_bright = -1.0
var sp_air_last_k = 0.0

def sp_air_alpha(f : float) : float {
    let tk = sp_air_temp_c + 273.15
    let tr = tk / 293.15
    // saturation vapour pressure (Magnus) -> molar humidity %
    let psat = 0.61078 * exp(17.27 * sp_air_temp_c / (sp_air_temp_c + 237.3))
    let h = sp_air_humidity * psat / sp_air_pressure
    // oxygen and nitrogen relaxation frequencies
    let fro = 24.0 + 40400.0 * h * (0.02 + h) / (0.391 + h)
    let frn = pow(tr, -0.5) * (9.0 + 280.0 * h * exp(-4.170 * (pow(tr, -1.0 / 3.0) - 1.0)))
    let f2 = f * f
    let term = 1.84e-11 * pow(tr, 0.5) + pow(tr, -2.5) * (0.01275 * exp(-2239.1 / tk) / (fro + f2 / fro) + 0.1068 * exp(-3352.0 / tk) / (frn + f2 / frn))
    return 8.686 * f2 * term
}

def sp_air_recalc() {
    sp_air_lf_k = sp_air_alpha(300.0)
    sp_air_last_bright = -1.0
    sp_air_ready = true
}

def public sp_set_atmosphere(t_c, humidity : float; pressure : float = 101.325) {
    sp_air_temp_c = t_c
    sp_air_humidity = humidity
    sp_air_pressure = pressure
    sp_air_recalc()
}

def public sp_air_lf_db(dist : float) : float {
    if (sp_air_ready == false) { sp_air_recalc() }
    return sp_air_lf_k * dist
}

def public sp_air_hf_db(bright : float; dist : float) : float {
    if (sp_air_ready == false) { sp_air_recalc() }
    if (bright != sp_air_last_bright) {
        sp_air_last_k = sp_air_alpha(1200.0 + 4000.0 * bright)
        sp_air_last_bright = bright
    }
    return sp_air_last_k * dist
}

// the pinna shadows highs only from BEHIND the coronal plane
// (cs = cos of source bearing vs listener forward, >0 = front):
// 0 dB ahead/side, smoothly up to SP_PINNA_HF_DB straight back
def public sp_pinna_hf_db(cs : float) : float {
    if (cs >= 0.0) { return 0.0 }
    let d = -cs * SP_PINNA_HF_DB
    if (d > SP_PINNA_HF_DB) { return SP_PINNA_HF_DB }
    return d
}

// glossy lobe penalty: 0 dB on the mirror direction, steep drop off it
def public sp_spec_lobe_db(cs : float) : float {
    var c = cs
    if (c < 1.0e-4) { c = 1.0e-4 }
    let d = -10.0 * float(SP_SPEC_EXP) * log10(c)
    if (d > 40.0) { return 40.0 }
    return d
}

// incoherent sum of two bands in dB
def public sp_total_db(lf, hf : float) : float {
    return 10.0 * log10(pow(10.0, lf / 10.0) + pow(10.0, hf / 10.0))
}

// transmission through n hedge lines (capped) - the direct sound
// through foliage between the source and the listener
def public sp_occlude_db(nlines : int) : float {
    var nn = nlines
    if (nn > SP_OCCLUDE_MAX) { nn = SP_OCCLUDE_MAX }
    return float(nn) * SP_OCCLUDE_DB
}

// the high band also loses SP_OCCLUDE_HF_DB extra per line: foliage
// transmits rumble better than detail (an occluded source is duller)
def public sp_occlude_hf_db(nlines : int) : float {
    var nn = nlines
    if (nn > SP_OCCLUDE_MAX) { nn = SP_OCCLUDE_MAX }
    return float(nn) * (SP_OCCLUDE_DB + SP_OCCLUDE_HF_DB)
}

def public sp_spread_db(dist : float) : float {
    return 20.0 * log10(dist > 1.0 ? dist : 1.0)
}

// ---- ray casting over the wall grid (DDA, 2D - the maze is flat):
// t = distance in meters to the first wall segment on the ray (-1 if
// none), hx/hy = hit point, axis: 0 = vertical wall (x = const),
// 1 = horizontal wall (y = const). SpHit holds no strings, so member
// reads on it are reliable (the struct-array miscompile does not apply).
struct SpHit {
    t : float = -1.0
    hx : float = 0.0
    hy : float = 0.0
    axis : int = -1
}

def public sp_cast(px, py, dx, dy : float) : SpHit {
    if (sp_cw <= 0 || sp_ch <= 0) { return SpHit() }
    var ix = int(floor(px))
    var iy = int(floor(py))
    if (ix < 0 || iy < 0 || ix >= sp_cw || iy >= sp_ch) { return SpHit() }
    let adx = dx < 0.0 ? -dx : dx
    let ady = dy < 0.0 ? -dy : dy
    if (adx < 1.0e-9 && ady < 1.0e-9) { return SpHit() }
    var sx = 0
    var tdx = 1.0e9
    var tmx = 1.0e9
    if (adx > 1.0e-9) {
        sx = dx > 0.0 ? 1 : -1
        tdx = 1.0 / adx
        tmx = (dx > 0.0 ? float(ix + 1) - px : px - float(ix)) * tdx
    }
    var sy = 0
    var tdy = 1.0e9
    var tmy = 1.0e9
    if (ady > 1.0e-9) {
        sy = dy > 0.0 ? 1 : -1
        tdy = 1.0 / ady
        tmy = (dy > 0.0 ? float(iy + 1) - py : py - float(iy)) * tdy
    }
    for (s in range(SP_MAX_STEPS)) {
        if (tmx < tmy) {
            let t = tmx
            let k = sx > 0 ? ix + 1 : ix
            ix = sx > 0 ? ix + 1 : ix - 1
            if (iy < 0 || iy >= sp_ch || ix < -1 || ix > sp_cw) { return SpHit() }
            if (sp_vw[sp_vi(k, iy)] == 1) {
                return SpHit(t = t, hx = float(k), hy = py + dy * t, axis = 0)
            }
            tmx = tmx + tdx
        } else {
            let t = tmy
            let k = sy > 0 ? iy + 1 : iy
            iy = sy > 0 ? iy + 1 : iy - 1
            if (ix < 0 || ix >= sp_cw || iy < -1 || iy > sp_ch) { return SpHit() }
            if (sp_hw[sp_hi(ix, k)] == 1) {
                return SpHit(t = t, hx = px + dx * t, hy = float(k), axis = 1)
            }
            tmy = tmy + tdy
        }
    }
    return SpHit()
}

// clear line of sight between two points (a cast that reaches the target)
def public sp_los(ax, ay, bx, by : float) : bool {
    // exact: blocked iff the segment crosses ANY walled line (boundary
    // lines are walls too). Endpoints are shrunk a fixed 10 um inward;
    // echo probes additionally start 1 mm back on the ray's incident
    // side, so a listener behind the struck wall never sees it.
    return sp_crossed_lines(ax, ay, bx, by, 1) == 0
}

// is (ix,iy,fr) within a frame and ~half a meter of a kept echo? (kept
// arrays hold at most SP_ECHO_CAP entries; the check lives in a small
// function of its own - see the flat-arrays note at the top)
def sp_is_dup(ix, iy : float; fr : int; keptx, kepty : array<float>; keptf : array<int>) : bool {
    for (k in range(length(keptx))) {
        let kx = keptx[k]
        let ky = kepty[k]
        let kf = keptf[k]
        let dx = ix - kx
        let dy = iy - ky
        var df = fr - kf
        if (df < 0) { df = -df }
        if (dx * dx + dy * dy < 0.1225 && df <= 1) { return true }
    }
    return false
}

// publish the strongest candidates into the schedule (a small function
// of its own: selection + dedup work reliably here, unlike inside the
// big tracer - see the flat-arrays note at the top)
def sp_publish(name : string; z : float; cx, cy, cg : array<float>; cf, cb : array<int>; cp : array<float>; clf, chf : array<float>; cd : array<int>) {
    let n = length(cg)
    var used : array<int>
    resize(used, n)
    for (i in range(n)) { used[i] = 0 }
    var keptx : array<float>
    var kepty : array<float>
    var keptf : array<int>
    resize(keptx, 0)
    resize(kepty, 0)
    resize(keptf, 0)
    // slot bounce preferences: the first slap, then the strongest
    // second and third bounce (later arrivals - the audible tail), then
    // anything; duplicates of a kept echo are skipped DURING selection
    // (the near-wall cluster would otherwise eat all the slots)
    for (s in range(SP_ECHO_CAP)) {
        var published = false
        while (published == false) {
            var want = s == 0 ? 1 : (s == 1 ? 2 : (s == 2 ? 3 : -1))
            var best = sp_find_best(cg, cb, used, want)
            if (best < 0 && want >= 0) { best = sp_find_best(cg, cb, used, -1) }
            if (best < 0) { break }
            used[best] = 1
            let ix = cx[best]
            let iy = cy[best]
            let fr = cf[best]
            if (sp_is_dup(ix, iy, fr, keptx, kepty, keptf) == false) {
                push(sp_q_frame, fr)
                push(sp_q_name, name)
                push(sp_q_gain, cg[best])
                push(sp_q_x, ix)
                push(sp_q_y, iy)
                push(sp_q_z, z)
                push(sp_q_bounces, cb[best])
                push(sp_q_path, cp[best])
            push(sp_q_lfg, clf[best])
            push(sp_q_hfg, chf[best])
            push(sp_q_scale, sp_event_scale)
            push(sp_q_dull, cd[best])
            push(sp_q_rev, 0)
                push(keptx, ix)
                push(kepty, iy)
                push(keptf, fr)
                sp_echoes = sp_echoes + 1
                published = true
            }
        }
        if (published == false) { break }
    }
    delete used
    delete keptx
    delete kepty
    delete keptf
}

// strongest unused candidate; want = preferred bounce count, -1 = any
def sp_find_best(cg : array<float>; cb, used : array<int>; want : int) : int {
    var best = -1
    var bg = -1.0
    for (i in range(length(cg))) {
        if (used[i] == 0 && cg[i] > bg && (want < 0 || cb[i] == want)) { bg = cg[i]; best = i }
    }
    return best
}

// queue the direct voice with its propagation delay (bounces = 0 marks
// the direct; the release order keeps it ahead of its own echoes)
def sp_enqueue_direct(name : string; pos : float3; ddist : float) {
    var fd = int(ddist / SP_SOUND * SP_FPS + 0.5)
    if (fd < 1) { fd = 1 }
    push(sp_q_frame, sp_now + fd)
    push(sp_q_name, name)
    push(sp_q_gain, sp_direct_gain)
    push(sp_q_x, pos.x)
    push(sp_q_y, pos.y)
    push(sp_q_z, pos.z)
    push(sp_q_bounces, 0)
    push(sp_q_path, ddist)
    push(sp_q_lfg, sp_direct_lfg)
    push(sp_q_hfg, sp_direct_hfg)
    push(sp_q_scale, sp_event_scale)
    push(sp_q_dull, sp_direct_dull)
    push(sp_q_rev, sp_direct_occluded == 1 ? 2 : 1)
}

// ---- edge diffraction (ADDENDUM #20): sound BENDS around the free
// ends of a wall run (knife edges). Maekawa-lite: the extra insertion
// loss grows smoothly with the detour excess delta = detour - direct,
// and is frequency dependent - lows bend around far better. Near the
// shadow boundary (delta -> 0) the loss approaches ~5 dB instead of a
// 9 dB step: the transition behind an obstacle is GRADUAL.
def public sp_diff_lf_db(delta : float) : float {
    let il = 10.0 * log10(3.0 + 40.0 * delta / 1.1433)
    return il > 20.0 ? 20.0 : il
}

def public sp_diff_hf_db(delta : float) : float {
    let il = 10.0 * log10(3.0 + 40.0 * delta / 0.11433)
    return il > 30.0 ? 30.0 : il
}

// nearest free EDGE of the occluding wall runs: for every wall line
// crossed by the source-listener segment, walk along the line to the
// run's free ends; an edge qualifies if BOTH legs keep line of sight.
// Returns the edge with the shortest detour path (found = 0 if none).
struct SpEdge {
    found : int = 0
    ex : float = 0.0
    ey : float = 0.0
    pd : float = 0.0
    ez : float = 0.0
}

def sp_edge_try(sx, sy, lx, ly, ex, ey : float) : SpEdge {
    let dsx = ex - sx
    let dsy = ey - sy
    let dlx = ex - lx
    let dly = ey - ly
    let pd = sqrt(dsx * dsx + dsy * dsy) + sqrt(dlx * dlx + dly * dly)
    // both legs must be unobstructed (an edge is a grid vertex; the
    // fixed 10 um shrink inside the walk handles the endpoints)
    if (sp_los(ex, ey, sx, sy) == false) { return SpEdge(found = 0, ex = ex, ey = ey, pd = 1.0e9) }
    if (sp_los(ex, ey, lx, ly) == false) { return SpEdge(found = 0, ex = ex, ey = ey, pd = 1.0e9) }
    return SpEdge(found = 1, ex = ex, ey = ey, pd = pd)
}

// OVER-THE-TOP candidate: the crest point of a run (a point ON the wall
// line, SP_HEDGE_H high) minimizes the 3D detour source->crest->listener
// over that run; both 2D legs must stay clear of other walls.
def sp_edge_try_top(sx, sy, sz, lx, ly, lz, ex, ey : float) : SpEdge {
    let dsx = ex - sx
    let dsy = ey - sy
    let dlx = ex - lx
    let dly = ey - ly
    let dz_s = SP_HEDGE_H - sz
    let dz_l = SP_HEDGE_H - lz
    let pd = sqrt(dsx * dsx + dsy * dsy + dz_s * dz_s) + sqrt(dlx * dlx + dly * dly + dz_l * dz_l)
    if (sp_los(ex, ey, sx, sy) == false) { return SpEdge(found = 0, ex = ex, ey = ey, pd = 1.0e9, ez = SP_HEDGE_H) }
    if (sp_los(ex, ey, lx, ly) == false) { return SpEdge(found = 0, ex = ex, ey = ey, pd = 1.0e9, ez = SP_HEDGE_H) }
    return SpEdge(found = 1, ex = ex, ey = ey, pd = pd, ez = SP_HEDGE_H)
}

// the TWO shortest DISTINCT edge paths (ADDENDUM #23): the near and far
// corners of a barrier (and its crest) are separate re-radiating
// arrivals; their powers add incoherently. A second equal-length edge
// is NOT dropped.
struct SpEdgePair {
    a : SpEdge = SpEdge(found = 0)
    b : SpEdge = SpEdge(found = 0)
    n : int = 0
}

def sp_edge_distinct(p, q : SpEdge) : bool {
    let dx = p.ex - q.ex
    let dy = p.ey - q.ey
    let dz = p.ez - q.ez
    return dx * dx + dy * dy + dz * dz > 1.0e-6
}

def sp_edge_offer(pair : SpEdgePair; cand : SpEdge) : SpEdgePair {
    if (cand.found == 0) { return pair }
    var a = pair.a
    var b = pair.b
    if (a.found == 0 || cand.pd < a.pd) {
        if (a.found == 1 && sp_edge_distinct(cand, a) && (b.found == 0 || a.pd < b.pd)) {
            b = a
        }
        a = cand
    } elif (sp_edge_distinct(cand, a) && (b.found == 0 || cand.pd < b.pd)) {
        b = cand
    }
    if (b.found == 1 && sp_edge_distinct(b, a) == false) { b = SpEdge(found = 0) }
    return SpEdgePair(a = a, b = b, n = (a.found == 1 ? 1 : 0) + (b.found == 1 ? 1 : 0))
}

def sp_find_edges(sx, sy, sz, lx, ly, lz : float) : SpEdgePair {
    var best = SpEdgePair(a = SpEdge(found = 0), b = SpEdge(found = 0), n = 0)
    if (sp_cw <= 0 || sp_ch <= 0) { return best }
    // the same shrunk segment walk sp_crossed_lines uses
    let dxs = lx - sx
    let dys = ly - sy
    let sl = sqrt(dxs * dxs + dys * dys)
    if (sl < 1.0e-5) { return best }
    let ux = dxs / sl * 1.0e-5
    let uy = dys / sl * 1.0e-5
    let x0 = sx + ux
    let y0 = sy + uy
    let x1 = lx - ux
    let y1 = ly - uy
    if (abs(x1 - x0) > 1.0e-6) {
        let denom = x1 - x0
        var xi = int(ceil(min(x0, x1)))
        let xie = int(floor(max(x0, x1)))
        while (xi <= xie) {
            let yy = y0 + (y1 - y0) * (float(xi) - x0) / denom
            let yi = int(floor(yy))
            if (yi >= 0 && yi <= sp_ch - 1 && sp_vw[sp_vi(xi, yi)] == 1) {
                // walk the run on this vertical line to its free ends
                var a = yi
                while (a - 1 >= 0 && sp_vw[sp_vi(xi, a - 1)] == 1) { a = a - 1 }
                var b = yi
                while (b + 1 <= sp_ch - 1 && sp_vw[sp_vi(xi, b + 1)] == 1) { b = b + 1 }
                best = sp_edge_offer(best, sp_edge_try(sx, sy, lx, ly, float(xi), float(a)))
                best = sp_edge_offer(best, sp_edge_try(sx, sy, lx, ly, float(xi), float(b + 1)))
                // crest: nearest point of the run to the source projection
                // (the run spans y = a..b+1: a..b are walled, b+1 is the
                // free line past the run end)
                var t = sy
                if (t < float(a)) { t = float(a) }
                if (t > float(b + 1)) { t = float(b + 1) }
                best = sp_edge_offer(best, sp_edge_try_top(sx, sy, sz, lx, ly, lz, float(xi), t))
            }
            xi = xi + 1
        }
    }
    if (abs(y1 - y0) > 1.0e-6) {
        let denom = y1 - y0
        var yi = int(ceil(min(y0, y1)))
        let yie = int(floor(max(y0, y1)))
        while (yi <= yie) {
            let xx = x0 + (x1 - x0) * (float(yi) - y0) / denom
            let xi = int(floor(xx))
            if (xi >= 0 && xi <= sp_cw - 1 && sp_hw[sp_hi(xi, yi)] == 1) {
                // walk the run on this horizontal line to its free ends
                var a = xi
                while (a - 1 >= 0 && sp_hw[sp_hi(a - 1, yi)] == 1) { a = a - 1 }
                var b = xi
                while (b + 1 <= sp_cw - 1 && sp_hw[sp_hi(b + 1, yi)] == 1) { b = b + 1 }
                best = sp_edge_offer(best, sp_edge_try(sx, sy, lx, ly, float(a), float(yi)))
                best = sp_edge_offer(best, sp_edge_try(sx, sy, lx, ly, float(b + 1), float(yi)))
                // crest: nearest point of the run to the source projection
                // (the run spans x = a..b+1: a..b are walled, b+1 is the
                // free line past the run end)
                var t = sx
                if (t < float(a)) { t = float(a) }
                if (t > float(b + 1)) { t = float(b + 1) }
                best = sp_edge_offer(best, sp_edge_try_top(sx, sy, sz, lx, ly, lz, t, float(yi)))
            }
            yi = yi + 1
        }
    }
    return best
}

// the MEAN FREE PATH of the local cavity (ADDENDUM #18): the mean
// first-bounce distance over the fixed ray fan, in meters - the
// physical driver of the ambient tail (decay, early-reflection delay,
// wet level) and of the wind shadowing
def public sp_openness_m(px, py : float) : float {
    var sum = 0.0
    var cnt = 0.0
    for (r in range(SP_RAYS)) {
        let ang = 6.28318530718 * (float(r) + 0.25 + 0.5 * float(r % 2)) / float(SP_RAYS)
        let h = sp_cast(px, py, cos(ang), sin(ang))
        if (h.t >= 0.0) {
            sum = sum + h.t
        } else {
            sum = sum + SP_MAX_PATH
        }
        cnt = cnt + 1.0
    }
    if (cnt <= 0.0) { return SP_MAX_PATH }
    return sum / cnt
}

// openness class from the mean free path: < 3 m tight, 3..8 m mid,
// > 8 m open
def public sp_openness(px, py : float) : int {
    let mean = sp_openness_m(px, py)
    if (mean < 3.0) { return 2 }
    if (mean > 8.0) { return 0 }
    return 1
}

// ---- continuous ambient physics (ADDENDUM #18): the cavity is a
// bundle of hedge reflections ~-3 dB each (kept ~ 0.5); RT60 = the
// number of bounces to lose 60 dB times the bounce interval mfp/343
def public sp_ambient_decay(m : float) : float {
    var rt = (60.0 / 3.0103) * (m / 343.0)
    if (rt < 0.10) { rt = 0.10 }
    if (rt > 1.2) { rt = 1.2 }
    return rt
}

// the first early reflection arrives after one mean free path
def public sp_ambient_delay(m : float) : float {
    return clamp(m / 343.0, 0.005, 0.06)
}

// the wet level sinks as the cavity opens (energy escapes into the
// forest); mB units of the I3DL2 space
def public sp_ambient_room(m : float) : float {
    return clamp(-600.0 - 200.0 * m, -2600.0, -800.0)
}

// foliage absorbs the tail highs harder where hedges are closer
// (tight cavity: strong HF cut; open: mild) - NOT the other way round
def public sp_ambient_roomhf(m : float) : float {
    return clamp(-700.0 - 400.0 * (8.0 - m), -2600.0, -700.0)
}

def public sp_ambient_dec_hf(m : float) : float {
    return clamp(0.4 + 0.05 * (m - 2.0), 0.4, 0.85)
}

// ---- forest air (ADDENDUM #18): the wind bed is shadowed by foliage -
// open clearings are windier and crisper; behind hedges only the far,
// dull wind is heard
def public sp_wind_gain(env : int) : float {
    // the bed was barely audible next to the new movement effects;
    // keep the open/forest/occluded ordering, raise the whole bed
    return env == 0 ? 0.35 : (env == 2 ? 0.09 : 0.20)
}

def public sp_wind_dull_share(env : int) : float {
    return env == 0 ? 0.1 : (env == 2 ? 0.85 : 0.45)
}

// how many wall lines the open segment a->b crosses (the straight shot
// is occluded by every hedge line between the source and the listener)
def sp_crossed_lines(ax, ay, bx, by : float; inclb : int) : int {
    if (sp_cw <= 0 || sp_ch <= 0) { return 0 }
    // shrink the endpoints a FIXED 10 um inward: keeps the samples off
    // the grid lines themselves while staying far below the 1 mm
    // incident-side probe offset (a proportional shrink would leap past
    // the struck wall on long legs)
    let dxs = bx - ax
    let dys = by - ay
    let sl = sqrt(dxs * dxs + dys * dys)
    if (sl < 1.0e-5) { return 0 }
    let ux = dxs / sl * 1.0e-5
    let uy = dys / sl * 1.0e-5
    let x0 = ax + ux
    let y0 = ay + uy
    let x1 = bx - ux
    let y1 = by - uy
    var cnt = 0
    if (abs(x1 - x0) > 1.0e-6) {
        let xa = min(x0, x1)
        let xb = max(x0, x1)
        let denom = x1 - x0
        var xi = int(ceil(xa))
        let xie = int(floor(xb))
        while (xi <= xie) {
            if (inclb == 1 || (xi >= 1 && xi <= sp_cw - 1)) {
                let yy = y0 + (y1 - y0) * (float(xi) - x0) / denom
                let yi = int(floor(yy))
                if (yi >= 0 && yi <= sp_ch - 1) {
                    if (sp_vw[sp_vi(xi, yi)] == 1) { cnt = cnt + 1 }
                }
            }
            xi = xi + 1
        }
    }
    if (abs(y1 - y0) > 1.0e-6) {
        let ya = min(y0, y1)
        let yb = max(y0, y1)
        let denom = y1 - y0
        var yi = int(ceil(ya))
        let yie = int(floor(yb))
        while (yi <= yie) {
            if (inclb == 1 || (yi >= 1 && yi <= sp_ch - 1)) {
                let xx = x0 + (x1 - x0) * (float(yi) - y0) / denom
                let xi = int(floor(xx))
                if (xi >= 0 && xi <= sp_cw - 1) {
                    if (sp_hw[sp_hi(xi, yi)] == 1) { cnt = cnt + 1 }
                }
            }
            yi = yi + 1
        }
    }
    return cnt
}

// publish the AGGREGATED diffuse returns (one quiet tail entry per
// bounce depth): the energy the hedges scattered away, summed over all
// rays, normalized for peak-vs-total (SP_DIFFUSE_NORM); always released
// AFTER the direct voice of the same event
def sp_publish_tail(name : string; pos : float3; ddist, direct_db, anchor, bright : float; aclf, achf, alegs, acnt : float3) {
    var dfd = int(ddist / SP_SOUND * SP_FPS + 0.5)
    if (dfd < 1) { dfd = 1 }
    for (d in range(3)) {
        let m = float(d + 1)
        var al = aclf.x
        var ah = achf.x
        var lg = alegs.x
        var cn = acnt.x
        if (d == 1) {
            al = aclf.y
            ah = achf.y
            lg = alegs.y
            cn = acnt.y
        } elif (d == 2) {
            al = aclf.z
            ah = achf.z
            lg = alegs.z
            cn = acnt.z
        }
        if (cn > 0.0 && (al + ah) > 1.0e-12) {
            let tlf = 10.0 * log10(al / SP_DIFFUSE_NORM)
            let thf = 10.0 * log10(ah / SP_DIFFUSE_NORM)
            let arrival = sp_total_db(tlf, thf)
            // the diffuse tail obeys the same audibility gate as echoes
            if (arrival < SP_ARRIVAL_FLOOR) { continue }
            let rel = arrival - direct_db
            var gain = anchor * pow(10.0, rel / 20.0)
            if (gain < 0.02) { continue }
            if (gain > 0.9) { gain = 0.9 }
            let meanleg = lg / cn
            var fd = int(meanleg / SP_SOUND * SP_FPS + 0.5)
            if (fd <= dfd) { fd = dfd + 1 }
            // dull by the tail's OWN band content: HF deficit beyond the
            // timbre tilt (specular hedge deltas do not apply here)
            let tilt0 = sp_band_hf_db(bright) - sp_band_lf_db(bright)
            let dull = tilt0 - (thf - tlf) > SP_DULL_DB ? 1 : 0
            push(sp_q_frame, sp_now + fd)
            push(sp_q_name, name)
            push(sp_q_gain, gain)
            push(sp_q_x, pos.x)
            push(sp_q_y, pos.y)
            push(sp_q_z, pos.z)
            // bounces 5..7 mark diffuse tails (1..3 are specular, 0 the
            // direct); keeps the flat schema without a new array
            push(sp_q_bounces, int(d + 5))
            push(sp_q_path, meanleg)
            push(sp_q_lfg, clamp(gain * pow(10.0, (tlf - arrival) / 20.0), 0.0, 0.9))
            push(sp_q_hfg, clamp(gain * pow(10.0, (thf - arrival) / 20.0), 0.0, 0.9))
            push(sp_q_scale, sp_event_scale)
            push(sp_q_dull, dull)
            push(sp_q_rev, 0)
            sp_diffuse = sp_diffuse + 1
        }
    }
}

// a spatial one-shot event: the direct 3D voice is dispatched by the
// sfx layer; this traces the echo schedule (nothing plays from here)
// ONE diffracted arrival (ADDENDUM #23): evaluate an edge/crest path
// (Maekawa loss + pinna at the re-radiation point) and, when audible,
// return everything the scheduler needs. Queueing stays in the caller
// so both distinct edges can be pushed in a deterministic order.
struct SpDfr {
    has : int = 0
    g : float = 0.0
    db : float = 0.0
    lfg : float = 0.0
    hfg : float = 0.0
    dull : int = 0
    pd : float = 0.0
    ex : float = 0.0
    ey : float = 0.0
    ez : float = 0.0
}

def sp_dfr_eval(name : string; pos : float3; lx, ly, c_yaw, s_yaw, ddist, ddist3d, source_db : float; e : SpEdge) : SpDfr {
    var d = SpDfr(has = 0)
    if (e.found == 0) { return d }
    let db = source_db
    let bright = sfx_bright_of(name)
    // a crest detour uses the 3D direct distance (short range)
    let base = e.ez > 0.0 ? ddist3d : ddist
    let delta = e.pd - base
    // delta -> 0 IS the shadow boundary: the loss approaches its
    // ~4.8 dB floor there - that is the whole smooth-transition
    // point, so tiny detours must NOT be skipped
    if (delta <= 1.0e-4) { return d }
    let ilf = sp_diff_lf_db(delta)
    let ihf = sp_diff_hf_db(delta)
    // hugging the edge (<= 0.15 m) makes the edge bearing meaningless -
    // the arrival uses the source position, for BOTH the voice position
    // and the pinna bearing
    var bex = e.ex
    var bey = e.ey
    let hdx = e.ex - lx
    let hdy = e.ey - ly
    if (sqrt(hdx * hdx + hdy * hdy) <= 0.15) {
        bex = pos.x
        bey = pos.y
    }
    let bdx = bex - lx
    let bdy = bey - ly
    let bd = sqrt(bdx * bdx + bdy * bdy)
    var cbe = 0.0
    if (bd > 1.0e-6) { cbe = (bdx * c_yaw + bdy * s_yaw) / bd }
    let pinna_e = sp_pinna_hf_db(cbe)
    let flf = db + sp_band_lf_db(bright) - sp_spread_db(e.pd) - sp_air_lf_db(e.pd) - ilf
    let fhf = db + sp_band_hf_db(bright) - sp_spread_db(e.pd) - sp_air_hf_db(bright, e.pd) - ihf - pinna_e
    let ftot = sp_total_db(flf, fhf)
    if (ftot < SP_ARRIVAL_FLOOR) { return d }
    let fg = clamp(0.9 * pow(10.0, (ftot - db) / 20.0), 0.0, 0.9)
    if (fg < 0.02) { return d }
    d.has = 1
    d.g = fg
    d.db = ftot
    d.lfg = clamp(0.9 * pow(10.0, (flf - db) / 20.0), 0.0, 0.9)
    d.hfg = clamp(0.9 * pow(10.0, (fhf - db) / 20.0), 0.0, 0.9)
    d.dull = sp_air_hf_db(bright, e.pd) - sp_air_lf_db(e.pd) + ihf - ilf + pinna_e > SP_DULL_DB ? 1 : 0
    d.pd = e.pd
    d.ex = bex
    d.ey = bey
    d.ez = e.ez > 0.0 ? e.ez : pos.z
    return d
}

def sp_dfr_push(name : string; d : SpDfr) {
    var fd = int(d.pd / SP_SOUND * SP_FPS + 0.5)
    if (fd < 1) { fd = 1 }
    push(sp_q_frame, sp_now + fd)
    push(sp_q_name, name)
    push(sp_q_gain, d.g)
    push(sp_q_x, d.ex)
    push(sp_q_y, d.ey)
    push(sp_q_z, d.ez)
    push(sp_q_bounces, 0)
    push(sp_q_path, d.pd)
    push(sp_q_lfg, d.lfg)
    push(sp_q_hfg, d.hfg)
    push(sp_q_scale, sp_event_scale)
    push(sp_q_dull, d.dull)
    push(sp_q_rev, 1)
}

def public sp_source_scale(name : string; source_db : float) : float {
    // the clip is normalized: the playback amplitude must carry the
    // square root of the acoustic-power ratio to its nominal level.
    // This is the force -> sound link, not an arbitrary volume knob.
    let nominal = sfx_db_of(name)
    return clamp(pow(10.0, (source_db - nominal) / 20.0), 0.0, 8.0)
}

def public sp_event_level(name : string; pos : float3; source_db : float) {
    sp_events = sp_events + 1
    let db = source_db
    let bright = sfx_bright_of(name)
    sp_event_scale = sp_source_scale(name, db)
    sp_direct_scale = sp_event_scale
    let lx = sp_head.x
    let ly = sp_head.y
    let ddx = pos.x - lx
    let ddy = pos.y - ly
    let ddist = sqrt(ddx * ddx + ddy * ddy)
    // pinna front-back cue: highs are shadowed from behind the head
    let c_yaw = cos(sp_yaw)
    let s_yaw = sin(sp_yaw)
    var csd = 0.0
    if (ddist > 1.0e-6) { csd = (ddx * c_yaw + ddy * s_yaw) / ddist }
    let pinna = sp_pinna_hf_db(csd)
    // the direct path (computed for EVERY spatial event, loud or quiet):
    // band levels with air and foliage transmission -> the playback plan
    let nlines = sp_crossed_lines(pos.x, pos.y, lx, ly, 0)
    let occl = sp_occlude_db(nlines)
    let occl_hf = sp_occlude_hf_db(nlines)
    let dlf0 = db + sp_band_lf_db(bright) - sp_spread_db(ddist) - sp_air_lf_db(ddist)
    let dhf0 = db + sp_band_hf_db(bright) - sp_spread_db(ddist) - sp_air_hf_db(bright, ddist) - pinna
    let direct_db = sp_total_db(dlf0, dhf0)
    sp_direct_db = sp_total_db(dlf0 - occl, dhf0 - occl_hf)
    // the echo/tail anchor: the UNOCCLUDED direct playback level - an
    // echo whose last leg has clear line of sight must not inherit the
    // source's occlusion penalty
    let anchor = clamp(0.9 * pow(10.0, (direct_db - db) / 20.0), 0.02, 0.9)
    sp_direct_occluded = nlines > 0 ? 1 : 0
    // the direct voice plays at its physical arrival level
    sp_direct_gain = clamp(0.9 * pow(10.0, (sp_direct_db - db) / 20.0), 0.02, 0.9)
    // extra HF deficit (air + foliage beyond the timbre tilt) dulls the
    // timbre: the muffled clip variant plays instead of the clear one
    sp_direct_dull = (nlines > 0 || sp_air_hf_db(bright, ddist) - sp_air_lf_db(ddist) + pinna > SP_DULL_DB) ? 1 : 0
    sp_direct_lfg = clamp(0.9 * pow(10.0, (dlf0 - occl - db) / 20.0), 0.02, 0.9)
    sp_direct_hfg = clamp(0.9 * pow(10.0, (dhf0 - occl_hf - db) / 20.0), 0.02, 0.9)
    // the local acoustic environment (fills for every spatial event)
    sp_direct_m = sp_openness_m(pos.x, pos.y)
    sp_direct_env = sp_openness(pos.x, pos.y)
    // EDGE DIFFRACTION (ADDENDUM #20): behind an obstacle the sound also
    // BENDS around the run's free ends - a second direct arrival with a
    // longer path and a delta-dependent, frequency-weighted insertion
    // loss (lows bend better). The heard level is the louder of the
    // through-foliage transmission and the edge detour; both arrivals
    // play when audible. Near the shadow boundary the diffracted path
    // wins and the clear->occluded step shrinks from ~9.7 dB to ~5 dB.
    var dfr1 = SpDfr(has = 0)
    var dfr2 = SpDfr(has = 0)
    let ddist3d = sqrt(ddist * ddist + (pos.z - sp_head.z) * (pos.z - sp_head.z))
    if (nlines > 0) {
        // BOTH distinct edge paths (near corner / far corner / crest)
        let pair = sp_find_edges(pos.x, pos.y, pos.z, lx, ly, sp_head.z)
        dfr1 = sp_dfr_eval(name, pos, lx, ly, c_yaw, s_yaw, ddist, ddist3d, db, pair.a)
        dfr2 = sp_dfr_eval(name, pos, lx, ly, c_yaw, s_yaw, ddist, ddist3d, db, pair.b)
    }
    // the transmitted direct is queued with its own (transmission) plan
    sp_enqueue_direct(name, pos, ddist)
    // the diffracted arrivals follow (longer paths - later frames)
    if (dfr1.has == 1) { sp_dfr_push(name, dfr1) }
    if (dfr2.has == 1) { sp_dfr_push(name, dfr2) }
    // the plan fields reflect what is actually HEARD: the louder of the
    // transmitted direct and the INCOHERENT SUM of the edge arrivals
    if (dfr1.has == 1 || dfr2.has == 1) {
        var ag = sqrt(dfr1.g * dfr1.g + dfr2.g * dfr2.g)
        var alfg = sqrt(dfr1.lfg * dfr1.lfg + dfr2.lfg * dfr2.lfg)
        var ahfg = sqrt(dfr1.hfg * dfr1.hfg + dfr2.hfg * dfr2.hfg)
        if (ag > 0.9) { ag = 0.9 }
        if (alfg > 0.9) { alfg = 0.9 }
        if (ahfg > 0.9) { ahfg = 0.9 }
        if (ag > sp_direct_gain && alfg > 0.0 && ahfg > 0.0) {
            sp_direct_gain = ag
            sp_direct_lfg = alfg
            sp_direct_hfg = ahfg
            sp_direct_db = sp_total_db(db + 20.0 * log10(alfg / 0.9), db + 20.0 * log10(ahfg / 0.9))
            let tilt0 = sp_band_hf_db(bright) - sp_band_lf_db(bright)
            sp_direct_dull = tilt0 - 20.0 * log10(ahfg / alfg) > SP_DULL_DB ? 1 : 0
        }
    }
    if (db < SP_DB_ECHO_THRESHOLD) {
        sp_skipped_quiet = sp_skipped_quiet + 1
        return
    }
    // candidate flats (index-aligned)
    var cx : array<float>
    var cy : array<float>
    var cg : array<float>
    var cf : array<int>
    var cb : array<int>
    var cp : array<float>
    var clf : array<float>
    var chf : array<float>
    var cd : array<int>
    resize(cx, 0)
    resize(cy, 0)
    resize(cg, 0)
    resize(cf, 0)
    resize(cb, 0)
    resize(cp, 0)
    resize(clf, 0)
    resize(chf, 0)
    resize(cd, 0)
    // stratified fan (deterministic): every second ray is offset half a
    // step - kills the angular aliasing a uniform fan has on the
    // axis-aligned wall grid
    var aclf = float3(0., 0., 0.)
    var achf = float3(0., 0., 0.)
    var alegs = float3(0., 0., 0.)
    var acnt = float3(0., 0., 0.)
    for (r in range(SP_RAYS)) {
        let ang = 6.28318530718 * (float(r) + 0.25 + 0.5 * float(r % 2)) / float(SP_RAYS)
        var dx = cos(ang)
        var dy = sin(ang)
        var px = pos.x
        var py = pos.y
        var plen = 0.0
        var nb = 0
        for (s in range(SP_MAX_STEPS)) {
            let h = sp_cast(px, py, dx, dy)
            if (h.t < 0.0) { break }
            let ht = h.t
            let hhx = h.hx
            let hhy = h.hy
            plen = plen + ht
            nb = nb + 1
            // the return leg to the listener (shared by the diffuse
            // accumulation and the echo candidate below)
            let ex = hhx - lx
            let ey = hhy - ly
            let leg = sqrt(ex * ex + ey * ey)
            // DIFFUSE RETURN (energy conservation): the scattered part of
            // the bounce energy comes back from all directions; per ray,
            // the return leg crosses (leg) meters of air
            // the diffuse return at bounce nb carries the scattered part
            // of the energy that SURVIVED the previous nb-1 bounces
            let kprior_lf = pow(sp_hedge_kept_lf(bright), float(nb - 1))
            let kprior_hf = pow(sp_hedge_kept_hf(bright), float(nb - 1))
            let scat_lf_db = 10.0 * log10(sp_hedge_sc_lf(bright) * kprior_lf)
            let scat_hf_db = 10.0 * log10(sp_hedge_sc_hf(bright) * kprior_hf)
            let inc_lf = db + sp_band_lf_db(bright) - sp_spread_db(plen) - sp_air_lf_db(plen)
            let inc_hf = db + sp_band_hf_db(bright) - sp_spread_db(plen) - sp_air_hf_db(bright, plen)
            let nleg = sp_crossed_lines(hhx - dx * 0.001, hhy - dy * 0.001, lx, ly, 1)
            let ret_lf = inc_lf + scat_lf_db - sp_spread_db(leg) - sp_air_lf_db(leg) - sp_occlude_db(nleg)
            let ret_hf = inc_hf + scat_hf_db - sp_spread_db(leg) - sp_air_hf_db(bright, leg) - sp_occlude_hf_db(nleg)
            if (nb == 1) {
                aclf.x = aclf.x + pow(10.0, ret_lf / 10.0)
                achf.x = achf.x + pow(10.0, ret_hf / 10.0)
                alegs.x = alegs.x + plen + leg
                acnt.x = acnt.x + 1.0
            } elif (nb == 2) {
                aclf.y = aclf.y + pow(10.0, ret_lf / 10.0)
                achf.y = achf.y + pow(10.0, ret_hf / 10.0)
                alegs.y = alegs.y + plen + leg
                acnt.y = acnt.y + 1.0
            } elif (nb == 3) {
                aclf.z = aclf.z + pow(10.0, ret_lf / 10.0)
                achf.z = achf.z + pow(10.0, ret_hf / 10.0)
                alegs.z = alegs.z + plen + leg
                acnt.z = acnt.z + 1.0
            }
            // candidate echo: ...bounces... -> this wall -> listener
            if (leg > 1.0e-3 && sp_los(hhx - dx * 0.001, hhy - dy * 0.001, lx, ly)) {
                // GLOSSY SPECULAR LOBE: a true echo requires the REFLECTED
                // direction to point at the listener; off-axis hits are
                // diffuse only (their scattered energy is already counted)
                let rdx = h.axis == 0 ? -dx : dx
                let rdy = h.axis == 0 ? dy : -dy
                let cs = -(rdx * ex + rdy * ey) / leg
                if (cs > 0.0) {
                let total = plen + leg
                let lobe = sp_spec_lobe_db(cs)
                let pdx = hhx - lx
                let pdy = hhy - ly
                var cbp = 0.0
                if (leg > 1.0e-6) { cbp = (pdx * c_yaw + pdy * s_yaw) / leg }
                let pinna_b = sp_pinna_hf_db(cbp)
                let elf = db + sp_band_lf_db(bright) - sp_spread_db(total) - float(nb) * sp_hedge_lf_db(bright) - sp_air_lf_db(total) - lobe
                let ehf = db + sp_band_hf_db(bright) - sp_spread_db(total) - float(nb) * sp_hedge_hf_db(bright) - sp_air_hf_db(bright, total) - lobe - pinna_b
                let arrival = sp_total_db(elf, ehf)
                if (arrival >= SP_ARRIVAL_FLOOR) {
                    // anchor: THIS event's direct playback gain - an echo
                    // physically quieter than the direct must PLAY quieter
                    let rel = arrival - direct_db
                    var gain = anchor * pow(10.0, rel / 20.0)
                    if (gain > 0.9) { gain = 0.9 }
                    // per-band gains relative to the full-band echo gain
                    var glf = gain * pow(10.0, (elf - arrival) / 20.0)
                    var ghf = gain * pow(10.0, (ehf - arrival) / 20.0)
                    if (glf > 0.9) { glf = 0.9 }
                    if (ghf > 0.9) { ghf = 0.9 }
                    if (glf < 0.0) { glf = 0.0 }
                    if (ghf < 0.0) { ghf = 0.0 }
                    // extra HF deficit from bounces and air dulls the timbre
                    let dull = (float(nb) * (sp_hedge_hf_db(bright) - sp_hedge_lf_db(bright)) + (sp_air_hf_db(bright, total) - sp_air_lf_db(total)) + pinna_b) > SP_DULL_DB ? 1 : 0
                    var fd = int(total / SP_SOUND * SP_FPS + 0.5)
                    if (fd < 1) { fd = 1 }
                    // a physically inaudible echo is DROPPED, never
                    // boosted up to a floor (+12 dB of phantom echo);
                    // the ray itself continues normally
                    if (gain >= 0.02) {
                        push(cx, hhx)
                        push(cy, hhy)
                        push(cg, gain)
                        push(cf, sp_now + fd)
                        push(cb, nb)
                        push(cp, total)
                        push(clf, glf)
                        push(chf, ghf)
                        push(cd, dull)
                    }
                }
                }
            }
            if (nb >= SP_MAX_BOUNCE || plen > SP_MAX_PATH) { break }
            // specular reflection and continue the ray
            if (h.axis == 0) { dx = -dx } else { dy = -dy }
            px = hhx + dx * 1.0e-4
            py = hhy + dy * 1.0e-4
        }
    }
    sp_publish(name, pos.z, cx, cy, cg, cf, cb, cp, clf, chf, cd)
    sp_publish_tail(name, pos, ddist, direct_db, anchor, bright, aclf, achf, alegs, acnt)
    delete cx
    delete cy
    delete cg
    delete cf
    delete cb
    delete cp
    delete clf
    delete chf
    delete cd
}

// legacy/static spatial event: the clip's passport level is the force
// level, so its playback scale stays exactly 1 (bit-compatible goldens)
def public sp_event(name : string; pos : float3) {
    sp_event_level(name, pos, sfx_db_of(name))
}
