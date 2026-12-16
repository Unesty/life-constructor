options gen2
// ------------------------------------------------------------------------
// OneTri audio out - thin glue between the pure voice stack
// (engine/sound.das) and the dasAudio device. Loads clips once
// (decode_audio = miniaudio decoder: wav/mp3/flac), then per frame
// mirrors voice state: start (play remaining samples from the tracked
// position) / stop. Desktop-gl only; the null backend never loads this.
// ------------------------------------------------------------------------
require audio/audio_boost
require math
require daslib/fio
require daslib/base64
require ../engine/sound.das
require ../engine/sfx.das
require ../engine/space.das

var ao_pcm  : table<string; array<float>>
var ao_rate : table<string; int>
var ao_ch   : table<string; int>
var ao_active = ""
var ao_sid  : SID = INVALID_SID

// web audio bridge: with --web-audio there is no dasAudio device (the
// document has no SharedArrayBuffer, so the audio worklet cannot
// start). Clips are still decoded here once, then converted to 16-bit
// mono and pushed to the page as base64 chunks on the print channel
// (AO| lines); playback commands are one-line messages the page's own
// AudioContext executes. The voice stack (sound.das) is unchanged.
var ao_web = false

def public set_web_audio(v : bool) {
    ao_web = v
}

def ao_send_pcm(name : string; arr : array<float> const&; ch, rt : int) {
    let n = length(arr)
    let frames = ch > 0 ? (n / ch) : 0
    var pcm : array<uint8>
    resize(pcm, frames * 2)
    for (f in range(frames)) {
        var s = 0.0
        for (c in range(ch)) {
            s += arr[f * ch + c]
        }
        var v = int((s / float(ch)) * 32767.0)
        if (v > 32767) { v = 32767 }
        if (v < -32768) { v = -32768 }
        pcm[f * 2] = uint8(v & 0xFF)
        pcm[f * 2 + 1] = uint8((v >> 8) & 0xFF)
    }
    let total = frames * 2
    let chunk = 24576
    var idx = 0
    var off = 0
    while (off < total) {
        let rest = total - off
        let cnt = rest < chunk ? rest : chunk
        var part : array<uint8>
        resize(part, cnt)
        for (i in range(cnt)) {
            part[i] = pcm[off + i]
        }
        let b64 = base64_encode(part)
        print("AO|BUF {name} {idx} {b64}\n")
        idx = idx + 1
        off = off + cnt
    }
    print("AO|BUFEND {name} {frames} {rt}\n")
}

// streaming decode: MP3 has no total length in PCM frames, so
// decode_audio (which preallocates from get_length_in_pcm_frames)
// returns 0 frames for it. Read in blocks until the decoder is
// exhausted instead. Works for wav/mp3/flac/vorbis alike.
def ao_decode_stream(bytes : array<uint8> const&; var ch, rt : int&) : array<float> {
    var decoder = new ma_decoder
    var config <- ma_decoder_config_init(ma_format.ma_format_f32, 0u, 0u)
    let res = ma_decoder_init_memory(unsafe(addr(bytes[0])), uint64(length(bytes)), unsafe(addr(config)), decoder)
    if (res != ma_result.MA_SUCCESS) {
        ch = 0
        rt = 0
        var empty : array<float>
        return <- empty
    }
    ch = int(decoder.outputChannels)
    rt = int(decoder.outputSampleRate)
    let bpf = ch > 0 ? ch : 1
    var samples : array<float>
    var blk : array<float>
    resize(blk, 4096 * bpf)
    var got = int(ma_decoder_read_pcm_frames(decoder, unsafe(addr(blk[0])), uint64(4096)))
    while (got > 0) {
        let n = int(got) * bpf
        for (i in range(n)) {
            push(samples, blk[i])
        }
        got = int(ma_decoder_read_pcm_frames(decoder, unsafe(addr(blk[0])), uint64(4096)))
    }
    ma_decoder_uninit(decoder)
    unsafe {
        delete decoder
    }
    delete blk
    return <- samples
}

