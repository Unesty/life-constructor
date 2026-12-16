options gen2
// ------------------------------------------------------------------------
// Forest Maze raster - the theater-style single triangle.
// Rule R1 is ENGINE-WIDE (user 2026-09-12): one triangle per frame, one
// buffer, one shader, one draw pass; the single-color background clear
// in I3.frame_begin is the only extra pass. The visible scene (hedges,
// moss floor, pines, the exit glow pillar) is CPU-projected exactly
// like game/theater.das projects obj models: world -> eye -> near-plane
// fan clip -> pixel coords, flat vertex color per triangle with the
// distance fog mixed in on the CPU. Each frame draws the NEXT triangle
// of the clipped list - the pen cycles the view face by face, like the
// theater cycles a model. While a scan runs, the frame's triangle is
// the scan's 1 px text stamp (pixfont trace_stamp). This module draws
// ONLY through the public engine API (engine/api.das: the global
// I3 handle, I3.tri and friends) - extra passes/shaders/buffers are impossible by
// construction, the renderer internals are not even visible here.
// ------------------------------------------------------------------------
require math
require ../engine/pixfont.das
require ../engine/api.das
require ../maze/maze_sim.das

// a triangle: world coords when stored in mzr_world, pixel coords when
// queued into mzr_list (az/bz/cz unused there)
struct WTri {
    ax : float
    ay : float
    az : float
    bx : float
    by : float
    bz : float
    cx : float
    cy : float
    cz : float
    cr : float
    cg : float
    cb : float
}

var mzr_world : array<WTri>     // static scene of the current seed
var mzr_anim : array<int>       // per-face animation kind (0 = static,
                                // 1..4 = water shimmer phase)
var mzr_next_anim = 0           // flag consumed by the next mzr_wtri
var mzr_ex : array<float3>      // scratch: eye-space tri (preallocated)
var mzr_outv : array<float3>    // scratch: near-clipped fan (preallocated)
var mzr_built_seed = -1
var mzr_list : array<WTri>      // clipped + projected + fogged, per frame
var mzr_pen = 0                 // the face index this frame shows
var mzr_cyaw = 1.0
var mzr_syaw = 0.0

var MZR_FOCAL = 0.0                            // fov 65 deg vertical (set in mzr_init)
let MZR_NEAR  = 0.08
let MZR_EYE   = 0.55
// visibility: the fog reaches the grey background at 2 m, so anything
// farther is indistinguishable from the background (user request)
let MZR_VIS      = 2.0
let MZR_FOG_GRAY = 0.5

// linear transmittance: 1 at the eye, 0 at MZR_VIS and beyond
def mzr_fog(d : float) : float {
    var f = 1.0 - d / MZR_VIS
    if (f < 0.0) { f = 0.0 }
    if (f > 1.0) { f = 1.0 }
    return f
}

def mzr_fmin(a, b : float) : float { return a < b ? a : b }
def mzr_fmax(a, b : float) : float { return a > b ? a : b }

def mzr_wtri(ax, ay, az, bx, by, bz, cx, cy, cz : float; cr, cg, cb : float) {
    push(mzr_world, WTri(ax=ax, ay=ay, az=az, bx=bx, by=by, bz=bz, cx=cx, cy=cy, cz=cz, cr=cr, cg=cg, cb=cb))
    push(mzr_anim, mzr_next_anim)
    mzr_next_anim = 0
}

def mzr_wquad(x0, y0, x1, y1, z0, z1 : float; cr, cg, cb : float) {
    mzr_wtri(x0, y0, z0, x0, y0, z1, x1, y1, z1, cr, cg, cb)
    mzr_wtri(x0, y0, z0, x1, y1, z1, x1, y1, z0, cr, cg, cb)
}

