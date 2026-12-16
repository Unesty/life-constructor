options gen2
// ------------------------------------------------------------------------
// OneTri shmup mode - the full endless-survival loop, evolved from the
// 2022 core (requirement R6). STILL ONE POLYGON PER FRAME: draw cycles
// ship, enemies, pickups, bullets, pulse ring, boss - one of them each
// frame (slot round-robin). Text stays the 1-px-per-frame trace (wave
// intro / wave clear / gameover scans); spawns pause while a scan
// traces, so nothing falls undrawn.
// Enemy types (enum ShEnemyType):
//   drone    - the classic 2022 diver (red, 14 px, 1 hp, 100 pts)
//   weaver   - strong sway (orange, 13 px, 2 hp, 250 pts)
//   tank     - slow, big, no sway (purple, 22 px, 3 hp, 400 pts)
//   gunner   - aims and fires at the ship (yellow, 15 px, 2 hp, 300 pts,
//              flashes white ~0.35 s before firing); from tier 2 fires a
//              tight aimed PAIR (+0.12 rad)
//   splitter - teal diver, 17 px, 2 hp, 300 pts; on death splits into
//              two fast splinters flying apart (+/- 85 px/s drift)
//   splinter - pink 9 px, 1 hp, 50 pts, no sway, never drops, never fires
// All types may carry horizontal drift (sh_evx) on top of their sway.
// Waves (enum WaveKind): every 5th wave is a boss; the rest cycle five
// kinds: 1 V formation, 2 sine columns, 3 mixed (drones + gunners),
// 4 rush, 5 pincer (two columns converge from the top corners with
// +/-105 px/s drift). tier = (wave-1)/4 scales count/speed/gunners.
// The first wave intro scan reads "WAVE 1  SPACE=PULSE" (control hint).
// Power-ups (enum ShPower), dropped by kills (splinters never drop;
// tank/splitter 34%, others 22%; then 35% spread / 45% shield / 20%
// life): they fall at 90 px/s, up to 6 on screen, picked up in a 30 px
// radius.
//   shield - absorbs the next hit (bullet, ram or boss body); a second
//            shield while active converts to +150 score
//   spread - 8 s of three-way fire: the 2022 core gun stays untouched
//            (0.22 s, 560 px/s, cap 8); side shots leave at +/-0.20 rad,
//            same speed, and the while-guard keeps the array bounded
//            (cap 8/20 before the pushes)
//   life   - +1 life (cap 5); at the cap it converts to +500 score
// Graze chain: a graze within 1.5 s of the previous one raises the chain
// (cap 8); each graze scores 25 * chain (2022 base graze value kept).
// Pulse (panic button, SPACE): 1 charge on entry, +1 per boss kill, cap
// 3, 0.55 s ring of 320 px around the ship. Converts enemy bullets into
// score sparks (+10 each), deals 1 damage to enemies and 2 to the boss.
// Works even while a scan traces (nothing moves then, nothing missed).
// Boss: 84 px body + a spinning 40 px core (two draw slots), hp
// 30 + 6 per boss tier (2026-09-12 #2, user: boss HP must be PLENTIFUL
// - the fight is a marathon, not a sprint), three phases: aimed fan
// (3/3/4, 180-230 px/s, every 1.4/1.15/1.0 s), phase 2 adds a
// telegraphed radial ring burst (7/9 bullets, 140/155 px/s, every
// 3.6/2.8 s), phase 3 enrages (one-shot scan) and summons drones
// (every 6 s, cap 4); the body is a ram hazard (60 px). Tuned EASIER
// (2026-09-12, user: the boss was too hard) and PROVEN BEATABLE by the
// speed-limited dodge autopilot (st_shmup_boss_clear) through all
// three phases with lives to spare.
// White flash on hit, blink before bursts, 3000 pts, +1 life (cap 5),
// +1 pulse charge, praise voice on kill (same narrator, alternating).
// Scoring: kills by type, graze 25 * chain (once per entity, 40 px ring),
// wave clear +100*wave. Lives 3 (max 5), inv 1.5 s white blink (2022),
// shield hit 0.5 s. ENEMY BULLETS DEAL HALF DAMAGE (2026-09-12 #2,
// user: "пулям надо уменьшить урон"): two bullet hits cost one life -
// the first hit only wounds (0.5 s invulnerability so the second can
// land), the second takes the life (1.5 s inv). Rams and the boss body
// still cost the WHOLE life (and clear the wound); the shield absorbs
// a whole hit as before. Player bullet damage is untouched.
// Core 2022 constants unchanged: fire 0.22 s, bullet
// speed 560, bullet cap 8, bullet-enemy r^2 400, enemy-ship r^2 784
// (tank 1100), sway sin(t*3+phase)*40*dt for drones.
// BUG AUDIT (2026-09-12, "ищи ещё подобные баги"): the bullet loop used
// to run the boss overlap check even after the bullet had just hit an
// enemy and been removed - with the last bullet in flight that read
// sh_bx[0] on an EMPTY array (runtime abort with the boss alive) and on
// a non-empty array it tested an already-consumed bullet's position.
// Fixed with the bullet_gone flag: the boss check runs only for a bullet
// that survived the enemy pass. Regression: st_shmup_more.
// ------------------------------------------------------------------------
require math
require ../engine/api.das
require ../engine/pixfont.das
require ../engine/sfx.das
require ../game/game_shared.das
require ../game/catch_sim.das
require ../game/tts.das

// ---- enums (user directive: no unclear ints)
enum ShEnemyType {
    drone
    weaver
    tank
    gunner
    splitter
    splinter
}

enum WaveKind {
    v_form
    sine_columns
    mixed_sweep
    rush
    pincer
}

enum ShPower {
    shield
    spread
    life
}