// ---- sound effects (ADDENDUM #11): the sfx clips are synthesized in
// engine/sfx.das and mixed by the dasAudio device - each one-shot gets
// its own SID, so effects overlap freely with each other AND with the
// narrator voice (whose single-line stack stays untouched). The web
// bridge keeps its frozen protocol - effects are desktop-only for now.
def ao_sfx_play(name : string) {
    if (ao_web) { return }
    // spatial events (ADDENDUM #13): the counters above are the whole
    // job here - the DIRECT voice was already queued by the planner
    // with its propagation delay (ADDENDUM #17, bounces = 0) and is
    // released frame by frame by ao_sfx_frame like the echoes
    if (sfx_at) {
        return
    }
    var pcm = sfx_pcm(name)
    let sid = generate_sound_sid()
    play_sound_from_pcm(SFX_RATE, 1, pcm, sid)
    set_volume(sid, 0.9)
}

// spatial one-shot: 3D voice, head-relative HRTF; the physics (level,
// dullness) comes from space.das. reverb: 0 = none (echoes are discrete
// reflections - the clips already carry their own baked tails),
// 1 = CONTINUOUS ambient built from the mean free path (RT60 from the
// per-bounce hedge loss, first reflection after one mfp), 2 = Plain
// (foliage ate the diffuse energy)
def public ao_sfx_play3(name : string; pos : float3; gain : float; dull : int; reverb : int) {
    if (ao_web) { return }
    var pcm : array<float>
    if (dull == 1) {
        pcm <- sfx_pcm_dull(name)
    } else {
        pcm <- sfx_pcm(name)
    }
    let sid = generate_sound_sid()
    play_3d_sound_from_pcm(pos, linear_attenuation(4096.0), SFX_RATE, 1, pcm, sid)
    set_volume(sid, gain * sfx_mix_trim(name))
    if (reverb == 1) {
        let m = sp_direct_m
        var rp = I3DL2ReverbProperties(
            lRoom = int(sp_ambient_room(m)),
            lRoomHF = int(sp_ambient_roomhf(m)),
            flDecayTime = sp_ambient_decay(m),
            flDecayHFRatio = sp_ambient_dec_hf(m),
            lReflections = -600,
            flReflectionsDelay = sp_ambient_delay(m),
            lReverb = int(sp_ambient_room(m) - 200.0),
            flReverbDelay = 0.01,
            flDiffusion = 80.0,
            flDensity = 70.0)
        set_reverb(sid, rp)
    } elif (reverb == 2) {
        set_reverb_preset(sid, ReverbPreset.Plain)
    }
}

// ---- forest air (ADDENDUM #18): two looping voices (the crisp and the
// dull wind), crossfaded per frame by the openness at the LISTENER -
// behind hedges the far wind arrives dull and quiet, in clearings it is
// crisp and audible
var ao_wind_clear = INVALID_SID
var ao_wind_dull = INVALID_SID
var ao_wind_cg = 0.0
var ao_wind_dg = 0.0

def public ao_wind_start {
    if (ao_web) { return }
    var wc = sfx_wind_pcm()
    var wd = sfx_wind_dull_pcm()
    ao_wind_clear = generate_sound_sid()
    ao_wind_dull = generate_sound_sid()
    play_sound_loop_from_pcm(SFX_RATE, 1, wc, ao_wind_clear)
    play_sound_loop_from_pcm(SFX_RATE, 1, wd, ao_wind_dull)
    set_volume(ao_wind_clear, 0.0)
    set_volume(ao_wind_dull, 0.0)
    ao_wind_cg = 0.0
    ao_wind_dg = 0.0
}

def public ao_wind_stop {
    if (ao_web) { return }
    if (ao_wind_clear != INVALID_SID) {
        stop(ao_wind_clear)
        stop(ao_wind_dull)
    }
    ao_wind_clear = INVALID_SID
    ao_wind_dull = INVALID_SID
    ao_wind_cg = 0.0
    ao_wind_dg = 0.0
}