// ---- the static world of the current seed (theater-style flat colors)
def mzr_build_world {
    resize(mzr_world, 0)
    resize(mzr_anim, 0)
    mzr_next_anim = 0
    // ground plane under everything (the world grew with the maze)
    mzr_wtri(-9.0, -9.0, 0.0, float(mz_cw) + 9.0, -9.0, 0.0, float(mz_cw) + 9.0, float(mz_ch) + 9.0, 0.0, 0.30, 0.34, 0.22)
    mzr_wtri(-9.0, -9.0, 0.0, float(mz_cw) + 9.0, float(mz_ch) + 9.0, 0.0, -9.0, float(mz_ch) + 9.0, 0.0, 0.30, 0.34, 0.22)
    // moss checker inside the maze; pond cells get shimmering water
    for (cy in range(mz_ch)) {
        for (cx in range(mz_cw)) {
            if (mz_wet[cx + cy * mz_cw] == 1) {
                // water: two flat quads slightly above the ground, per-cell
                // shade variation + a shimmer phase for mzr_face_at
                var b = 0.42
                if ((cx * 7 + cy * 13) % 3 == 0) { b = 0.45 }
                elif ((cx * 7 + cy * 13) % 3 == 1) { b = 0.40 }
                mzr_next_anim = 1 + (cx + cy) % 4
                mzr_wtri(float(cx) + 0.02, float(cy) + 0.02, 0.012,
                         float(cx) + 0.98, float(cy) + 0.02, 0.012,
                         float(cx) + 0.98, float(cy) + 0.98, 0.012, 0.12, 0.33, b)
                mzr_next_anim = 1 + (cx + cy) % 4
                mzr_wtri(float(cx) + 0.02, float(cy) + 0.02, 0.012,
                         float(cx) + 0.98, float(cy) + 0.98, 0.012,
                         float(cx) + 0.02, float(cy) + 0.98, 0.012, 0.12, 0.33, b)
                continue
            }
            var g = 0.40
            if ((cx + cy) % 2 == 0) { g = 0.44 }
            mzr_wtri(float(cx) + 0.02, float(cy) + 0.02, 0.02,
                     float(cx) + 0.98, float(cy) + 0.02, 0.02,
                     float(cx) + 0.98, float(cy) + 0.98, 0.02, 0.24, g, 0.16)
            mzr_wtri(float(cx) + 0.02, float(cy) + 0.02, 0.02,
                     float(cx) + 0.98, float(cy) + 0.98, 0.02,
                     float(cx) + 0.02, float(cy) + 0.98, 0.02, 0.24, g, 0.16)
        }
    }
    // hedge walls
    for (xi in range(mz_cw + 1)) {
        for (yi in range(mz_ch)) {
            if (mz_vw[mz_vi(xi, yi)] == 1) {
                var g = 0.34
                if ((xi + yi) % 2 == 0) { g = 0.38 }
                mzr_wquad(float(xi), float(yi), float(xi), float(yi) + 1.0, 0.0, 1.3, 0.14, g, 0.16)
            }
        }
    }
    for (yi in range(mz_ch + 1)) {
        for (xi in range(mz_cw)) {
            if (mz_hw[mz_hi(xi, yi)] == 1) {
                var g = 0.34
                if ((xi + yi) % 2 == 0) { g = 0.38 }
                mzr_wquad(float(xi), float(yi), float(xi) + 1.0, float(yi), 0.0, 1.3, 0.14, g, 0.16)
            }
        }
    }
    // the forest around the maze + the scenery inside (clearings, ponds)
    for (i in range(length(mz_tx))) {
        mzr_object(mz_tx[i], mz_ty[i], mz_th[i], mz_tc[i])
    }
    for (i in range(length(mz_ix))) {
        mzr_object(mz_ix[i], mz_iy[i], mz_ih[i], mz_ik[i])
    }
}

// one scenery object (theater-style flat colors). kinds:
// 0-2 pines (canopy shades), 3 birch (pale trunk + pale crown),
// 4 bush (two small tiers), 5 boulder (one grey cone), 6 reeds
def mzr_object(x, y, h : float; kind : int) {
    if (kind <= 2 || kind == 3) {
        // trunk: 2 crossed thin quads (pale for the birch)
        var tr = float3(0.42, 0.28, 0.16)
        var canopy = float3(0.16, 0.42, 0.2)
        if (kind == 1) { canopy = float3(0.2, 0.5, 0.22) }
        elif (kind == 2) { canopy = float3(0.13, 0.36, 0.24) }
        elif (kind == 3) {
            tr = float3(0.72, 0.70, 0.58)
            canopy = float3(0.34, 0.54, 0.24)
        }
        mzr_wquad(x - 0.09, y, x + 0.09, y, 0.0, h * 0.4, tr.x, tr.y, tr.z)
        mzr_wquad(x, y - 0.09, x, y + 0.09, 0.0, h * 0.4, tr.x, tr.y, tr.z)
        var tier = 0
        while (tier < 3) {
            let zb = h * (0.28 + float(tier) * 0.16)
            let za = h * (0.5 + float(tier) * 0.18)
            let rr = (1.1 - float(tier) * 0.28) * (0.8 + h * 0.1)
            let rot = float(tier) * 0.55
            var k = 0
            while (k < 3) {
                let a0 = rot + float(k) * 2.0943951
                let a1 = rot + float(k + 1) * 2.0943951
                mzr_wtri(x, y, za,
                         x + cos(a0) * rr, y + sin(a0) * rr, zb,
                         x + cos(a1) * rr, y + sin(a1) * rr, zb,
                         canopy.x, canopy.y, canopy.z)
                k = k + 1
            }
            tier = tier + 1
        }
    } elif (kind == 4) {
        // bush: two small cone tiers, no trunk
        var tier = 0
        while (tier < 2) {
            let zb = float(tier) * h * 0.3
            let za = h * (0.55 + float(tier) * 0.4)
            let rr = 0.34 - float(tier) * 0.12
            let rot = float(tier) * 0.8
            var k = 0
            while (k < 3) {
                let a0 = rot + float(k) * 2.0943951
                let a1 = rot + float(k + 1) * 2.0943951
                mzr_wtri(x, y, za,
                         x + cos(a0) * rr, y + sin(a0) * rr, zb,
                         x + cos(a1) * rr, y + sin(a1) * rr, zb,
                         0.2, 0.45, 0.2)
                k = k + 1
            }
            tier = tier + 1
        }
    } elif (kind == 5) {
        // boulder: one squat grey cone
        var k = 0
        while (k < 3) {
            let a0 = float(k) * 2.0943951 + 0.5
            let a1 = float(k + 1) * 2.0943951 + 0.5
            mzr_wtri(x, y, h,
                     x + cos(a0) * 0.34, y + sin(a0) * 0.34, 0.0,
                     x + cos(a1) * 0.34, y + sin(a1) * 0.34, 0.0,
                     0.46, 0.45, 0.42)
            k = k + 1
        }
    } else {
        // reeds: three crossed thin tall quads, yellow-green
        var k = 0
        while (k < 3) {
            let a = float(k) * 1.0471976 + 0.4
            let dx = cos(a) * 0.05
            let dy = sin(a) * 0.05
            mzr_wquad(x - dx, y - dy, x + dx, y + dy, 0.0, h, 0.55, 0.52, 0.2)
            k = k + 1
        }
    }
}

