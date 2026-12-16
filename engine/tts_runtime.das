options gen2
// ------------------------------------------------------------------------
// OneTri runtime TTS - the PLAN.txt TTS ROADMAP implemented (2026-09-12,
// user: "сделай TTS"). Audio path only: no draw calls, no render changes.
//
// say_text(text) synthesizes an ARBITRARY line on the fly with piper
// (the same single male narrator as the recorded clips: en_US-ryan-high,
// offline) and plays it through the UNCHANGED voice stack (R8:
// interrupt + LIFO resume) and the unchanged audio out. The fixed 8
// game lines keep their recorded clips (R9, zero latency) - measured
// piper latency on a cold line is ~2-3 s, so it does NOT meet the
// roadmap's <150 ms first-audio budget and must not replace the fixed
// clips (see PLAN ADDENDUM #5). A persistent disk cache makes every
// repeated line instant.
//
// Requirements: piper binary (2023.11.14-2 tested) + en_US-ryan-high
// model. Resolution: --tts-bin / --tts-model CLI flags, then "piper"
// on PATH + "voices/en_US-ryan-high.onnx" relative to the working
// directory. When unavailable, tts_say_text prints one line and returns
// false - the game keeps running silently, never crashes.
//
// The selftest never spawns piper: tts_stub replaces the synthesizer
// with a clip-copy stub, so the cache/register/play logic is tested
// headless and deterministic.
// ------------------------------------------------------------------------
require daslib/fio
require daslib/utf8_utils
require daslib/strings_boost
require strings
require ../engine/sound.das
require ../engine/audio_out.das

var g_tts_bin   = ""
var g_tts_model = ""

// stub synthesizer (selftest only): copies an existing clip into the
// cache instead of running piper; tts_stub_calls counts invocations
var tts_stub       = false
var tts_stub_calls = 0

// the clip name of the last successful tts_say_text (selftest + e2e use)
var tts_last_clip = ""

def tts_cache_wav(clip : string) : string {
    return "sounds/tts_cache/{clip}.wav"
}

// short readable slug (first 40 alnum chars, lowercased) + a decimal
// fnv-1a hash of the FULL text (over utf-32 codepoints), so distinct
// lines never collide and identical lines always map to the same file
def tts_clip_name(text : string) : string {
    let AZ = "abcdefghijklmnopqrstuvwxyz"
    let NUM = "0123456789"
    let low = to_lower(text)
    var slug = ""
    var lastc = " "
    for (i in range(length(low))) {
        if (length(slug) >= 40) { break }
        let ch = chop(low, i, 1)
        if (contains(AZ, ch) || contains(NUM, ch)) {
            slug = slug + ch
        } elif (lastc != "_") {
            slug = slug + "_"
        }
        lastc = ch
    }
    if (slug == "") { slug = "line" }
    let cps = utf8_decode(text)
    var h = uint64(2166136261u)
    for (cp in cps) {
        h = (h ^ uint64(cp)) * uint64(16777619u)
    }
    return "tts_{slug}_{int(h & 0x7FFFFFFF)}"
}

// real synthesizer: piper one-shot per line. All user data travels as
// argv (fio guarantees args never run as shell text), printf feeds the
// text to piper's stdin, the wav lands in the cache file.
def tts_piper_synth(name, text : string; out_wav : string) : bool {
    print("TTS synthesizing {name}\n")
    let argv = [ "sh", "-c", "printf '%s' \"$1\" | \"$2\" --model \"$3\" --output_file \"$4\"", "sh", text, g_tts_bin, g_tts_model, out_wav ]
    let noenv : array<string>
    var output = ""
    let rc = run_and_capture(argv, "", noenv, output, 120.0)
    let st = stat(out_wav)
    if (rc != 0 || st.is_valid == false || st.size <= 0) {
        print("TTS ERROR: piper failed rc={rc}\n")
        return false
    }
    return true
}

// selftest stub: byte-copy an existing recorded clip into the cache
def tts_stub_synth(name, text : string; out_wav : string) : bool {
    tts_stub_calls = tts_stub_calls + 1
    print("TTS stub synth {name}\n")
    var bytes : array<uint8>
    fopen("sounds/voice_shoot.wav", "rb") $(f) {
        if (f != null) {
            let st = fstat(f)
            if (st.is_valid) {
                resize(bytes, int64(st.size))
                fread(f, bytes)
            }
        }
    }
    if (length(bytes) == 0) { return false }
    fopen(out_wav, "wb") $(f) {
        if (f == null) { return }
        fwrite(f, bytes)
    }
    let st = stat(out_wav)
    return st.is_valid && st.size > 0
}

// resolve piper + model; CLI flags first, then PATH probe + a model in
// ./voices. One clean print when unavailable (never a crash).
def tts_resolve : bool {
    if (g_tts_bin == "") {
        if (executable_on_path("piper")) {
            g_tts_bin = "piper"
        }
    }
    if (g_tts_bin == "") {
        print("TTS runtime unavailable: no piper binary (set --tts-bin)\n")
        return false
    }
    if (contains(g_tts_bin, "/")) {
        let bst = stat(g_tts_bin)
        if (bst.is_valid == false || bst.size <= 0) {
            print("TTS runtime unavailable: no piper binary at '{g_tts_bin}'\n")
            return false
        }
    }
    if (g_tts_model == "") {
        let st = stat("voices/en_US-ryan-high.onnx")
        if (st.is_valid && st.size > 0) {
            g_tts_model = "voices/en_US-ryan-high.onnx"
        }
    }
    if (g_tts_model == "") {
        print("TTS runtime unavailable: no en_US-ryan-high model (set --tts-model)\n")
        return false
    }
    let mst = stat(g_tts_model)
    if (mst.is_valid == false || mst.size <= 0) {
        print("TTS runtime unavailable: no model at '{g_tts_model}'\n")
        return false
    }
    return true
}

// THE runtime TTS entry point: any text -> voice, cached on disk.
// Returns true when the line is playing (or was just registered).
def tts_say_text(text : string) : bool {
    if (length(text) == 0) {
        panic("TTS ERROR: say_text needs non-empty text")
    }
    let clip = tts_clip_name(text)
    tts_last_clip = clip
    if (key_exists(clips, clip)) {
        // already decoded in this process - instant
        vs_request(clip)
        return true
    }
    let wav = tts_cache_wav(clip)
    let st = stat(wav)
    var have_wav = st.is_valid && st.size > 0
    if (have_wav == false) {
        mkdir_rec("sounds/tts_cache")
        if (tts_stub) {
            have_wav = tts_stub_synth(clip, text, wav)
        } else {
            if (tts_resolve() == false) { return false }
            have_wav = tts_piper_synth(clip, text, wav)
        }
        if (have_wav == false) { return false }
    } else {
        print("TTS cached {clip}\n")
    }
    if (ao_load(clip, wav) == false) {
        return false
    }
    vs_request(clip)
    return true
}
