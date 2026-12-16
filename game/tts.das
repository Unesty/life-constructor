options gen2
// ------------------------------------------------------------------------
// OneTri TTS hooks - maps game events to voice lines (requirements R8,
// R9). Lines are NAMES (the clip names in engine/sound.das; the 2022
// build's numbered ids are retired): intro, go, praise1, praise2,
// missed, win, theater, shoot. All lines use the same single male
// narrator (recorded clips; a REAL TTS engine - piper or faster - is
// planned, see PLAN.txt, do not implement casually).
// say() forwards to the voice state machine (engine/sound.das), which
// implements interrupt + LIFO resume. An unknown line is a typo - it
// fails loudly.
// ------------------------------------------------------------------------
require ../engine/sound.das
require ../engine/tts_runtime.das

var tts_known_lines = [ "intro", "go", "praise1", "praise2", "missed", "win", "theater", "shoot" ]

def say(line : string) {
    var ok = false
    for (k in tts_known_lines) {
        if (k == line) { ok = true }
    }
    if (ok == false) {
        panic("TTS ERROR: unknown voice line '{line}' (see tts_known_lines)")
    }
    vs_request(line)
}

// The TTS ROADMAP entry point (PLAN ADDENDUM #5): an ARBITRARY line is
// synthesized on the fly (same male narrator, piper en_US-ryan-high,
// offline) and played through the unchanged voice stack. Recorded clips
// of the fixed 8 lines stay the zero-latency path; runtime synthesis
// serves new lines and caches them on disk (instant on repeat).
def say_text(text : string) {
    tts_say_text(text)
}
