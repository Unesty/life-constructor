options gen2
// ------------------------------------------------------------------------
// OneTri theater mode - ported from the verified 2022 build with
// unchanged data and formulas (requirement R5). Still one polygon: the
// single triangle shows polygon #tri_idx of the model, a different one
// every frame, in sequence; after 4 s the label is traced once by the
// same triangle; click loads the next model.
// Obj parser: minimal state machine ("v x y z" and "f a b c ..." lines,
// n-gons fan-triangulated, v/vt/vn accepted); vertices are centered and
// fitted into a unit cube. models/*.obj are THE single data source -
// a missing or empty model is a broken install and fails LOUDLY (no
// duplicated embedded copies anymore; user: "проект легче и понятнее").
// ------------------------------------------------------------------------
require math
require daslib/fio
require ../engine/api.das
require ../engine/pixfont.das
require ../game/game_shared.das

var tvx : array<float>
var tvy : array<float>
var tvz : array<float>
var tri : array<int>
var fidx : array<int>
var model_list : array<string>
var model_names : array<string>

var vcomp = 0
var tri_count = 0
var tri_idx = 0
var theater_t = 0.0
var ry = 0.0
var model_i = 0
var model_name : string = "CUBE"

// label tracing (one-shot, unlike the looping scans)
var theater_pt = 0.0
var theater_tf = 0
var theater_trace = false

def th_init_models {
    resize(model_list, 0)
    resize(model_names, 0)
    push(model_list, "models/cube.obj")
    push(model_list, "models/pyramid.obj")
    push(model_list, "models/crystal.obj")
    push(model_list, "models/ship.obj")
    push(model_names, "CUBE")
    push(model_names, "PYRAMID")
    push(model_names, "CRYSTAL")
    push(model_names, "STARSHIP")
}

def push_vert_comp(neg : bool; ipart : int; fpart : float) {
    var v = float(ipart) + fpart
    if (neg) {
        v = -v
    }
    if (vcomp == 0) {
        push(tvx, v)
    } elif (vcomp == 1) {
        push(tvy, v)
    } elif (vcomp == 2) {
        push(tvz, v)
    }
    vcomp = vcomp + 1
}

def push_face_idx(neg : bool; ipart : int) {
    let n = length(tvx)
    var idx = 0
    if (neg) {
        idx = n - ipart
    } else {
        idx = ipart - 1
    }
    if (idx >= 0 && idx < n) {
        push(fidx, idx)
    }
}

def finish_face {
    let m = length(fidx)
    var k = 1
    while (k + 1 < m) {
        push(tri, fidx[0])
        push(tri, fidx[k])
        push(tri, fidx[k + 1])
        k = k + 1
    }
}

def load_obj(path : string) {
    resize(tvx, 0)
    resize(tvy, 0)
    resize(tvz, 0)
    resize(tri, 0)
    tri_count = 0
    tri_idx = 0
    var exists = false
    var body = ""
    fopen(path, "rb") $(f) {
        if (f != null) {
            exists = true
            let data = fread(f)
            body = data
        }
    }
    if (exists == false) {
        print("obj missing {path}\n")
        return
    }
    parse_obj(body)
}