def public ao_wind_frame {
    if (ao_web) { return }
    if (ao_wind_clear == INVALID_SID) { return }
    let env = sp_openness(sp_head.x, sp_head.y)
    let g = sp_wind_gain(env)
    let share = sp_wind_dull_share(env)
    let tc = g * (1.0 - share)
    let td = g * share
    ao_wind_cg = ao_wind_cg + (tc - ao_wind_cg) * 0.04
    ao_wind_dg = ao_wind_dg + (td - ao_wind_dg) * 0.04
    set_volume(ao_wind_clear, ao_wind_cg)
    set_volume(ao_wind_dull, ao_wind_dg)
}

// per maze frame (inside the audio context): track the listener and
// release the echoes the acoustics planner scheduled for this frame
def public ao_sfx_frame {
    if (ao_web) { return }
    set_head_position(sp_head, float3(cos(sp_yaw), sin(sp_yaw), 0.0), sp_head_vel)
    for (i in range(length(sp_d_frame))) {
        let nm = sp_d_name[i]
        let gx = sp_d_x[i]
        let gy = sp_d_y[i]
        let gz = sp_d_z[i]
        let gn = sp_d_gain[i] * sp_d_scale[i]
        let dl = sp_d_dull[i]
        let rv = sp_d_rev[i]
        ao_sfx_play3(nm, float3(gx, gy, gz), gn, dl, rv)
    }
}

// call inside the audio system context (after with_audio_system): wires
// the dispatch hook and pre-renders all clips so the first shot never
// stalls on synthesis
def public sfx_setup_device {
    sfx_dispatch = @@ao_sfx_play
    sfx_warm_all()
}

def ao_load(name : string; path : string) : bool {
    var bytes : array<uint8>
    var ok = false
    fopen(path, "rb") $(f) {
        if (f != null) {
            let st = fstat(f)
            if (st.is_valid) {
                resize(bytes, int64(st.size))
                fread(f, bytes)
                ok = true
            }
        }
    }
    if (ok == false) {
        print("AO missing {path}\n")
        return false
    }
    var ch  = 0
    var rt  = 0
    var arr : array<float> = ao_decode_stream(bytes, ch, rt)
    delete bytes
    if (rt == 0 || ch == 0 || length(arr) == 0) {
        print("AO decode failed {name}\n")
        return false
    }
    let nframes = length(arr) / ch
    ao_rate[name] = rt
    ao_ch[name]   = ch
    vs_register(name, rt, nframes)
    if (ao_web) {
        // the page owns the samples; keep only the metadata here
        ao_send_pcm(name, arr, ch, rt)
        var empty : array<float>
        ao_pcm[name] <- empty
    } else {
        ao_pcm[name]  <- arr      // moves: arr is empty after this line
    }
    print("AO loaded {name} {rt}hz {ch}ch {nframes} frames\n")
    return true
}

def ao_sync {
    if (ao_web) {
        if (voice_playing && voice_cur != "" && ao_active != voice_cur) {
            if (ao_active != "") {
                print("AO|STOP\n")
            }
            print("AO|PLAY {voice_cur} {voice_pos}\n")
            ao_active = voice_cur
        }
        if (voice_playing == false && ao_active != "") {
            print("AO|STOP\n")
            ao_active = ""
        }
        return
    }
    if (voice_playing && voice_cur != "" && ao_active != voice_cur) {
        if (ao_active != "") {
            stop(ao_sid)
            ao_active = ""
        }
        // play from the tracked position: copy the remaining tail
        let ch   = ao_ch[voice_cur]
        let from = voice_pos * ch
        var tail : array<float>
        resize(tail, 0)
        for (i in range(from, length(ao_pcm[voice_cur]))) {
            push(tail, ao_pcm[voice_cur][i])
        }
        ao_sid = generate_sound_sid()
        play_sound_from_pcm(ao_rate[voice_cur], ch, tail, ao_sid)
        ao_active = voice_cur
    }
    if (voice_playing == false && ao_active != "") {
        stop(ao_sid)
        ao_active = ""
    }
}