var sh_bx : array<float>
var sh_by : array<float>
var sh_bvx : array<float>
var sh_bvy : array<float>
var sh_ex : array<float>
var sh_ey : array<float>
var sh_ev : array<float>
var sh_evx : array<float>
var sh_eph : array<float>
var sh_et : array<ShEnemyType>
var sh_ehp : array<int>
var sh_eft : array<float>
var sh_eg : array<int>
var sh_ebx : array<float>
var sh_eby : array<float>
var sh_ebvx : array<float>
var sh_ebvy : array<float>
var sh_ebg : array<int>
var sh_pux : array<float>
var sh_puy : array<float>
var sh_put : array<ShPower>
var sh_pup : array<float>
var sq_t : array<float>
var sq_ty : array<ShEnemyType>
var sq_x : array<float>
var sq_vy : array<float>
var sq_vx : array<float>
var sq_ph : array<float>
var sq_i = 0
var sh_kills = 0
var sh_grazes = 0
var sh_spawned = 0
var sh_time = 0.0
var sh_di = 0
var sh_fire_t = 0.0
var sh_inv_t = -99.0
var sh_wave = 1
var sh_tier = 0
var sh_clearing = false
var sh_clear_t = 0.0
var sh_boss_pending = false
var sh_boss_t = -99.0
var sh_boss_on = false
var sh_boss_hp = 0
var sh_boss_mhp = 0
var sh_boss_x = 640.0
var sh_boss_y = 130.0
var sh_boss_ft = 0.0
var sh_bflash = 0.0
var sh_praise_alt = 0
var sh_scan_t = -1.0
var sh_boss_ring_t = -99.0
var sh_boss_add_t = -99.0
var sh_boss_phase_seen = 0
// v3 state
var sh_chain = 0
var sh_chain_t = -99.0
var sh_shield = 0
var sh_spread_t = -99.0
var sh_pulse_charges = 1
var sh_pulse_t = -99.0
var sh_pulse_key = false
// half-damage wound buffer: 1 = the next enemy bullet takes the life
var sh_hurt = 0

def remove_bullet(i : int) {
    let bl = length(sh_bx) - 1
    sh_bx[i] = sh_bx[bl]
    sh_by[i] = sh_by[bl]
    sh_bvx[i] = sh_bvx[bl]
    sh_bvy[i] = sh_bvy[bl]
    resize(sh_bx, bl)
    resize(sh_by, bl)
    resize(sh_bvx, bl)
    resize(sh_bvy, bl)
}

def remove_enemy(j : int) {
    let el = length(sh_ex) - 1
    sh_ex[j] = sh_ex[el]
    sh_ey[j] = sh_ey[el]
    sh_ev[j] = sh_ev[el]
    sh_evx[j] = sh_evx[el]
    sh_eph[j] = sh_eph[el]
    sh_et[j] = sh_et[el]
    sh_ehp[j] = sh_ehp[el]
    sh_eft[j] = sh_eft[el]
    sh_eg[j] = sh_eg[el]
    resize(sh_ex, el)
    resize(sh_ey, el)
    resize(sh_ev, el)
    resize(sh_evx, el)
    resize(sh_eph, el)
    resize(sh_et, el)
    resize(sh_ehp, el)
    resize(sh_eft, el)
    resize(sh_eg, el)
}

def remove_enemy_bullet(i : int) {
    let el = length(sh_ebx) - 1
    sh_ebx[i] = sh_ebx[el]
    sh_eby[i] = sh_eby[el]
    sh_ebvx[i] = sh_ebvx[el]
    sh_ebvy[i] = sh_ebvy[el]
    sh_ebg[i] = sh_ebg[el]
    resize(sh_ebx, el)
    resize(sh_eby, el)
    resize(sh_ebvx, el)
    resize(sh_ebvy, el)
    resize(sh_ebg, el)
}

def remove_pickup(i : int) {
    let el = length(sh_pux) - 1
    sh_pux[i] = sh_pux[el]
    sh_puy[i] = sh_puy[el]
    sh_put[i] = sh_put[el]
    sh_pup[i] = sh_pup[el]
    resize(sh_pux, el)
    resize(sh_puy, el)
    resize(sh_put, el)
    resize(sh_pup, el)
}

def sh_enemy_hp(t : ShEnemyType) : int {
    if (t == ShEnemyType.weaver || t == ShEnemyType.gunner || t == ShEnemyType.splitter) { return 2 }
    if (t == ShEnemyType.tank) { return 3 }
    return 1
}

def sh_enemy_score(t : ShEnemyType) : int {
    if (t == ShEnemyType.weaver) { return 250 }
    if (t == ShEnemyType.tank) { return 400 }
    if (t == ShEnemyType.gunner) { return 300 }
    if (t == ShEnemyType.splitter) { return 300 }
    if (t == ShEnemyType.splinter) { return 50 }
    return 100
}

def sh_gun_period : float {
    var p = 2.2 - float(sh_tier) * 0.15
    if (p < 1.2) { p = 1.2 }
    return p
}

// cycles the five kinds over the NON-boss waves (every 5th wave is a
// boss): w = 1,2,3,4,6,7,8,9,11... -> v,sine,mixed,rush,pincer,repeat
def sh_wave_kind(w : int) : WaveKind {
    var k = (w - 1) - (w - 1) / 5
    k = k % 5
    if (k == 0) { return WaveKind.v_form }
    if (k == 1) { return WaveKind.sine_columns }
    if (k == 2) { return WaveKind.mixed_sweep }
    if (k == 3) { return WaveKind.rush }
    return WaveKind.pincer
}

def spawn_enemy(t : ShEnemyType; x, vy, vx, ph : float) {
    push(sh_ex, x)
    push(sh_ey, -20.0)
    push(sh_ev, vy)
    push(sh_evx, vx)
    push(sh_eph, ph)
    push(sh_et, t)
    push(sh_ehp, sh_enemy_hp(t))
    push(sh_eft, time_now + 0.9)
    push(sh_eg, 0)
    sh_spawned++
}