// Minimal .obj loader state machine (direct port; vertices must come
// before faces - true for all our models).
// modes: 0 between lines, 1 after 'v', 2 after 'f', 3 in vertex body,
// 4 in face body, 5 skip to end of line.
def parse_obj(txt : string) {
    resize(tvx, 0)
    resize(tvy, 0)
    resize(tvz, 0)
    resize(tri, 0)
    tri_count = 0
    tri_idx = 0
    var mode = 0
    var neg = false
    var ipart = 0
    var fpart = 0.0
    var fdiv = 1.0
    var in_frac = false
    var have_dig = false
    var skip_tok = false
    for (c in txt) {
        if (mode == 0) {
            if (c == 118) {          // 'v'
                mode = 1
            } elif (c == 102) {      // 'f'
                mode = 2
            } elif (c == 10) {       // newline
                mode = 0
            } elif (c == 32) {       // space
                mode = 0
            } else {
                mode = 5
            }
        } elif (mode == 1) {
            if (c == 32) {
                mode = 3
                vcomp = 0
                neg = false
                ipart = 0
                fpart = 0.0
                fdiv = 1.0
                in_frac = false
                have_dig = false
            } elif (c == 10) {
                mode = 0
            } else {
                mode = 5
            }
        } elif (mode == 2) {
            if (c == 32) {
                mode = 4
                resize(fidx, 0)
                neg = false
                ipart = 0
                have_dig = false
                skip_tok = false
            } elif (c == 10) {
                mode = 0
            } else {
                mode = 5
            }
        } elif (mode == 3) {
            if (c == 10) {
                if (have_dig) {
                    push_vert_comp(neg, ipart, fpart)
                }
                mode = 0
            } elif (c == 32) {
                if (have_dig) {
                    push_vert_comp(neg, ipart, fpart)
                    neg = false
                    ipart = 0
                    fpart = 0.0
                    fdiv = 1.0
                    in_frac = false
                    have_dig = false
                }
            } elif (c == 45) {       // '-'
                neg = true
            } elif (c == 46) {       // '.'
                in_frac = true
            } else {
                var dv3 = -1
                if (c >= 48 && c <= 57) {
                    dv3 = c - 48
                }
                if (dv3 >= 0) {
                    have_dig = true
                    if (in_frac) {
                        fdiv = fdiv * 10.0
                        fpart = fpart + float(dv3) / fdiv
                    } else {
                        ipart = ipart * 10 + dv3
                    }
                }
            }
        } elif (mode == 4) {
            if (c == 10) {
                if (have_dig && skip_tok == false) {
                    push_face_idx(neg, ipart)
                }
                finish_face()
                mode = 0
            } elif (c == 32) {
                if (skip_tok) {
                    skip_tok = false
                    neg = false
                    ipart = 0
                    have_dig = false
                } elif (have_dig) {
                    push_face_idx(neg, ipart)
                    neg = false
                    ipart = 0
                    have_dig = false
                }
            } elif (c == 47) {       // '/'
                if (have_dig && skip_tok == false) {
                    push_face_idx(neg, ipart)
                }
                skip_tok = true
                neg = false
                ipart = 0
                have_dig = false
            } elif (c == 45) {       // '-'
                if (skip_tok == false) {
                    neg = true
                }
            } else {
                var dv4 = -1
                if (c >= 48 && c <= 57) {
                    dv4 = c - 48
                }
                if (dv4 >= 0 && skip_tok == false) {
                    have_dig = true
                    ipart = ipart * 10 + dv4
                }
            }
        } else {
            if (c == 10) {
                mode = 0
            }
        }
    }
    if (mode == 3 && have_dig) {
        push_vert_comp(neg, ipart, fpart)
    }
    if (mode == 4) {
        if (have_dig && skip_tok == false) {
            push_face_idx(neg, ipart)
        }
        finish_face()
    }
    // normalize: center and fit into the unit cube
    let n = length(tvx)
    if (n > 0) {
        var cx = 0.0
        var cy = 0.0
        var cz = 0.0
        var i = 0
        while (i < n) {
            cx = cx + tvx[i]
            cy = cy + tvy[i]
            cz = cz + tvz[i]
            i = i + 1
        }
        cx = cx / float(n)
        cy = cy / float(n)
        cz = cz / float(n)
        var mx = 0.0001
        i = 0
        while (i < n) {
            var ax = tvx[i] - cx
            if (ax < 0.0) { ax = -ax }
            if (ax > mx) { mx = ax }
            var ay = tvy[i] - cy
            if (ay < 0.0) { ay = -ay }
            if (ay > mx) { mx = ay }
            var az = tvz[i] - cz
            if (az < 0.0) { az = -az }
            if (az > mx) { mx = az }
            i = i + 1
        }
        i = 0
        while (i < n) {
            tvx[i] = (tvx[i] - cx) / mx
            tvy[i] = (tvy[i] - cy) / mx
            tvz[i] = (tvz[i] - cz) / mx
            i = i + 1
        }
    }
    tri_count = length(tri) / 3
    tri_idx = 0
    print("parsed {n} verts {tri_count} tris\n")
}

