options gen2
options rtti
options indenting = 4
// ------------------------------------------------------------------------
// Triangle's generic self-program protocol.
//
// A self-program is an ordinary agent-written .das file.  It runs in a
// separate process with no window and prints one line per frame:
//
//   TRIANGLE_FRAME seconds x1 y1 x2 y2 x3 y3 red green blue
//
// Coordinates are normalized to the chat window; colors are 0..1.  The
// `move(code)` tool wraps the agent's statements in a tiny runner and
// gives it two drawing helpers: `triangle(...)` builds a normal Triangle
// around a centre and `frame(...)` accepts three explicit vertices.
// The chat executes the file, captures the frames and plays them in its
// own window as Triangle's single triangle.  There are no built-in
// emotions or motions: the agent's own code decides what to draw.  While
// the program runs and while its frames play, the lips are hidden.
// ------------------------------------------------------------------------
require math
require daslib/fio
require daslib/json_boost
require daslib/strings_boost

struct SelfFrame {
    duration : float = 0.016
    x1 : float = 0.0
    y1 : float = 0.0
    x2 : float = 0.0
    y2 : float = 0.0
    x3 : float = 0.0
    y3 : float = 0.0
    r : float = 1.0
    g : float = 0.12
    b : float = 0.18
}

struct SelfState {
    id : string = ""
    running : bool = false
    script : string = ""
    frames : array<SelfFrame>
}

def self_state_read(path : string; var state : SelfState&; var error : string&) : bool {
    error = ""
    if (!fexist(path)) {
        error = "self state not found"
        return false
    }
    let text = fread(path)
    var parsed = SelfState()
    if (!sscan_json(text, parsed)) {
        error = "invalid self state"
        return false
    }
    state := parsed
    return true
}

def self_state_write(path : string; state : SelfState) : bool {
    mkdir_rec(dir_name(path))
    return fwrite(path, sprint_json(state, false))
}

def private self_clamp01(v : float) : float {
    return clamp(v, 0.0, 1.0)
}

def self_frame_area2(frame : SelfFrame) : float {
    //! Twice the signed area in normalized window coordinates.
    return abs((frame.x2 - frame.x1) * (frame.y3 - frame.y1) -
               (frame.x3 - frame.x1) * (frame.y2 - frame.y1))
}

def self_visible_frame(frame : SelfFrame) : SelfFrame {
    //! The model's code owns motion and color.  This display-side guard
    //! only keeps the agent's body a visible triangle: when the supplied
    //! vertices collapse to a point or a line, rebuild a normal Triangle
    //! around the same centroid.  A real non-degenerate triangle is kept.
    var f = frame
    if (self_frame_area2(f) >= 0.0002) return f
    let cx = clamp((f.x1 + f.x2 + f.x3) / 3.0, 0.15, 0.85)
    let cy = clamp((f.y1 + f.y2 + f.y3) / 3.0, 0.15, 0.85)
    f.x1 = cx - 0.11
    f.y1 = cy + 0.06
    f.x2 = cx + 0.11
    f.y2 = cy + 0.06
    f.x3 = cx
    f.y3 = cy - 0.12
    return f
}
    def self_parse_output(text : string; var frames : array<SelfFrame>&) {
    //! Extract only protocol lines; all other program output is ignored.
    var total = 0.0
    for (line in split(text, "\n")) {
        if (length(frames) >= 1800 || total >= 30.0) break
        if (!starts_with(line, "TRIANGLE_FRAME ")) continue
        let parts <- split_by_chars(line, " \t\r")
        var clean : array<string>
        for (p in parts) {
            if (!empty(p)) { clean |> push(p) }
        }
        // marker + duration + six coordinates + three color channels
        if (length(clean) < 11) continue
        var frame = SelfFrame(
            duration = clamp(to_float(clean[1]), 0.005, 1.0),
            x1 = self_clamp01(to_float(clean[2])),
            y1 = self_clamp01(to_float(clean[3])),
            x2 = self_clamp01(to_float(clean[4])),
            y2 = self_clamp01(to_float(clean[5])),
            x3 = self_clamp01(to_float(clean[6])),
            y3 = self_clamp01(to_float(clean[7])),
            r = self_clamp01(to_float(clean[8])),
            g = self_clamp01(to_float(clean[9])),
            b = self_clamp01(to_float(clean[10])))
        total += frame.duration
        if (total > 30.0) break
        frames |> push(self_visible_frame(frame))
    }
}

def self_total_duration(frames : array<SelfFrame>) : float {
    var total = 0.0
    for (frame in frames) {
        total += frame.duration
    }
    return total
}

def self_lips_hidden(running, playing : bool) : bool {
    return running || playing
}

def self_frames_animated(frames : array<SelfFrame>) : bool {
    //! A self-program must actually animate: at least one later pose (or
    //! its colour) must differ from the first.  A loop of identical frames
    //! is a valid program but not a visible motion/emotion.
    if (length(frames) < 2) return false
    let first = frames[0]
    for (f in frames) {
        if (abs(f.x1 - first.x1) > 0.00001 || abs(f.y1 - first.y1) > 0.00001 ||
            abs(f.x2 - first.x2) > 0.00001 || abs(f.y2 - first.y2) > 0.00001 ||
            abs(f.x3 - first.x3) > 0.00001 || abs(f.y3 - first.y3) > 0.00001 ||
            abs(f.r - first.r) > 0.00001 || abs(f.g - first.g) > 0.00001 ||
            abs(f.b - first.b) > 0.00001) {
            return true
        }
    }
    return false
}

def self_advance(frames : array<SelfFrame>; dt : float; var index : int&; var frame_elapsed : float&) : bool {
    //! Advance through agent-authored frames; false when playback is over.
    if (empty(frames)) return false
    frame_elapsed += dt
    while (index < length(frames) && frame_elapsed >= frames[index].duration) {
        frame_elapsed -= frames[index].duration
        index ++
    }
    return index < length(frames)
}

def self_frame_points(frame : SelfFrame; w, h : float) : array<float2> {
    var pts : array<float2>
    pts |> push(float2(frame.x1 * w, frame.y1 * h))
    pts |> push(float2(frame.x2 * w, frame.y2 * h))
    pts |> push(float2(frame.x3 * w, frame.y3 * h))
    return <- pts
}
