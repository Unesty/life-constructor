options gen2
options indenting = 4
// ------------------------------------------------------------------------
// Triangle's chat TTS.  A local executable synthesizes a WAV and, when
// possible, plays it.  No shell is used and the chat never blocks on the
// audio: app.das calls this from a worker thread.
//
// Supported engines: espeak-ng / espeak (auto-detected by default), or any
// espeak-compatible binary passed as `tts_bin`.  When no engine is present
// the chat stays silent and the text/lip-sync path is unaffected.
// ------------------------------------------------------------------------
require daslib/fio
require strings
require daslib/utf8_utils
require ./config.das

def tts_hash_name(text : string) : string {
    var h = uint64(2166136261u)
    for (cp in utf8_decode(text)) {
        h = (h ^ uint64(cp)) * uint64(16777619u)
    }
    return "triangle_{int(h & 0x7FFFFFFF)}"
}

def tts_resolve_bin(cfg : ChatConfig) : string {
    if (!empty(cfg.tts_bin)) return cfg.tts_bin
    if (cfg.tts_engine == "none") return ""
    if (executable_on_path("espeak-ng")) return "espeak-ng"
    if (executable_on_path("espeak")) return "espeak"
    return ""
}

def tts_build_synth_args(bin, voice, wav, text : string) : array<string> {
    return <- [bin, "-v", voice, "-w", wav, text]
}

def private tts_player_for() : string {
    if (executable_on_path("aplay")) return "aplay"
    if (executable_on_path("paplay")) return "paplay"
    if (executable_on_path("afplay")) return "afplay"
    return ""
}

def private tts_play(wav : string) : bool {
    let player = tts_player_for()
    if (empty(player)) return false
    var argv <- [player]
    if (player == "aplay") {
        argv |> push("-q")
    }
    argv |> push(wav)
    let noenv : array<string>
    var output = ""
    let rc = run_and_capture(argv, "", noenv, output, 60.0)
    return rc == 0
}

def tts_speak(cfg : ChatConfig; root, text : string) : bool {
    //! Blocking synthesis/playback. The caller runs this on a worker thread.
    if (!cfg.tts_enabled || cfg.tts_engine == "none" || empty(text)) return false
    let bin = tts_resolve_bin(cfg)
    if (empty(bin)) return false
    let cache_dir = cfg_path(root, cfg.tts_cache_dir)
    mkdir_rec(cache_dir)
    let wav = path_join(cache_dir, "{tts_hash_name(text)}.wav")
    let argv <- tts_build_synth_args(bin, cfg.tts_voice, wav, text)
    let noenv : array<string>
    var output = ""
    let rc = run_and_capture(argv, root, noenv, output, 60.0)
    let st = stat(wav)
    if (rc != 0 || !st.is_valid || st.size <= 0) return false
    if (cfg.tts_playback) {
        return tts_play(wav)
    }
    return true
}