def load_model(k : int) {
    model_i = k
    load_obj(model_list[k])
    if (tri_count == 0) {
        panic("THEATER ERROR: model '{model_list[k]}' is missing or empty (run from the project root)")
    }
    model_name = model_names[k]
}

def project_vert(i : int) : float2 {
    let SW = float(I3.scr_w())
    let SH = float(I3.scr_h())
    var x = tvx[i]
    var y = tvy[i]
    var z = tvz[i]
    let rx = 0.5 + sin(theater_t * 0.3) * 0.25
    var y1 = y * cos(rx) - z * sin(rx)
    var z1 = y * sin(rx) + z * cos(rx)
    y = y1
    z = z1
    let x1 = x * cos(ry) + z * sin(ry)
    let z2 = -x * sin(ry) + z * cos(ry)
    x = x1
    z = z2
    let k = 3.2 / (3.2 + z)
    var s = SW
    if (SH < s) {
        s = SH
    }
    s = s * 0.3
    return float2(SW * 0.5 + x * s * k, SH * 0.5 - y * s * k)
}

def build_theater_label {
    let shown = tri_idx + 1
    build_scan("{model_name} {shown}/{tri_count}", 16, 40, 5, false)
    build_scan("CLICK NEXT MODEL", 16, I3.scr_h() - 80, 4, true)
}

def update_theater(dt : float) {
    theater_t = theater_t + dt
    if (theater_trace) {
        return
    }
    ry = ry + dt * 0.7
    theater_pt = theater_pt + dt
    // the effect: next polygon of the model, every frame, in sequence
    if (tri_count > 0) {
        tri_idx = (tri_idx + 1) % tri_count
    }
    if (theater_pt >= 4.0) {
        theater_trace = true
        theater_tf = 0
        build_theater_label()
    }
}

// trace advance for the theater label (one-shot): replicated from the
// old draw() head logic
def th_trace_frame {
    if (gs == GameState.theater && theater_trace) {
        theater_tf = theater_tf + 1
        if (theater_tf >= scan_total && scan_total > 0) {
            theater_trace = false
            scan_on = false
            theater_pt = 0.0
        } else {
            trace_tick()
        }
    } else {
        trace_tick()
    }
}

// the frame's one triangle while in the theater state
def th_draw {
    if (theater_trace && scan_on) {
        trace_stamp()
    } elif (tri_count > 0) {
        let rr = 0.5 + 0.5 * sin(theater_t * 4.0)
        let gg = 0.5 + 0.5 * sin(theater_t * 4.0 + 2.1)
        let bb = 0.5 + 0.5 * sin(theater_t * 4.0 + 4.2)
        let q0 = project_vert(tri[tri_idx * 3])
        let q1 = project_vert(tri[tri_idx * 3 + 1])
        let q2 = project_vert(tri[tri_idx * 3 + 2])
        I3.tri(q0.x, q0.y, q1.x, q1.y, q2.x, q2.y, float3(rr, gg, bb))
    } else {
        let e0 = tri_vert(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 60.0, theater_t, 0)
        let e1 = tri_vert(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 60.0, theater_t, 1)
        let e2 = tri_vert(float(I3.scr_w()) * 0.5, float(I3.scr_h()) * 0.5, 60.0, theater_t, 2)
        I3.tri(e0.x, e0.y, e1.x, e1.y, e2.x, e2.y, float3(0.4, 0.4, 0.4))
    }
}
