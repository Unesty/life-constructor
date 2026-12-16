options gen2
// ------------------------------------------------------------------------
// OneTri sound effects - PLAN ADDENDUM #11, refined by ADDENDUM #12
// ("realistic, pleasant, similar loudness"). The game previously had
// ONLY the narrator voice lines (engine/sound.das, rule R8 - that stack
// is UNTOUCHED by this module); there were no effects at all. This
// layer adds short synthesized one-shots (shoot, hit, boom, hurt,
// graze, wave, catch, miss, win fanfare, ui click, water splash, maze
// chime):
//   - pure logic + deterministic synthesis (project xorshift noise, no
//     device here), 22050 Hz mono, every clip tiny (<= ~1 s);
//   - realism: layered voices - a swept tone with a slight DETUNE,
//     filtered-noise textures with a GLIDING cutoff, bell partials
//     (inharmonic, faster-decaying upper partials), sub-bass content
//     in the boom, bubbles in the splash, a strike noise in the chime;
//   - pleasantness: 3-6 ms attacks (nothing clicks at sample 0), soft
//     saturation, and a small Schroeder space (3 parallel combs + an
//     allpass, per-clip wet mix) so nothing sounds bone-dry;
//   - SIMILAR LOUDNESS: every clip is normalized to the same RMS
//     target (with a peak ceiling) and fades its tail out - the
//     selftest asserts the spread (max/min RMS < 1.6);
//   - sfx_play(name) ALWAYS records the trigger (sfx_last/counts/total)
//     so the headless selftests can assert the exact wiring, then hands
//     the clip to the dispatch hook: silent on the null backend, the
//     dasAudio mixer on the desktop (audio_out.das sets it up);
//   - triggers never touch the simulation - POLYCHECK and the goldens
//     are unaffected by design.
// ------------------------------------------------------------------------

require math

let SFX_RATE = 22050

var sfx_cache : table<string; array<float>>
var sfx_last = ""
var sfx_total = 0
var sfx_counts : table<string; int>
var sfx_dispatch : function<(name : string) : void> = @@sfx_silent
var sfx_nseed : uint = 0x9e3779b9u

// ---- forest air (ADDENDUM #18): a deterministic 4-second wind loop -
// white noise through a one-pole lowpass under two slow gust LFOs.
// The "dull" variant is the same loop with the highs rolled off (two
// extra passes); the playback crossfades between them by the local
// openness (engine/space.das sp_wind_*). Synthesis saves/restores the
// noise seed, so the result is order-independent.
let SFX_WIND_FRAMES = 88200
var sfx_wind_cache : table<string; array<float>>

def sfx_wind_normalize(var pcm : array<float>) {
    var sum2 = 0.0
    for (i in range(length(pcm))) { sum2 += pcm[i] * pcm[i] }
    let rms = sqrt(sum2 / float(length(pcm) > 0 ? length(pcm) : 1))
    if (rms > 1.0e-9) {
        let g = 0.075 / rms
        for (i in range(length(pcm))) { pcm[i] = pcm[i] * g }
    }
    for (i in range(length(pcm))) {
        if (pcm[i] > 0.45) { pcm[i] = 0.45 }
        if (pcm[i] < -0.45) { pcm[i] = -0.45 }
    }
}

def public sfx_wind_pcm : array<float> {
    if (key_exists(sfx_wind_cache, "clear") == false) {
        var w : array<float>
        resize(w, 0)
        let saved = sfx_nseed
        sfx_nseed = 0x5718d3a1u
        let a = 0.113
        var lp = 0.0
        for (i in range(SFX_WIND_FRAMES)) {
            let t = float(i)
            let gust = 0.58 + 0.42 * sin(6.2831853 * 0.09 * t / 22050.0) * sin(6.2831853 * 0.021 * t / 22050.0 + 1.3)
            lp = lp + a * (sfx_noise() * 1.6 - lp)
            push(w, lp * gust)
        }
        sfx_nseed = saved
        sfx_wind_normalize(w)
        sfx_wind_cache["clear"] <- w
    }
    var out : array<float>
    resize(out, length(sfx_wind_cache["clear"]))
    for (i in range(length(sfx_wind_cache["clear"]))) {
        out[i] = sfx_wind_cache["clear"][i]
    }
    return <- out
}