// ---- clip one world triangle at the near plane, project to pixels,
// fog the flat color, cull off-screen, queue the fan triangles
def mzr_clip_push(t : WTri) {
    resize(mzr_ex, 0)
    resize(mzr_outv, 0)
    let dxa = t.ax - fp_x
    let dya = t.ay - fp_y
    push(mzr_ex, float3(dxa * mzr_syaw - dya * mzr_cyaw, t.az - MZR_EYE, dxa * mzr_cyaw + dya * mzr_syaw))
    let dxb = t.bx - fp_x
    let dyb = t.by - fp_y
    push(mzr_ex, float3(dxb * mzr_syaw - dyb * mzr_cyaw, t.bz - MZR_EYE, dxb * mzr_cyaw + dyb * mzr_syaw))
    let dxc = t.cx - fp_x
    let dyc = t.cy - fp_y
    push(mzr_ex, float3(dxc * mzr_syaw - dyc * mzr_cyaw, t.cz - MZR_EYE, dxc * mzr_cyaw + dyc * mzr_syaw))
    if (mzr_ex[0].z <= MZR_NEAR && mzr_ex[1].z <= MZR_NEAR && mzr_ex[2].z <= MZR_NEAR) {
        return
    }
    // fully beyond the 2 m visibility limit: nothing but grey fog
    if (mzr_ex[0].z > MZR_VIS && mzr_ex[1].z > MZR_VIS && mzr_ex[2].z > MZR_VIS) {
        return
    }
    for (i in range(3)) {
        let a = mzr_ex[i]
        let b = mzr_ex[(i + 1) % 3]
        let da = a.z - MZR_NEAR
        let db = b.z - MZR_NEAR
        if (da >= 0.0) {
            push(mzr_outv, a)
        }
        if ((da >= 0.0 && db < 0.0) || (da < 0.0 && db >= 0.0)) {
            let tt = (MZR_NEAR - a.z) / (b.z - a.z)
            push(mzr_outv, float3(a.x + (b.x - a.x) * tt, a.y + (b.y - a.y) * tt, MZR_NEAR))
        }
    }
    let n = length(mzr_outv)
    if (n < 3) {
        return
    }
    let dmid = (mzr_ex[0].z + mzr_ex[1].z + mzr_ex[2].z) / 3.0
    let f = mzr_fog(dmid)
    // mix toward the grey fog color (not black) so the 2 m limit
    // dissolves into the grey background
    let cr = t.cr * f + MZR_FOG_GRAY * (1.0 - f)
    let cg = t.cg * f + MZR_FOG_GRAY * (1.0 - f)
    let cb = t.cb * f + MZR_FOG_GRAY * (1.0 - f)
    var k = 1
    while (k < n - 1) {
        let p0 = mzr_outv[0]
        let p1 = mzr_outv[k]
        let p2 = mzr_outv[k + 1]
        let ax = 640.0 + p0.x / p0.z * MZR_FOCAL
        let ay = 400.0 - p0.y / p0.z * MZR_FOCAL
        let bx = 640.0 + p1.x / p1.z * MZR_FOCAL
        let by = 400.0 - p1.y / p1.z * MZR_FOCAL
        let cx = 640.0 + p2.x / p2.z * MZR_FOCAL
        let cy = 400.0 - p2.y / p2.z * MZR_FOCAL
        let minx = mzr_fmin(mzr_fmin(ax, bx), cx)
        let maxx = mzr_fmax(mzr_fmax(ax, bx), cx)
        let miny = mzr_fmin(mzr_fmin(ay, by), cy)
        let maxy = mzr_fmax(mzr_fmax(ay, by), cy)
        if (minx > float(I3.scr_w()) + 128.0 || maxx < -128.0 || miny > float(I3.scr_h()) + 128.0 || maxy < -128.0) {
            k = k + 1
            continue
        }
        push(mzr_list, WTri(ax=ax, ay=ay, az=0.0, bx=bx, by=by, bz=0.0, cx=cx, cy=cy, cz=0.0, cr=cr, cg=cg, cb=cb))
        k = k + 1
    }
}