def spawn_splinter(x, y, vx : float) {
    // splinters are born AT the splitter (not at the top): full push,
    // no spawn_enemy helper
    push(sh_ex, x)
    push(sh_ey, y)
    push(sh_ev, 170.0)
    push(sh_evx, vx)
    push(sh_eph, 0.0)
    push(sh_et, ShEnemyType.splinter)
    push(sh_ehp, 1)
    push(sh_eft, time_now + 99.0)
    push(sh_eg, 0)
    sh_spawned++
}

def fire_enemy_bullet(x, y, vx, vy : float) {
    if (length(sh_ebx) >= 24) {
        remove_enemy_bullet(0)
    }
    push(sh_ebx, x)
    push(sh_eby, y)
    push(sh_ebvx, vx)
    push(sh_ebvy, vy)
    push(sh_ebg, 0)
}

def sh_try_drop(t : ShEnemyType; x, y : float) {
    // one PRNG roll per kill (tank/splitter are heavier), then the type
    // roll: 35% spread / 45% shield / 20% life
    if (t == ShEnemyType.splinter) { return }
    let chance = (t == ShEnemyType.tank || t == ShEnemyType.splitter) ? 0.34 : 0.22
    if (rndf() >= chance) { return }
    let r2 = rndf()
    var pt = ShPower.spread
    if (r2 >= 0.80) { pt = ShPower.life } elif (r2 >= 0.35) { pt = ShPower.shield }
    if (length(sh_pux) >= 6) {
        remove_pickup(0)
    }
    push(sh_pux, x)
    push(sh_puy, y)
    push(sh_put, pt)
    push(sh_pup, rndf() * 6.2831853)
}

def sh_graze_now {
    // 2022 base value 25, multiplied by the chain (cap 8)
    sh_grazes++
    sfx_play("graze")
    if (time_now - sh_chain_t <= 1.5) {
        sh_chain = sh_chain + 1
    } else {
        sh_chain = 1
    }
    if (sh_chain > 8) { sh_chain = 8 }
    sh_chain_t = time_now
    score = score + 25 * sh_chain
}

def sh_kill_enemy(ej : int) {
    let t = sh_et[ej]
    let kx = sh_ex[ej]
    let ky = sh_ey[ej]
    sh_kills++
    score = score + sh_enemy_score(t)
    sfx_play("hit")
    if (t == ShEnemyType.splitter) {
        spawn_splinter(kx - 10.0, ky, 85.0)
        spawn_splinter(kx + 10.0, ky, -85.0)
    }
    sh_try_drop(t, kx, ky)
    remove_enemy(ej)
}

def sh_kill_boss {
    sh_boss_on = false
    sh_kills++
    score = score + 3000
    sfx_play("boom")
    if (lives < 5) { lives = lives + 1 }
    if (sh_pulse_charges < 3) { sh_pulse_charges = sh_pulse_charges + 1 }
    if (sh_praise_alt == 0) {
        say("praise1")
        sh_praise_alt = 1
    } else {
        say("praise2")
        sh_praise_alt = 0
    }
}

def start_wave(w : int) {
    sh_wave = w
    sh_tier = (w - 1) / 4
    resize(sq_t, 0)
    resize(sq_ty, 0)
    resize(sq_x, 0)
    resize(sq_vy, 0)
    resize(sq_vx, 0)
    resize(sq_ph, 0)
    sq_i = 0
    sh_boss_pending = false
    sh_boss_t = -99.0
    let t0 = time_now + 0.4
    if (w % 5 == 0) {
        sh_boss_pending = true
        build_scan("BOSS!", -1, 260, 5, false)
    } else {
        let kind = sh_wave_kind(w)
        var n = 6 + sh_tier * 2
        if (n > 16) { n = 16 }
        var sp = 130.0 + float(sh_tier) * 30.0
        if (sp > 300.0) { sp = 300.0 }
        var frac = 0.25 + float(sh_tier) * 0.1
        if (frac > 0.5) { frac = 0.5 }
        if (kind == WaveKind.v_form) {
            // formation V of drones (a weaver at tier 1+)
            for (i in range(n)) {
                var col = float(i) - float(n - 1) * 0.5
                var et = ShEnemyType.drone
                if (sh_tier > 0 && (i % 4) == 3) { et = ShEnemyType.weaver }
                push(sq_t, t0 + float(i) * 0.35)
                push(sq_ty, et)
                push(sq_x, 640.0 + col * 90.0)
                push(sq_vy, sp)
                push(sq_vx, 0.0)
                push(sq_ph, rndf() * 6.2831853)
            }
        } elif (kind == WaveKind.sine_columns) {
            // sine columns: phased drones and weavers
            for (i in range(n)) {
                var col = i % 4
                var et = (i % 3) == 2 ? ShEnemyType.weaver : ShEnemyType.drone
                push(sq_t, t0 + float(i / 4) * 0.9 + float(col) * 0.15)
                push(sq_ty, et)
                push(sq_x, 200.0 + float(col) * 290.0)
                push(sq_vy, sp * 0.9)
                push(sq_vx, 0.0)
                push(sq_ph, float(col) * 1.1)
            }
        } elif (kind == WaveKind.mixed_sweep) {
            // mixed sweep: drones + gunners
            for (i in range(n)) {
                var et = rndf() < frac ? ShEnemyType.gunner : ShEnemyType.drone
                push(sq_t, t0 + float(i) * 0.5)
                push(sq_ty, et)
                push(sq_x, 80.0 + rndf() * 1120.0)
                push(sq_vy, sp * 0.85)
                push(sq_vx, 0.0)
                push(sq_ph, rndf() * 6.2831853)
            }
        } elif (kind == WaveKind.rush) {
            // rush: fast weavers and drones
            for (i in range(n)) {
                var et = (i % 2) == 0 ? ShEnemyType.weaver : ShEnemyType.drone
                push(sq_t, t0 + float(i) * 0.28)
                push(sq_ty, et)
                push(sq_x, 80.0 + rndf() * 1120.0)
                push(sq_vy, sp * 1.35)
                push(sq_vx, 0.0)
                push(sq_ph, rndf() * 6.2831853)
            }
        } else {
            // pincer: two columns dive from the top corners and converge
            // on the middle (horizontal drift); gunners join at tier 1+
            for (i in range(n)) {
                var left = (i % 2) == 0
                var et = (sh_tier > 0 && (i % 3) == 2) ? ShEnemyType.gunner : ShEnemyType.drone
                push(sq_t, t0 + float(i) * 0.45)
                push(sq_ty, et)
                push(sq_x, left ? 90.0 + float(i) * 24.0 : 1190.0 - float(i) * 24.0)
                push(sq_vy, sp * 0.6)
                push(sq_vx, left ? 105.0 : -105.0)
                push(sq_ph, rndf() * 6.2831853)
            }
        }
        // the wave banner shows ONCE per game (wave 1); later levels
        // start silently - no repeated "WAVE n" at every level start
        if (w == 1) {
            build_scan("W1 SPACE=PULSE", -1, 260, 5, false)
        }
    }
    sh_scan_t = 0.0
    scan_on = scan_n > 0
}