def public sfx_wind_dull_pcm : array<float> {
    if (key_exists(sfx_wind_cache, "dull") == false) {
        var w = sfx_wind_pcm()
        let a = 0.10
        for (p in range(2)) {
            var y = 0.0
            for (i in range(length(w))) {
                y = y + a * (w[i] - y)
                w[i] = y
            }
        }
        sfx_wind_normalize(w)
        sfx_wind_cache["dull"] <- w
    }
    var out : array<float>
    resize(out, length(sfx_wind_cache["dull"]))
    for (i in range(length(sfx_wind_cache["dull"]))) {
        out[i] = sfx_wind_cache["dull"][i]
    }
    return <- out
}

// ---- physical voice passport (ADDENDUM #13): nominal real-world
// source loudness (dB SPL at 1 m) and spectral brightness (0 = dark/
// bassy, 1 = bright). The echo planner (engine/space.das) computes its
// physics from these numbers; the clips themselves stay normalized.
// Force-driven contacts may pass a different source level to
// sp_event_level; the passport is then only the reference for the
// amplitude ratio (ADDENDUM #31).
var sfx_db_tbl : table<string; float>
var sfx_bright_tbl : table<string; float>
var sfx_phys_ready = false

def sfx_fill_phys {
    if (sfx_phys_ready) { return }
    sfx_db_tbl["click"] = 70.0
    sfx_db_tbl["shoot"] = 112.0
    sfx_db_tbl["hit"] = 106.0
    sfx_db_tbl["boom"] = 126.0
    sfx_db_tbl["hurt"] = 96.0
    sfx_db_tbl["graze"] = 84.0
    sfx_db_tbl["catch"] = 92.0
    sfx_db_tbl["miss"] = 82.0
    sfx_db_tbl["wave"] = 76.0
    sfx_db_tbl["winfx"] = 108.0
    sfx_db_tbl["splash"] = 100.0
    sfx_db_tbl["chime"] = 110.0
    // maze locomotion (ADDENDUM #29): reference levels for the
    // normalized clips. ADDENDUM #31 derives the actual level from the
    // mechanical force, so these are passports, not fixed volumes.
    sfx_db_tbl["step"] = 78.0
    sfx_db_tbl["scrape"] = 88.0
    sfx_db_tbl["thud"] = 102.0
    sfx_bright_tbl["click"] = 0.5
    sfx_bright_tbl["shoot"] = 0.75
    sfx_bright_tbl["hit"] = 0.6
    sfx_bright_tbl["boom"] = 0.15
    sfx_bright_tbl["hurt"] = 0.4
    sfx_bright_tbl["graze"] = 0.8
    sfx_bright_tbl["catch"] = 0.55
    sfx_bright_tbl["miss"] = 0.45
    sfx_bright_tbl["wave"] = 0.2
    sfx_bright_tbl["winfx"] = 0.7
    sfx_bright_tbl["splash"] = 0.3
    sfx_bright_tbl["chime"] = 0.95
    sfx_bright_tbl["step"] = 0.25
    sfx_bright_tbl["scrape"] = 0.45
    sfx_bright_tbl["thud"] = 0.4
    sfx_phys_ready = true
}

def public sfx_db_of(name : string) : float {
    sfx_fill_phys()
    if (key_exists(sfx_db_tbl, name)) { return sfx_db_tbl[name] }
    return 80.0
}

def public sfx_bright_of(name : string) : float {
    sfx_fill_phys()
    if (key_exists(sfx_bright_tbl, name)) { return sfx_bright_tbl[name] }
    return 0.5
}

def sfx_silent(name : string) {
    // null backend / no device: the trigger is still recorded
}

// deterministic noise (project xorshift, maze-style)
def sfx_noise : float {
    sfx_nseed ^= sfx_nseed << 13
    sfx_nseed ^= sfx_nseed >> 17
    sfx_nseed ^= sfx_nseed << 5
    return float(sfx_nseed & 0x00ffffffu) / 8388608.0 - 1.0
}