// ---- the frame's one triangle: the next drawable face of the view.
// Faces are indexed over [world tris, 4 pillar tris]; only the ONE face
// the pen lands on is clipped/projected (fully behind-near or culled
// faces are skipped in the same frame budget - the pen never draws
// more than one triangle).
def mzr_face_at(i : int) : WTri {
    if (i < length(mzr_world)) {
        var t = mzr_world[i]
        if (mzr_anim[i] > 0) {
            // water shimmer: a slow brightness wave over the pond faces
            let w = 0.88 + 0.12 * sin(mz_time * 2.4 + float(mzr_anim[i]) * 1.9)
            t.cr = t.cr * w
            t.cg = t.cg * w
            t.cb = t.cb * w
        }
        return t
    }
    let ex = float(mz_ex_cx) + 0.5
    let ey = float(mz_ex_cy) + 0.5
    let pulse = 1.0 + sin(mz_time * 3.0) * 0.12
    let hw = 0.28 * pulse
    let k = i - length(mzr_world)     // 0..3: the pulsing cyan cross-quads
    if (k == 0) {
        return WTri(ax=ex - hw, ay=ey, az=0.0, bx=ex - hw, by=ey, bz=1.7, cx=ex + hw, cy=ey, cz=1.7, cr=0.3, cg=1.0, cb=0.9)
    } elif (k == 1) {
        return WTri(ax=ex - hw, ay=ey, az=0.0, bx=ex + hw, by=ey, bz=1.7, cx=ex + hw, cy=ey, cz=0.0, cr=0.3, cg=1.0, cb=0.9)
    } elif (k == 2) {
        return WTri(ax=ex, ay=ey - hw, az=0.0, bx=ex, by=ey - hw, bz=1.7, cx=ex, cy=ey + hw, cz=1.7, cr=0.3, cg=1.0, cb=0.9)
    }
    return WTri(ax=ex, ay=ey - hw, az=0.0, bx=ex, by=ey + hw, bz=1.7, cx=ex, cy=ey + hw, cz=0.0, cr=0.3, cg=1.0, cb=0.9)
}

def mzr_pen_frame {
    if (mzr_built_seed != mz_cur_seed) {
        mzr_build_world()
        mzr_built_seed = mz_cur_seed
        mzr_pen = 0
    }
    mzr_cyaw = cos(fp_yaw)
    mzr_syaw = sin(fp_yaw)
    let n = length(mzr_world) + 4
    var tries = 0
    while (tries < n) {
        if (mzr_pen >= n) {
            mzr_pen = 0
        }
        resize(mzr_list, 0)
        mzr_clip_push(mzr_face_at(mzr_pen))
        if (length(mzr_list) > 0) {
            let t = mzr_list[0]
            mzr_pen = mzr_pen + 1
            I3.tri(t.ax, t.ay, t.bx, t.by, t.cx, t.cy, float3(t.cr, t.cg, t.cb))
            return
        }
        mzr_pen = mzr_pen + 1
        tries = tries + 1
    }
    // nothing drawable this frame (never observed): print loudly - a
    // silent gap here would look exactly like the old frame-0 bug
    print("MAZE RENDER WARNING: no drawable face this frame (pen {mzr_pen} of {n})\n")
}

// ---- the frame's one triangle, scans included (dispatch like gm_frame)
def mzr_frame {
    if (scan_on) {
        trace_stamp()
    } else {
        mzr_pen_frame()
    }
}

// reset the pen/camera state without re-initialising the renderer
// (the shared engine already owns the GL context when the maze is
// entered from the OneTri menu)
def mzr_setup {
    mzr_built_seed = -1
    mzr_pen = 0
    MZR_FOCAL = float(I3.scr_h()) * 0.5 * 1.5697
    I3.bg(MZR_FOG_GRAY, MZR_FOG_GRAY, MZR_FOG_GRAY)
}

def mzr_init(backend : RenderBackend) {
    mzr_setup()
    I3.init(backend)
}