def reset_shmup {
    score = 0
    lives = 3
    sh_kills = 0
    sh_grazes = 0
    sh_spawned = 0
    sh_time = 0.0
    sh_di = 0
    sh_fire_t = time_now
    sh_inv_t = -99.0
    sh_clearing = false
    sh_clear_t = 0.0
    sh_boss_on = false
    sh_boss_hp = 0
    sh_boss_mhp = 0
    sh_bflash = 0.0
    sh_boss_ring_t = -99.0
    sh_boss_add_t = -99.0
    sh_boss_phase_seen = 0
    sh_praise_alt = 0
    sh_chain = 0
    sh_chain_t = -99.0
    sh_shield = 0
    sh_spread_t = -99.0
    sh_pulse_charges = 1
    sh_pulse_t = -99.0
    sh_pulse_key = false
    sh_hurt = 0
    resize(sh_bx, 0)
    resize(sh_by, 0)
    resize(sh_bvx, 0)
    resize(sh_bvy, 0)
    resize(sh_ex, 0)
    resize(sh_ey, 0)
    resize(sh_ev, 0)
    resize(sh_evx, 0)
    resize(sh_eph, 0)
    resize(sh_et, 0)
    resize(sh_ehp, 0)
    resize(sh_eft, 0)
    resize(sh_eg, 0)
    resize(sh_ebx, 0)
    resize(sh_eby, 0)
    resize(sh_ebvx, 0)
    resize(sh_ebvy, 0)
    resize(sh_ebg, 0)
    resize(sh_pux, 0)
    resize(sh_puy, 0)
    resize(sh_put, 0)
    resize(sh_pup, 0)
    start_wave(1)
}

def sh_boss_phase : int {
    if (sh_boss_on == false) { return 0 }
    let r = float(sh_boss_hp) / float(sh_boss_mhp)
    if (r > 0.66) { return 1 }
    if (r > 0.33) { return 2 }
    return 3
}

def sh_pulse_active : bool {
    return time_now - sh_pulse_t < 0.55
}

// the panic ring: converts enemy bullets into sparks, hurts everything.
// Runs BEFORE the scan gate, so it also fires while the sim is frozen.
def sh_handle_pulse(vx, vy : float) {
    if (sh_pulse_key == false) { return }
    sh_pulse_key = false
    if (sh_pulse_charges <= 0 || time_now < sh_pulse_t + 0.55) { return }
    sh_pulse_charges = sh_pulse_charges - 1
    sh_pulse_t = time_now
    // enemy bullets -> score sparks (+10 each)
    var wi = length(sh_ebx) - 1
    while (wi >= 0) {
        var ddx = sh_ebx[wi] - vx
        var ddy = sh_eby[wi] - vy
        if (ddx * ddx + ddy * ddy < 102400.0) {
            score = score + 10
            remove_enemy_bullet(wi)
        }
        wi = wi - 1
    }
    // enemies take 1 damage (a splitter dies and splits as usual)
    var fi = length(sh_ex) - 1
    while (fi >= 0) {
        var ddx = sh_ex[fi] - vx
        var ddy = sh_ey[fi] - vy
        if (ddx * ddx + ddy * ddy < 102400.0) {
            sh_ehp[fi] = sh_ehp[fi] - 1
            if (sh_ehp[fi] <= 0) {
                sh_kill_enemy(fi)
            }
        }
        fi = fi - 1
    }
    // the boss takes 2 (generous: the 84 px body counts into the ring)
    if (sh_boss_on) {
        var ddx = sh_boss_x - vx
        var ddy = sh_boss_y - vy
        if (ddx * ddx + ddy * ddy < 109456.0) {   // 320^2 + 84^2: the body counts in
            sh_boss_hp = sh_boss_hp - 2
            sh_bflash = 0.2
            if (sh_boss_hp <= 0) {
                sh_kill_boss()
            }
        }
    }
}