// soft saturation: keeps the peaks gentle instead of a hard digital clip
def sfx_soft(x : float) : float {
    return x / (1.0 + (x < 0.0 ? -x : x) * 0.45)
}

// one-pole lowpass coefficient for a cutoff in Hz
def sfx_lp_c(fc : float) : float {
    let c = 6.2831853 * fc / float(SFX_RATE)
    return c < 1.0 ? c : 1.0
}

// a swept tone with a slight detune partner (movement/warmth), an
// exponential decay and a 4 ms attack so nothing clicks at sample 0
def sfx_tone2(var pcm : array<float>; f0, f1, dur, amp, decay, det, mix : float) {
    var q1 = 0.0
    var q2 = 0.0
    let n = int(dur * float(SFX_RATE))
    for (i in range(n)) {
        let t = float(i) / float(SFX_RATE)
        let f = f0 + (f1 - f0) * (t / dur)
        q1 += 6.2831853 * f / float(SFX_RATE)
        q2 += 6.2831853 * (f + det) / float(SFX_RATE)
        var env = exp(-t * decay) * amp
        if (t < 0.004) { env *= t / 0.004 }
        let s = sin(q1) + mix * sin(q2)
        push(pcm, sfx_soft(s * env / (1.0 + mix)))
    }
}

// noise through two one-pole lowpasses; the difference is a wide band
// under the cutoff, which GLIDES fc0 -> fc1 (air/water/impact textures)
def sfx_burst(var pcm : array<float>; dur, amp, decay, fc0, fc1 : float) {
    var y  = 0.0
    var yl = 0.0
    let n = int(dur * float(SFX_RATE))
    for (i in range(n)) {
        let t = float(i) / float(SFX_RATE)
        let fc = fc0 + (fc1 - fc0) * (t / dur)
        y  += sfx_lp_c(fc) * (sfx_noise() - y)
        yl += sfx_lp_c(fc * 0.28) * (sfx_noise() - yl)
        var env = exp(-t * decay) * amp
        if (t < 0.003) { env *= t / 0.003 }
        push(pcm, sfx_soft((y - yl) * env))
    }
}

// a bell strike: partial 1 rings longest, the upper partials decay
// progressively faster (realism), amplitudes fall towards the top
def sfx_bell4(var pcm : array<float>; f, dur, amp, decay : float; p2, a2, p3, a3, p4, a4 : float) {
    var q1 = 0.0
    var q2 = 0.0
    var q3 = 0.0
    var q4 = 0.0
    let n = int(dur * float(SFX_RATE))
    for (i in range(n)) {
        let t = float(i) / float(SFX_RATE)
        q1 += 6.2831853 * f / float(SFX_RATE)
        q2 += 6.2831853 * f * p2 / float(SFX_RATE)
        q3 += 6.2831853 * f * p3 / float(SFX_RATE)
        q4 += 6.2831853 * f * p4 / float(SFX_RATE)
        let s = sin(q1) * exp(-t * decay) + a2 * sin(q2) * exp(-t * decay * 1.5) + a3 * sin(q3) * exp(-t * decay * 2.2) + a4 * sin(q4) * exp(-t * decay * 3.0)
        var env = amp
        if (t < 0.005) { env *= t / 0.005 }
        push(pcm, sfx_soft(s * env))
    }
}

// a kalimba-like note (mellow partial set) entering after `delay` seconds
def sfx_note(var pcm : array<float>; f, dur, delay, amp, decay : float) {
    let gap = int(delay * float(SFX_RATE))
    for (i in range(gap)) { push(pcm, 0.0) }
    sfx_bell4(pcm, f, dur, amp, decay, 2.0, 0.32, 3.01, 0.14, 4.16, 0.06)
}

// a gap of silence (staggered arpeggios)
def sfx_gap(var pcm : array<float>; dur : float) {
    let gap = int(dur * float(SFX_RATE))
    for (i in range(gap)) { push(pcm, 0.0) }
}

