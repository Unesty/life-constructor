options gen2
options indenting = 4
// ------------------------------------------------------------------------
// Triangle AI chat - the full-screen four-triangle mouth.
//
// The reference shape is the supplied Blender model chat/lips.obj: six
// vertices in the XZ plane and exactly four triangular faces.  The loader
// below keeps that shape, scales it proportionally to the window and
// separates the upper/lower lips for text-driven lip-sync.  Face winding
// alternates (+ - + -) and the fill is red.
// ------------------------------------------------------------------------
require math
require daslib/fio
require daslib/strings_boost
require daslib/strings_convert
require daslib/utf8_utils

struct MouthTri {
    a : float2
    b : float2
    c : float2
    shade : float
}

struct MouthModel {
    verts : array<float2>   // model-space XZ (OBJ x,z)
    faces : array<int>      // three indices per triangle
    top : int = -1
    inner_top : int = -1
    left : int = -1
    right : int = -1
    inner_bottom : int = -1
    bottom : int = -1
    x_min : float = 0.0
    x_max : float = 0.0
    z_min : float = 0.0
    z_max : float = 0.0
    loaded : bool = false
    from_file : bool = false
}

var g_mouth_model = MouthModel()

def mouth_cross(a, b, c : float2) : float {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

def private mouth_obj_index(token : string) : int {
    let slash = find(token, "/")
    let raw = slash >= 0 ? slice(token, 0, slash) : token
    return to_int(raw) - 1
}

def private mouth_set_indices(var model : MouthModel&) : bool {
    let n = length(model.verts)
    if (n < 6 || length(model.faces) != 12) return false
    model.top = 0
    model.bottom = 0
    model.left = 0
    model.right = 0
    model.x_min = model.verts[0].x
    model.x_max = model.verts[0].x
    model.z_min = model.verts[0].y
    model.z_max = model.verts[0].y
    for (i in range(1, n)) {
        let p = model.verts[i]
        if (p.y > model.verts[model.top].y) { model.top = i }
        if (p.y < model.verts[model.bottom].y) { model.bottom = i }
        if (p.x < model.verts[model.left].x) { model.left = i }
        if (p.x > model.verts[model.right].x) { model.right = i }
        model.x_min = min(model.x_min, p.x)
        model.x_max = max(model.x_max, p.x)
        model.z_min = min(model.z_min, p.y)
        model.z_max = max(model.z_max, p.y)
    }
    var rest : array<int>
    for (i in range(n)) {
        if (i != model.top && i != model.bottom && i != model.left && i != model.right) {
            rest |> push(i)
        }
    }
    if (length(rest) != 2) return false
    model.inner_top = model.verts[rest[0]].y > model.verts[rest[1]].y ? rest[0] : rest[1]
    model.inner_bottom = model.verts[rest[0]].y > model.verts[rest[1]].y ? rest[1] : rest[0]
    return true
}

def private mouth_use_builtin {
    // Exact copy of chat/lips.obj, used only if the file is unavailable.
    g_mouth_model = MouthModel()
    g_mouth_model.verts |> push(float2(0.0, 0.004953))     // 1 inner top
    g_mouth_model.verts |> push(float2(0.0, 0.022476))     // 2 top
    g_mouth_model.verts |> push(float2(-0.1, 0.0))         // 3 left
    g_mouth_model.verts |> push(float2(0.1, 0.0))          // 4 right
    g_mouth_model.verts |> push(float2(0.0, -0.034306))    // 5 bottom
    g_mouth_model.verts |> push(float2(0.0, -0.005047))    // 6 inner bottom
    let faces <- [0, 2, 1, 1, 3, 0, 5, 3, 4, 4, 2, 5]
    g_mouth_model.faces := faces
    g_mouth_model.loaded = mouth_set_indices(g_mouth_model)
    g_mouth_model.from_file = false
}

def mouth_load_obj(path : string) : bool {
    //! Load the supplied four-triangle OBJ.  Returns false for a missing or
    //! incompatible file; the built-in copy is then used by mouth_build().
    if (!fexist(path)) return false
    let text = fread(path)
    var model = MouthModel()
    for (line in split(text, "\n")) {
        let parts <- split_by_chars(line, " \t\r")
        var tok : array<string>
        for (p in parts) {
            if (!empty(p)) { tok |> push(p) }
        }
        if (empty(tok)) continue
        if (tok[0] == "v" && length(tok) >= 4) {
            model.verts |> push(float2(to_float(tok[1]), to_float(tok[3])))
        } elif (tok[0] == "f" && length(tok) >= 4) {
            var idx : array<int>
            for (i in range(1, length(tok))) {
                idx |> push(mouth_obj_index(tok[i]))
            }
            for (i in range(1, length(idx) - 1)) {
                model.faces |> push(idx[0])
                model.faces |> push(idx[i])
                model.faces |> push(idx[i + 1])
            }
        }
    }
    if (!mouth_set_indices(model)) return false
    model.loaded = true
    model.from_file = true
    g_mouth_model := model
    return true
}

def mouth_model_from_file() : bool {
    return g_mouth_model.loaded && g_mouth_model.from_file
}

def private mouth_ensure_model {
    return if (g_mouth_model.loaded)
    if (!mouth_load_obj("chat/lips.obj")) {
        mouth_use_builtin()
    }
}

def mouth_build(w, h, open : float) : array<MouthTri> {
    mouth_ensure_model()
    var tris : array<MouthTri>
    let aperture = clamp(open, 0.0, 1.0)
    let model_width = max(0.0001, g_mouth_model.x_max - g_mouth_model.x_min)
    let model_height = max(0.0001, g_mouth_model.z_max - g_mouth_model.z_min)
    let x_mid = (g_mouth_model.x_max + g_mouth_model.x_min) * 0.5
    let z_mid = (g_mouth_model.z_max + g_mouth_model.z_min) * 0.5
    // Fit both the closed model and its widest open pose, preserving aspect.
    let scale = min(w * 0.94 / model_width, h * 0.82 / (model_height * 1.8))
    let cx = w * 0.5
    let cy = h * 0.47
    let lift = aperture * model_height * 0.4
    let shades <- [1.00, 0.78, 0.90, 0.66]
    for (f in range(4)) {
        var p : array<float2>
        for (k in range(3)) {
            let idx = g_mouth_model.faces[f * 3 + k]
            var v = g_mouth_model.verts[idx]
            if (idx == g_mouth_model.top || idx == g_mouth_model.inner_top) {
                v.y += lift
            } elif (idx == g_mouth_model.bottom || idx == g_mouth_model.inner_bottom) {
                v.y -= lift
            }
            p |> push(float2(cx + (v.x - x_mid) * scale,
                             cy - (v.y - z_mid) * scale))
        }
        var a = p[0]
        var b = p[1]
        var c = p[2]
        // Enforce alternating winding without changing the model silhouette.
        let winding = mouth_cross(a, b, c)
        let want_positive = (f % 2) == 0
        if ((winding > 0.0) != want_positive) {
            let tmp = b
            b = c
            c = tmp
        }
        tris |> push(MouthTri(a = a, b = b, c = c, shade = shades[f]))
    }
    return <- tris
}

def mouth_viseme(cp : uint) : float {
    //! Crude but deterministic text-driven lip-sync target for one code point.
    let c = utf32_to_lower(cp)
    if (c == 0u) return 0.0
    if (c == uint(' ') || c == uint('\n') || c == uint('\t')) return 0.03
    if (c == uint('.') || c == uint(',') || c == uint('!') || c == uint('?') ||
        c == uint(':') || c == uint(';') || c == uint('-')) return 0.10
    // bilabials close the mouth
    if (c == uint('m') || c == uint('b') || c == uint('p') ||
        c == 0x043Cu || c == 0x0431u || c == 0x043Fu) return 0.04
    // open vowels
    if (c == uint('a') || c == uint('e') || c == uint('i') || c == uint('o') ||
        c == uint('u') || c == uint('y') || c == 0x0430u || c == 0x0435u ||
        c == 0x0451u || c == 0x0438u || c == 0x043Eu || c == 0x0443u ||
        c == 0x044Bu || c == 0x044Du || c == 0x044Eu || c == 0x044Fu) return 0.95
    return 0.48
}