def update_shmup(dt : float; ship : float2) {
    let SW = float(I3.scr_w())
    let SH = float(I3.scr_h())
    // wave/boss scans end on their own (1 px per frame; every letter is
    // traced scan_pass_n times, so the whole line takes scan_total
    // frames); the title scan cycles forever by design, the shmup ones
    // must not. While a scan draws, the whole simulation freezes - no
    // unseen deaths from bullets flying during the text.
    if (sh_scan_t >= 0.0 && scan_on) {
        sh_scan_t = sh_scan_t + dt
        if (sh_scan_t >= float(scan_total) / 60.0) {
            scan_on = false
            sh_scan_t = -1.0
        }
    }
    let vx = ship.x
    let vy = ship.y
    if (scan_on) { return }
    sh_time = sh_time + dt
    // the pulse fires only in live play (during a scan the field is
    // frozen and the ring could not be seen); a press held during a
    // scan is buffered - sh_pulse_key stays set and fires the moment
    // the scan ends (main.das OR-accumulates the key)
    sh_handle_pulse(vx, vy)
    // the 2022 autofire; the spread power adds two side shots at the
    // same cadence and speed (the core gun constants stay untouched)
    if (time_now >= sh_fire_t) {
        sh_fire_t = time_now + 0.22
        let cap = time_now < sh_spread_t ? 20 : 8
        while (length(sh_bx) >= cap) {
            remove_bullet(0)
        }
        push(sh_bx, vx)
        push(sh_by, vy - 18.0)
        push(sh_bvx, 0.0)
        push(sh_bvy, -560.0)
        sfx_play("shoot")
        if (time_now < sh_spread_t) {
            push(sh_bx, vx)
            push(sh_by, vy - 18.0)
            push(sh_bvx, 111.0)
            push(sh_bvy, -548.0)
            push(sh_bx, vx)
            push(sh_by, vy - 18.0)
            push(sh_bvx, -111.0)
            push(sh_bvy, -548.0)
        }
    }
    // player bullets
    var bi = length(sh_bx) - 1
    while (bi >= 0) {
        sh_bx[bi] = sh_bx[bi] + sh_bvx[bi] * dt
        sh_by[bi] = sh_by[bi] + sh_bvy[bi] * dt
        if (sh_by[bi] < -20.0 || sh_bx[bi] < -20.0 || sh_bx[bi] > SW + 20.0) {
            remove_bullet(bi)
        }
        bi = bi - 1
    }
    // wave flow: spawns pause while a scan traces
    if (scan_on == false) {
        var alive_cap = 4 + sh_tier
        if (alive_cap > 8) { alive_cap = 8 }
        while (sq_i < length(sq_t) && time_now >= sq_t[sq_i] && length(sh_ex) < alive_cap) {
            spawn_enemy(sq_ty[sq_i], sq_x[sq_i], sq_vy[sq_i], sq_vx[sq_i], sq_ph[sq_i])
            sq_i = sq_i + 1
        }
        if (sh_boss_pending && sh_boss_t < 0.0) {
            sh_boss_t = time_now + 0.8
        }
        if (sh_boss_pending && sh_boss_t > 0.0 && time_now >= sh_boss_t) {
            sh_boss_pending = false
            sh_boss_on = true
            sh_boss_mhp = 30 + (sh_wave / 5 - 1) * 6
            sh_boss_hp = sh_boss_mhp
            sh_boss_x = 640.0
            sh_boss_y = 130.0
            sh_boss_ft = time_now + 1.2
            sh_boss_ring_t = time_now + 2.6
            sh_boss_add_t = time_now + 3.5
            sh_boss_phase_seen = 1
            sh_bflash = 0.0
            sh_spawned++
        }
    }
    // boss: three phases (hp > 2/3, > 1/3, enrage). Movement widens and
    // quickens, the aimed fan grows 3 -> 5 and speeds up, phase 2 adds a
    // telegraphed radial ring burst, phase 3 summons drones and enrages
    // (one-shot scan). The 84 px body is a ram hazard.
    if (sh_boss_on) {
        let ph = sh_boss_phase()
        if (ph == 1) {
            sh_boss_x = 640.0 + sin(sh_time * 0.9) * 260.0
            sh_boss_y = 130.0 + sin(sh_time * 1.7) * 40.0
        } elif (ph == 2) {
            sh_boss_x = 640.0 + sin(sh_time * 1.15) * 280.0
            sh_boss_y = 160.0 + sin(sh_time * 1.9) * 60.0
        } else {
            sh_boss_x = 640.0 + sin(sh_time * 1.5) * 300.0
            sh_boss_y = 150.0 + sin(sh_time * 2.1) * 80.0
        }
        if (sh_bflash > 0.0) { sh_bflash = sh_bflash - dt }
        // aimed fan (3, 3, 5 by phase; 200/230/260 px/s). BUG AUDIT fix
        // (2026-09-12): the aim must originate at the MUZZLE (y + 30),
        // not the body center - the 30 px parallel offset made every fan
        // miss by ~30 px anything not directly below the boss (grazes
        // without hits, forever)
        if (time_now >= sh_boss_ft) {
            sh_boss_ft = time_now + (ph == 1 ? 1.4 : (ph == 2 ? 1.15 : 1.0))
            var nfan = ph == 3 ? 4 : 3
            var bsp = ph == 1 ? 180.0 : (ph == 2 ? 205.0 : 230.0)
            var ax = vx - sh_boss_x
            var ay = vy - (sh_boss_y + 30.0)
            if (ax * ax + ay * ay > 1.0) {
                var a0 = atan2(ay, ax)
                for (k in range(nfan)) {
                    var aa = a0 + (float(k) - float(nfan - 1) * 0.5) * 0.35
                    fire_enemy_bullet(sh_boss_x, sh_boss_y + 30.0, cos(aa) * bsp, sin(aa) * bsp)
                }
            }
        }
        // radial ring burst (phase 2/3), the boss blinks before it
        if (ph >= 2 && time_now >= sh_boss_ring_t) {
            sh_boss_ring_t = time_now + (ph == 2 ? 3.6 : 2.8)
            var nr = ph == 2 ? 7 : 9
            var rsp = ph == 2 ? 140.0 : 155.0
            var rot = rndf() * 6.2831853
            for (k in range(nr)) {
                var aa = rot + float(k) * 6.2831853 / float(nr)
                fire_enemy_bullet(sh_boss_x, sh_boss_y, cos(aa) * rsp, sin(aa) * rsp)
            }
            sh_bflash = 0.3
        }
        // enrage summons (phase 3): a drone every 4.5 s
        if (ph == 3 && time_now >= sh_boss_add_t) {
            sh_boss_add_t = time_now + 6.0
            if (length(sh_ex) < 4) {
                spawn_enemy(ShEnemyType.drone, 80.0 + rndf() * 1120.0, 160.0, 0.0, rndf() * 6.2831853)
            }
        }
        // phase transitions; the enrage is announced once
        if (ph > sh_boss_phase_seen) {
            sh_boss_phase_seen = ph
            if (ph == 3) {
                build_scan("ENRAGED!", -1, 260, 5, false)
                sh_scan_t = 0.0
                scan_on = scan_n > 0
                sh_bflash = 0.4
            }
        }
        // the body is a hazard: ramming the boss costs a life (the
        // shield absorbs it, as any other hit)
        if (time_now > sh_inv_t) {
            var ddx = sh_boss_x - vx
            var ddy = sh_boss_y - vy
            if (ddx * ddx + ddy * ddy < 3600.0) {
                if (sh_shield > 0) {
                    sh_shield = 0
                    sh_inv_t = time_now + 0.5
                } else {
                    lives = lives - 1
                    sh_hurt = 0   // a whole-life hit clears the wound
                    sfx_play("hurt")
                    sh_inv_t = time_now + 1.5
                    if (lives <= 0) {
                        lives = 0
                        gs = GameState.gameover
                        build_over_scan(score, sh_kills, sh_wave)
                    }
                }
            }
        }
    }
    // enemy bullets
    var ei2 = length(sh_ebx) - 1
    while (ei2 >= 0) {
        sh_ebx[ei2] = sh_ebx[ei2] + sh_ebvx[ei2] * dt
        sh_eby[ei2] = sh_eby[ei2] + sh_ebvy[ei2] * dt
        if (sh_ebx[ei2] < -30.0 || sh_ebx[ei2] > SW + 30.0 || sh_eby[ei2] < -30.0 || sh_eby[ei2] > SH + 30.0) {
            remove_enemy_bullet(ei2)
        }
        ei2 = ei2 - 1
    }
    // enemies: per-type movement + gunner fire + escapes (drift applies
    // to every type on top of the sway)
    var ei = length(sh_ex) - 1
    while (ei >= 0) {
        var t = sh_et[ei]
        var v = sh_ev[ei]
        if (t == ShEnemyType.weaver) {
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt + sin(time_now * 2.2 + sh_eph[ei]) * 110.0 * dt
            sh_ey[ei] = sh_ey[ei] + v * 0.9 * dt
        } elif (t == ShEnemyType.tank) {
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt
            sh_ey[ei] = sh_ey[ei] + v * 0.75 * dt
        } elif (t == ShEnemyType.gunner) {
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt + sin(time_now * 1.6 + sh_eph[ei]) * 70.0 * dt
            sh_ey[ei] = sh_ey[ei] + v * 0.8 * dt
            if (time_now >= sh_eft[ei]) {
                sh_eft[ei] = time_now + sh_gun_period()
                var ax = vx - sh_ex[ei]
                var ay = vy - sh_ey[ei]
                var l = sqrt(ax * ax + ay * ay) + 0.001
                fire_enemy_bullet(sh_ex[ei], sh_ey[ei], ax / l * 230.0, ay / l * 230.0)
                if (sh_tier >= 2) {
                    // tier 2+: a tight aimed pair (+0.12 rad)
                    var a0 = atan2(ay, ax)
                    fire_enemy_bullet(sh_ex[ei], sh_ey[ei], cos(a0 + 0.12) * 230.0, sin(a0 + 0.12) * 230.0)
                }
            }
        } elif (t == ShEnemyType.splitter) {
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt + sin(time_now * 2.0 + sh_eph[ei]) * 30.0 * dt
            sh_ey[ei] = sh_ey[ei] + v * 0.8 * dt
        } elif (t == ShEnemyType.splinter) {
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt
            sh_ey[ei] = sh_ey[ei] + v * dt
        } else {
            // the 2022 drone
            sh_ex[ei] = sh_ex[ei] + sh_evx[ei] * dt + sin(time_now * 3.0 + sh_eph[ei]) * 40.0 * dt
            sh_ey[ei] = sh_ey[ei] + v * dt
        }
        if (sh_ey[ei] > SH + 24.0) {
            remove_enemy(ei)
        }
        ei = ei - 1
    }
    // pickups fall
    var pi = length(sh_pux) - 1
    while (pi >= 0) {
        sh_puy[pi] = sh_puy[pi] + 90.0 * dt
        if (sh_puy[pi] > SH + 30.0) {
            remove_pickup(pi)
        }
        pi = pi - 1
    }
    // player bullets vs enemies (hp) and vs the boss. BUG AUDIT fix: the
    // boss overlap check runs ONLY for a bullet that survived the enemy
    // pass - the old code re-read sh_bx[bi] after the bullet had been
    // removed, which with the last bullet in flight indexed an empty
    // array (runtime abort while the boss is alive).
    bi = length(sh_bx) - 1
    while (bi >= 0) {
        var bullet_gone = false
        var ej = length(sh_ex) - 1
        while (ej >= 0) {
            var dx = sh_bx[bi] - sh_ex[ej]
            var dy = sh_by[bi] - sh_ey[ej]
            if (dx * dx + dy * dy < 400.0) {
                bullet_gone = true
                remove_bullet(bi)
                sh_ehp[ej] = sh_ehp[ej] - 1
                if (sh_ehp[ej] <= 0) {
                    sh_kill_enemy(ej)
                }
                ej = -1
            }
            ej = ej - 1
        }
        if (bullet_gone == false && sh_boss_on) {
            var dx = sh_bx[bi] - sh_boss_x
            var dy = sh_by[bi] - sh_boss_y
            if (dx * dx + dy * dy < 2500.0) {
                bullet_gone = true
                remove_bullet(bi)
                sh_boss_hp = sh_boss_hp - 1
                sh_bflash = 0.15
                if (sh_boss_hp <= 0) {
                    sh_kill_boss()
                }
            }
        }
        bi = bi - 1
    }
    // enemy bullets vs the ship (r^2 400) + grazes (r^2 1600, once);
    // the shield absorbs the hit instead of a life
    var gi = length(sh_ebx) - 1
    while (gi >= 0) {
        var dx = sh_ebx[gi] - vx
        var dy = sh_eby[gi] - vy
        var d2 = dx * dx + dy * dy
        if (d2 < 400.0 && time_now > sh_inv_t) {
            remove_enemy_bullet(gi)
            if (sh_shield > 0) {
                sh_shield = 0
                sh_inv_t = time_now + 0.5
            } elif (sh_hurt == 0) {
                // HALF DAMAGE: the first bullet only wounds (0.5 s inv so
                // the second one can land)
                sh_hurt = 1
                sh_inv_t = time_now + 0.5
            } else {
                sh_hurt = 0
                lives = lives - 1
                sh_inv_t = time_now + 1.5
                sfx_play("hurt")
                if (lives <= 0) {
                    lives = 0
                    gs = GameState.gameover
                    build_over_scan(score, sh_kills, sh_wave)
                    gi = -1
                }
            }
        } elif (d2 < 1600.0 && sh_ebg[gi] == 0) {
            sh_ebg[gi] = 1
            sh_graze_now()
        }
        if (gi > -1) { gi = gi - 1 }
    }
    // enemies vs the ship (rams) + grazes; the shield absorbs a ram
    if (time_now > sh_inv_t) {
        ei = length(sh_ex) - 1
        while (ei >= 0) {
            var ddx = sh_ex[ei] - vx
            var ddy = sh_ey[ei] - vy
            var d2 = ddx * ddx + ddy * ddy
            var rr = sh_et[ei] == ShEnemyType.tank ? 1100.0 : 784.0
            if (d2 < rr) {
                remove_enemy(ei)
                if (sh_shield > 0) {
                    sh_shield = 0
                    sh_inv_t = time_now + 0.5
                    ei = ei - 1   // swap-removed: the tail was already scanned
                } else {
                    lives = lives - 1
                    sh_hurt = 0   // a whole-life hit clears the wound
                    sfx_play("hurt")
                    sh_inv_t = time_now + 1.5
                    if (lives <= 0) {
                        lives = 0
                        gs = GameState.gameover
                        build_over_scan(score, sh_kills, sh_wave)
                        ei = -1
                    } else {
                        ei = ei - 1
                    }
                }
            } elif (d2 < 1600.0 && sh_eg[ei] == 0) {
                sh_eg[ei] = 1
                sh_graze_now()
                ei = ei - 1
            } else {
                ei = ei - 1
            }
        }
    }
    // pickups: 30 px pickup radius, effects as documented
    pi = length(sh_pux) - 1
    while (pi >= 0) {
        var ddx = sh_pux[pi] - vx
        var ddy = sh_puy[pi] - vy
        if (ddx * ddx + ddy * ddy < 900.0) {
            if (sh_put[pi] == ShPower.shield) {
                if (sh_shield > 0) {
                    score = score + 150
                } else {
                    sh_shield = 1
                }
            } elif (sh_put[pi] == ShPower.spread) {
                if (time_now < sh_spread_t) {
                    sh_spread_t = sh_spread_t + 8.0
                    if (sh_spread_t > time_now + 12.0) { sh_spread_t = time_now + 12.0 }
                } else {
                    sh_spread_t = time_now + 8.0
                }
            } else {
                if (lives < 5) {
                    lives = lives + 1
                } else {
                    score = score + 500
                }
            }
            remove_pickup(pi)
        }
        pi = pi - 1
    }
    // wave clear: everything spawned is gone -> bonus, scan, next wave
    if (sh_clearing == false && sq_i >= length(sq_t) && sh_boss_pending == false && sh_boss_on == false && length(sh_ex) == 0) {
        sh_clearing = true
        sh_clear_t = time_now + 2.5
        score = score + 100 * sh_wave
        sfx_play("wave")
        build_scan("W{sh_wave} CLEAR {score}", -1, 260, 4, false)
        sh_scan_t = 0.0
        scan_on = scan_n > 0
    }
    if (sh_clearing && time_now >= sh_clear_t) {
        sh_clearing = false
        start_wave(sh_wave + 1)
    }
}

