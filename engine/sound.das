options gen2
// ------------------------------------------------------------------------
// OneTri voice stack - rule R8, pure logic (no audio device here).
// One voice line at a time. A new request STOPS the current line (its
// position is remembered) and starts the new one; when the new one ends,
// the suspended line RESUMES where it was stopped. Suspensions form a
// LIFO stack - identical behavior to the verified dasbox build.
// Positions are tracked in FRAMES (samples per channel) by sim ticks so
// the state machine is fully deterministic and testable headless.
// engine/audio_out.das mirrors this state onto the real audio device.
// ------------------------------------------------------------------------

struct VoiceClip {
    rate  : int      // frames per second
    nsamp : int      // length in frames
}

struct VoiceSuspended {
    name : string
    pos  : int
}

var clips : table<string; VoiceClip>
var voice_cur     = ""      // clip playing (or resumed) right now
var voice_pos     = 0       // playback position in frames
var voice_playing = false
var voice_stack : array<VoiceSuspended>

def vs_register(name : string; rate, nsamp : int) {
    clips[name] = VoiceClip(rate = rate, nsamp = nsamp)
}

def vs_request(name : string) {
    if (key_exists(clips, name) == false) {
        return
    }
    if (voice_playing && voice_cur != "") {
        push(voice_stack, VoiceSuspended(name = voice_cur, pos = voice_pos))
    }
    voice_cur     = name
    voice_pos     = 0
    voice_playing = true
}

def vs_tick(dt : float) {
    if (voice_playing == false || voice_cur == "") {
        return
    }
    let c = clips[voice_cur]
    voice_pos += int(dt * float(c.rate))
    if (voice_pos >= c.nsamp) {
        // current line finished - resume the most recent suspension, LIFO
        if (length(voice_stack) > 0) {
            let top = voice_stack[length(voice_stack) - 1]
            pop(voice_stack)
            voice_cur     = top.name
            voice_pos     = top.pos
            voice_playing = true
        } else {
            voice_cur     = ""
            voice_pos     = 0
            voice_playing = false
        }
    }
}

def vs_reset {
    voice_cur     = ""
    voice_pos     = 0
    voice_playing = false
    resize(voice_stack, 0)
}