// three bells ringing SIMULTANEOUSLY (the fanfare's final chord):
// each voice is synthesized apart, then mixed and softly limited
def sfx_chord3(var pcm : array<float>; f0, f1, f2, dur, amp, decay : float) {
    var a : array<float>
    var b : array<float>
    var c : array<float>
    resize(a, 0)
    resize(b, 0)
    resize(c, 0)
    sfx_bell4(a, f0, dur, amp, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    sfx_bell4(b, f1, dur, amp * 0.85, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    sfx_bell4(c, f2, dur, amp * 0.72, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    for (i in range(length(a))) {
        push(pcm, sfx_soft(a[i] + b[i] + c[i]))
    }
    delete a
    delete b
    delete c
}

// a true overlapping arpeggio: four bell voices mixed at absolute
// starts k*step (each voice synthesized apart, then mixed)
def sfx_arp4(var pcm : array<float>; f0, f1, f2, f3, ndur, step, amp, decay : float) {
    var v0 : array<float>
    var v1 : array<float>
    var v2 : array<float>
    var v3 : array<float>
    resize(v0, 0)
    resize(v1, 0)
    resize(v2, 0)
    resize(v3, 0)
    sfx_bell4(v0, f0, ndur, amp, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    sfx_bell4(v1, f1, ndur, amp, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    sfx_bell4(v2, f2, ndur, amp, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    sfx_bell4(v3, f3, ndur, amp * 1.1, decay, 2.0, 0.3, 3.01, 0.12, 4.16, 0.05)
    let l0 = length(v0)
    let l1 = length(v1)
    let l2 = length(v2)
    let l3 = length(v3)
    let o1 = int(step * float(SFX_RATE))
    let o2 = o1 * 2
    let o3 = o1 * 3
    let total = o3 + l3
    for (i in range(total)) {
        var s = 0.0
        if (i < l0) { s += v0[i] }
        if (i >= o1 && i - o1 < l1) { s += v1[i - o1] }
        if (i >= o2 && i - o2 < l2) { s += v2[i - o2] }
        if (i >= o3 && i - o3 < l3) { s += v3[i - o3] }
        push(pcm, sfx_soft(s))
    }
    delete v0
    delete v1
    delete v2
    delete v3
}

// a small Schroeder space: 3 parallel feedback combs + one allpass,
// mixed wet - everything sounds a bit less bone-dry (per-clip mix)
def sfx_reverb(var pcm : array<float>; mix : float) {
    let n = length(pcm)
    if (n < 1000 || mix <= 0.0) { return }
    let D1 = 655
    let D2 = 818
    let D3 = 990
    let DA = 142
    let FB = 0.66
    var acc : array<float>
    resize(acc, n)
    for (i in range(n)) { acc[i] = 0.0 }
    for (d in [D1, D2, D3]) {
        var buf : array<float>
        resize(buf, n)
        for (i in range(n)) {
            let back = i >= d ? buf[i - d] : 0.0
            buf[i] = pcm[i] + FB * back
            acc[i] = acc[i] + buf[i]
        }
        delete buf
    }
    var ap : array<float>
    resize(ap, n)
    for (i in range(n)) { ap[i] = 0.0 }
    for (i in range(n)) {
        let xd = i >= DA ? acc[i - DA] : 0.0
        let yd = i >= DA ? ap[i - DA] : 0.0
        ap[i] = xd + 0.5 * yd - 0.5 * acc[i]
    }
    delete acc
    for (i in range(n)) {
        pcm[i] = pcm[i] * (1.0 - mix) + ap[i] * mix
    }
    delete ap
}

// a smooth knee limiter: linear below 0.75, asymptote 1.0 above
def sfx_lim(x : float) : float {
    let a = x < 0.0 ? -x : x
    if (a <= 0.75) { return x }
    let over = (a - 0.75) / 0.75
    let comp = 0.75 + 0.25 * over / (1.0 + over)
    return x < 0.0 ? -comp : comp
}

// SIMILAR LOUDNESS: trim the quiet tail, normalize to the same RMS
// target (the knee limiter holds the peak, so peaky voices reach the
// target too), then fade the tail so nothing stops mid-air
def sfx_balance(var pcm : array<float>) {
    let n = length(pcm)
    if (n == 0) { return }
    // trim trailing near-silence (keeps reverb tails from diluting RMS)
    let minlen = int(float(SFX_RATE) * 0.05)
    var endi = n
    while (endi > minlen) {
        let a = pcm[endi - 1] < 0.0 ? -pcm[endi - 1] : pcm[endi - 1]
        if (a >= 0.015) { break }
        endi = endi - 1
    }
    if (endi < n) { resize(pcm, endi) }
    let m = length(pcm)
    var sum2 = 0.0
    for (i in range(m)) { sum2 += pcm[i] * pcm[i] }
    let rms = sqrt(sum2 / float(m))
    if (rms < 0.0001) { return }
    let g = 0.155 / rms
    for (i in range(m)) {
        pcm[i] = sfx_lim(pcm[i] * g)
    }
    let fn = int(float(SFX_RATE) * 0.03)
    for (i in range(fn)) {
        let k = float(i) / float(fn)
        pcm[m - 1 - i] = pcm[m - 1 - i] * k
    }
}

def sfx_render(name : string) {
    var pcm : array<float>
    resize(pcm, 0)
    if (name == "click") {
        // a soft felt tick: bright micro-burst + a tiny tone
        sfx_burst(pcm, 0.010, 0.80, 200.0, 4500.0, 1800.0)
        sfx_tone2(pcm, 1500.0, 1150.0, 0.05, 0.50, 70.0, 4.0, 0.3)
        sfx_reverb(pcm, 0.10)
    } elif (name == "shoot") {
        // an energy shot: detuned falling tone + a noise puff + a sub
        sfx_tone2(pcm, 950.0, 235.0, 0.16, 0.85, 24.0, 7.0, 0.35)
        sfx_burst(pcm, 0.060, 0.50, 40.0, 3200.0, 900.0)
        sfx_tone2(pcm, 150.0, 70.0, 0.09, 0.60, 22.0, 2.0, 0.2)
        sfx_reverb(pcm, 0.12)
    } elif (name == "hit") {
        // an impact: noise body + thump + a metallic tick
        sfx_burst(pcm, 0.130, 0.90, 26.0, 1300.0, 500.0)
        sfx_tone2(pcm, 160.0, 88.0, 0.13, 0.70, 20.0, 3.0, 0.25)
        sfx_bell4(pcm, 2093.0, 0.05, 0.35, 90.0, 2.756, 0.2, 5.404, 0.08, 1.0, 0.0)
        sfx_reverb(pcm, 0.14)
    } elif (name == "boom") {
        // the boss goes down: crack + sub sweep + rumble
        sfx_burst(pcm, 0.014, 0.95, 160.0, 5000.0, 3000.0)
        sfx_tone2(pcm, 150.0, 38.0, 0.55, 1.0, 5.2, 2.0, 0.2)
        sfx_burst(pcm, 0.620, 0.60, 6.0, 260.0, 90.0)
        sfx_reverb(pcm, 0.20)
    } elif (name == "hurt") {
        // an angry dual-sweep drop + a short impact
        sfx_tone2(pcm, 320.0, 112.0, 0.24, 0.80, 9.5, 11.0, 0.5)
        sfx_burst(pcm, 0.050, 0.45, 60.0, 2200.0, 700.0)
        sfx_reverb(pcm, 0.13)
    } elif (name == "graze") {
        // an airy swish past the hull
        sfx_burst(pcm, 0.065, 0.80, 42.0, 5200.0, 2600.0)
        sfx_tone2(pcm, 1650.0, 1240.0, 0.05, 0.25, 65.0, 3.0, 0.3)
        sfx_reverb(pcm, 0.10)
    } elif (name == "catch") {
        // two mellow kalimba notes going up
        sfx_note(pcm, 660.0, 0.16, 0.0, 0.80, 13.0)
        sfx_note(pcm, 990.0, 0.20, 0.10, 0.80, 11.0)
        sfx_reverb(pcm, 0.15)
    } elif (name == "miss") {
        // a woody low thunk
        sfx_tone2(pcm, 190.0, 92.0, 0.26, 0.85, 12.0, 3.0, 0.25)
        sfx_burst(pcm, 0.050, 0.50, 55.0, 900.0, 350.0)
        sfx_reverb(pcm, 0.13)
    } elif (name == "wave") {
        // the wave-clear jingle: C5-E5-G5 bells
        sfx_note(pcm, 523.0, 0.20, 0.0, 0.85, 8.5)
        sfx_note(pcm, 659.0, 0.20, 0.10, 0.85, 8.5)
        sfx_note(pcm, 784.0, 0.30, 0.20, 0.90, 7.5)
        sfx_reverb(pcm, 0.18)
    } elif (name == "winfx") {
        // the fanfare: a true overlapping arpeggio up to C6 + a chord
        sfx_arp4(pcm, 523.0, 659.0, 784.0, 1046.0, 0.18, 0.09, 0.80, 8.5)
        sfx_gap(pcm, 0.07)
        sfx_chord3(pcm, 523.0, 659.0, 784.0, 0.55, 0.55, 4.2)
        sfx_reverb(pcm, 0.20)
    } elif (name == "splash") {
        // water: a body with a falling cutoff + deterministic bubbles
        sfx_burst(pcm, 0.240, 0.95, 10.0, 3400.0, 500.0)
        for (k in range(7)) {
            let fb = 320.0 + (sfx_noise() * 0.5 + 0.5) * 480.0
            sfx_gap(pcm, 0.006 + float(k) * 0.007)
            sfx_tone2(pcm, fb, fb * 0.7, 0.022, 0.35, 32.0, 0.0, 0.0)
        }
        sfx_reverb(pcm, 0.16)
    } elif (name == "chime") {
        // the maze-win bell: a strike + a long inharmonic ring
        sfx_bell4(pcm, 880.0, 1.05, 0.90, 3.2, 2.0, 0.5, 2.92, 0.22, 4.2, 0.1)
        sfx_burst(pcm, 0.008, 0.60, 250.0, 6000.0, 3500.0)
        sfx_reverb(pcm, 0.22)
    } elif (name == "step") {
        // a soft boot on moss/stone: low body + a short dark scuff
        sfx_burst(pcm, 0.075, 0.80, 32.0, 1100.0, 260.0)
        sfx_tone2(pcm, 125.0, 72.0, 0.085, 0.55, 26.0, 2.0, 0.2)
        sfx_reverb(pcm, 0.08)
    } elif (name == "scrape") {
        // cloth/boot grazing a hedge: a rough band of noise whose
        // cutoff falls as the contact drags
        sfx_burst(pcm, 0.170, 0.90, 16.0, 2600.0, 650.0)
        sfx_burst(pcm, 0.055, 0.55, 38.0, 4300.0, 1200.0)
        sfx_tone2(pcm, 250.0, 175.0, 0.13, 0.28, 30.0, 8.0, 0.4)
        sfx_reverb(pcm, 0.06)
    } elif (name == "thud") {
        // a body-check against a hedge/wall: heavy low thump + short
        // woody knock, deliberately longer and darker than "hit"
        sfx_burst(pcm, 0.200, 1.00, 14.0, 750.0, 120.0)
        sfx_tone2(pcm, 115.0, 46.0, 0.22, 0.95, 15.0, 2.0, 0.25)
        sfx_bell4(pcm, 165.0, 0.10, 0.25, 45.0, 2.0, 0.10, 3.0, 0.05, 1.0, 0.0)
        sfx_reverb(pcm, 0.14)
    } else {
        // unknown name: a short neutral tick so a typo stays audible
        sfx_tone2(pcm, 1000.0, 1000.0, 0.04, 0.25, 60.0, 0.0, 0.0)
        sfx_reverb(pcm, 0.10)
    }
    sfx_balance(pcm)
    sfx_cache[name] <- pcm
}

def sfx_warm_all {
    let names = ["click", "shoot", "hit", "boom", "hurt", "graze",
                 "catch", "miss", "wave", "winfx", "splash", "chime",
                 "step", "scrape", "thud"]
    for (nm in names) {
        if (key_exists(sfx_cache, nm) == false) {
            sfx_render(nm)
        }
        // the muffled variant too (ADDENDUM #14): the first distant or
        // occluded voice must never stall on synthesis
        sfx_pcm_dull(nm)
    }
    // the forest air loops (ADDENDUM #18)
    sfx_wind_pcm()
    sfx_wind_dull_pcm()
}

// a copy for the device layer (play_sound_from_pcm consumes the array)
def sfx_pcm(name : string) : array<float> {
    var out : array<float>
    if (key_exists(sfx_cache, name) == false) {
        sfx_render(name)
    }
    resize(out, length(sfx_cache[name]))
    for (i in range(length(sfx_cache[name]))) {
        out[i] = sfx_cache[name][i]
    }
    return <- out
}

// ---- muffled variant (ADDENDUM #14): the same clip with the highs
// rolled off (two one-pole passes, fc ~900 Hz). Distant and occluded
// sources sound DULL, not just quieter: air and foliage eat the high
// band first. Normalized to the same RMS - the level physics lives in
// engine/space.das, the timbre physics lives here.
var sfx_dull_cache : table<string; array<float>>

def public sfx_pcm_dull(name : string) : array<float> {
    if (key_exists(sfx_dull_cache, name) == false) {
        var src = sfx_pcm(name)
        let a = 0.2324           // one-pole coefficient, fc ~900 Hz @ 22050
        for (p in range(2)) {
            var y = 0.0
            for (i in range(length(src))) {
                y = y + a * (src[i] - y)
                src[i] = y
            }
        }
        // normalize over the FULL length (no tail trim: the filtered
        // tail is quieter and trimming would change the clip length;
        // loudness parity with the clear variant is what the band
        // playback gains assume)
        var sum2 = 0.0
        for (i in range(length(src))) { sum2 += src[i] * src[i] }
        let rms = sqrt(sum2 / float(length(src) > 0 ? length(src) : 1))
        if (rms > 1.0e-6) {
            let g = 0.155 / rms
            for (i in range(length(src))) { src[i] = src[i] * g }
        }
        sfx_dull_cache[name] <- src
    }
    var out : array<float>
    resize(out, length(sfx_dull_cache[name]))
    for (i in range(length(sfx_dull_cache[name]))) {
        out[i] = sfx_dull_cache[name][i]
    }
    return <- out
}

// per-voice mix trim: the clips are RMS-normalized to one level, so
// the trim is what keeps footsteps under the louder events while the
// wall scrape and body-check stay clearly audible. Pure data, safe for
// the headless tests; the audio glue applies it to the voice volume.
def public sfx_mix_trim(name : string) : float {
    if (name == "step") { return 0.70 }
    if (name == "scrape") { return 0.95 }
    if (name == "thud") { return 1.0 }
    return 1.0
}

def sfx_play(name : string) {
    if (key_exists(sfx_counts, name) == false) {
        sfx_counts[name] = 0
    }
    sfx_counts[name] = sfx_counts[name] + 1
    sfx_total = sfx_total + 1
    sfx_last = name
    sfx_at = false
    sfx_dispatch(name)
}

// spatial one-shot (ADDENDUM #13): same counters, but the dispatch
// knows the world position - the audio layer plays it 3D (head-relative
// HRTF) and the acoustics planner traces its echoes
var sfx_at_pos = float3(0.)
var sfx_at = false

def public sfx_play_at(name : string; pos : float3) {
    if (key_exists(sfx_counts, name) == false) {
        sfx_counts[name] = 0
    }
    sfx_counts[name] = sfx_counts[name] + 1
    sfx_total = sfx_total + 1
    sfx_last = name
    sfx_at_pos = pos
    sfx_at = true
    sfx_dispatch(name)
}