// ---- the frame's one triangle (slot round-robin; 2022 discipline)
def sh_slot(frame_index : int; total : int) : int {
    return frame_index % total
}

def sh_draw(ship : float2) {
    let ne = length(sh_ex)
    let np = length(sh_pux)
    let nb = length(sh_bx)
    let neb = length(sh_ebx)
    let pu = sh_pulse_active() ? 1 : 0
    var total = 1 + ne + np + nb + neb
    if (pu == 1) { total = total + 1 }
    if (sh_boss_on) { total = total + 2 }   // body + core
    let b0 = 1 + ne + np + nb + neb         // first slot after enemy bullets
    let slot = sh_slot(sh_di, total)
    sh_di = sh_di + 1
    if (slot == 0) {
        // the ship (2022): green; spread tints it warm, a shield tints
        // it cyan, white blink while invulnerable
        var col = float3(0.25, 1.0, 0.45)
        if (time_now < sh_spread_t) {
            col = float3(1.0, 0.9, 0.45)
        }
        if (sh_shield > 0) {
            col = float3(0.35, 0.85, 1.0)
        }
        if (time_now < sh_inv_t) {
            if (int(time_now * 12.0) % 2 == 0) {
                col = float3(1.0, 1.0, 1.0)
            }
        }
        let h0 = tri_vert(ship.x, ship.y, 15.0, 0.0, 0)
        let h1 = tri_vert(ship.x, ship.y, 15.0, 0.0, 1)
        let h2 = tri_vert(ship.x, ship.y, 15.0, 0.0, 2)
        I3.tri(h0.x, h0.y, h1.x, h1.y, h2.x, h2.y, col)
    } elif (slot <= ne) {
        let nj = slot - 1
        var col = float3(1.0, 0.3, 0.25)
        var sz = 14.0
        if (sh_et[nj] == ShEnemyType.weaver) {
            col = float3(1.0, 0.6, 0.2)
            sz = 13.0
        } elif (sh_et[nj] == ShEnemyType.tank) {
            col = float3(0.75, 0.4, 1.0)
            sz = 22.0
        } elif (sh_et[nj] == ShEnemyType.gunner) {
            col = float3(1.0, 0.85, 0.3)
            sz = 15.0
            if (time_now > sh_eft[nj] - 0.35) {
                col = float3(1.0, 1.0, 1.0)   // the firing tell
            }
        } elif (sh_et[nj] == ShEnemyType.splitter) {
            col = float3(0.25, 0.85, 0.7)
            sz = 17.0
        } else {
            col = float3(1.0, 0.6, 0.6)       // splinter
            sz = 9.0
        }
        let n0 = tri_vert(sh_ex[nj], sh_ey[nj], sz, 3.14159265, 0)
        let n1 = tri_vert(sh_ex[nj], sh_ey[nj], sz, 3.14159265, 1)
        let n2 = tri_vert(sh_ex[nj], sh_ey[nj], sz, 3.14159265, 2)
        I3.tri(n0.x, n0.y, n1.x, n1.y, n2.x, n2.y, col)
    } elif (slot <= ne + np) {
        // pickup: spinning triangle, cyan shield, magenta spread, white life
        let pj = slot - 1 - ne
        var col = float3(0.35, 0.85, 1.0)
        if (sh_put[pj] == ShPower.spread) {
            col = float3(1.0, 0.45, 0.85)
        } elif (sh_put[pj] == ShPower.life) {
            col = float3(1.0, 1.0, 1.0)
        }
        let psz = 13.0 + sin(time_now * 5.0 + sh_pup[pj]) * 2.0
        let p0 = tri_vert(sh_pux[pj], sh_puy[pj], psz, time_now * 2.5, 0)
        let p1 = tri_vert(sh_pux[pj], sh_puy[pj], psz, time_now * 2.5, 1)
        let p2 = tri_vert(sh_pux[pj], sh_puy[pj], psz, time_now * 2.5, 2)
        I3.tri(p0.x, p0.y, p1.x, p1.y, p2.x, p2.y, col)
    } elif (slot <= ne + np + nb) {
        // player bullet (2022 yellow)
        let wi = slot - 1 - ne - np
        let w0 = tri_vert(sh_bx[wi], sh_by[wi], 6.0, 0.0, 0)
        let w1 = tri_vert(sh_bx[wi], sh_by[wi], 6.0, 0.0, 1)
        let w2 = tri_vert(sh_bx[wi], sh_by[wi], 6.0, 0.0, 2)
        I3.tri(w0.x, w0.y, w1.x, w1.y, w2.x, w2.y, float3(1.0, 1.0, 0.35))
    } elif (slot <= ne + np + nb + neb) {
        // enemy bullet (pale white-yellow)
        let ui = slot - 1 - ne - np - nb
        let u0 = tri_vert(sh_ebx[ui], sh_eby[ui], 7.0, 0.0, 0)
        let u1 = tri_vert(sh_ebx[ui], sh_eby[ui], 7.0, 0.0, 1)
        let u2 = tri_vert(sh_ebx[ui], sh_eby[ui], 7.0, 0.0, 2)
        I3.tri(u0.x, u0.y, u1.x, u1.y, u2.x, u2.y, float3(1.0, 1.0, 0.8))
    } elif (slot == b0 && pu == 1) {
        // the pulse ring: one expanding spinning triangle
        var pr = (time_now - sh_pulse_t) / 0.55
        if (pr < 0.0) { pr = 0.0 }
        if (pr > 1.0) { pr = 1.0 }
        let psz = 30.0 + pr * 290.0
        let q0 = tri_vert(ship.x, ship.y, psz, time_now * 4.0, 0)
        let q1 = tri_vert(ship.x, ship.y, psz, time_now * 4.0, 1)
        let q2 = tri_vert(ship.x, ship.y, psz, time_now * 4.0, 2)
        I3.tri(q0.x, q0.y, q1.x, q1.y, q2.x, q2.y, float3(0.75, 0.92, 1.0))
    } elif (sh_boss_on && slot == b0 + pu) {
        // the boss body: 84 px, phase color, white flash on hit and a
        // blink tell right before a ring burst
        var col = float3(0.3, 1.0, 0.5)
        if (sh_boss_phase() == 2) {
            col = float3(1.0, 0.9, 0.3)
        } elif (sh_boss_phase() == 3) {
            col = float3(1.0, 0.3, 0.25)
        }
        if (sh_bflash > 0.0) {
            col = float3(1.0, 1.0, 1.0)
        } elif (sh_boss_ring_t > time_now && sh_boss_ring_t - time_now < 0.4 && sh_boss_phase() >= 2) {
            if (int(time_now * 12.0) % 2 == 0) {
                col = float3(1.0, 1.0, 1.0)
            }
        }
        let b0v = tri_vert(sh_boss_x, sh_boss_y, 84.0, 3.14159265, 0)
        let b1v = tri_vert(sh_boss_x, sh_boss_y, 84.0, 3.14159265, 1)
        let b2v = tri_vert(sh_boss_x, sh_boss_y, 84.0, 3.14159265, 2)
        I3.tri(b0v.x, b0v.y, b1v.x, b1v.y, b2v.x, b2v.y, col)
    } else {
        // the boss core: 40 px, spins, brighter phase color
        var ccol = float3(0.6, 1.0, 0.8)
        if (sh_boss_phase() == 2) {
            ccol = float3(1.0, 1.0, 0.6)
        } elif (sh_boss_phase() == 3) {
            ccol = float3(1.0, 0.6, 0.5)
        }
        if (sh_bflash > 0.0) {
            ccol = float3(1.0, 1.0, 1.0)
        }
        let c0 = tri_vert(sh_boss_x, sh_boss_y, 40.0, time_now * 2.2, 0)
        let c1 = tri_vert(sh_boss_x, sh_boss_y, 40.0, time_now * 2.2, 1)
        let c2 = tri_vert(sh_boss_x, sh_boss_y, 40.0, time_now * 2.2, 2)
        I3.tri(c0.x, c0.y, c1.x, c1.y, c2.x, c2.y, ccol)
    }
}
