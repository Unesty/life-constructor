options gen2
require math
require strings
require daslib/strings_boost
require ../engine/space.das

// ====================================================================
// 3D FRACTAL ACOUSTICS (ADDENDUM #25): a real volumetric tracer for
// axis-aligned boxes - the home of the Menger sponge. 3D segment/box
// LOS (slab method), 3D edge diffraction (12 edges per cube, shortest
// source->edge->listener path by ternary search on the edge, both legs
// checked with the same 3D LOS), top-2 distinct paths. The 2.5D maze
// tracer (space.das) is untouched.
// ====================================================================

var sp3_x0 : array<float>
var sp3_y0 : array<float>
var sp3_z0 : array<float>
var sp3_x1 : array<float>
var sp3_y1 : array<float>
var sp3_z1 : array<float>

def sp3_reset() {
    resize(sp3_x0, 0)
    resize(sp3_y0, 0)
    resize(sp3_z0, 0)
    resize(sp3_x1, 0)
    resize(sp3_y1, 0)
    resize(sp3_z1, 0)
}

def sp3_count() : int {
    return length(sp3_x0)
}

def sp3_add_box(x0, y0, z0, x1, y1, z1 : float) {
    push(sp3_x0, x0)
    push(sp3_y0, y0)
    push(sp3_z0, z0)
    push(sp3_x1, x1)
    push(sp3_y1, y1)
    push(sp3_z1, z1)
}

// one Menger level: 3x3x3 cells minus every cell with >= 2 middle
// coordinates (7 removed, 20 kept)
def sp3_menger1(x0, y0, z0, s : float) {
    let c = s / 3.0
    for (iz in range(3)) {
        for (iy in range(3)) {
            for (ix in range(3)) {
                let mid = (ix == 1 ? 1 : 0) + (iy == 1 ? 1 : 0) + (iz == 1 ? 1 : 0)
                if (mid < 2) {
                    sp3_add_box(x0 + float(ix) * c, y0 + float(iy) * c, z0 + float(iz) * c, x0 + float(ix + 1) * c, y0 + float(iy + 1) * c, z0 + float(iz + 1) * c)
                }
            }
        }
    }
}

// level 2: 20 copies of level 1 (400 cubes)
def sp3_menger2(x0, y0, z0, s : float) {
    let c = s / 3.0
    for (iz in range(3)) {
        for (iy in range(3)) {
            for (ix in range(3)) {
                let mid = (ix == 1 ? 1 : 0) + (iy == 1 ? 1 : 0) + (iz == 1 ? 1 : 0)
                if (mid < 2) {
                    sp3_menger1(x0 + float(ix) * c, y0 + float(iy) * c, z0 + float(iz) * c, c)
                }
            }
        }
    }
}

// level 3: 400 copies of level 1 (8000 cubes) - geometry only
def sp3_menger3(x0, y0, z0, s : float) {
    let c = s / 3.0
    for (iz in range(3)) {
        for (iy in range(3)) {
            for (ix in range(3)) {
                let mid = (ix == 1 ? 1 : 0) + (iy == 1 ? 1 : 0) + (iz == 1 ? 1 : 0)
                if (mid < 2) {
                    sp3_menger2(x0 + float(ix) * c, y0 + float(iy) * c, z0 + float(iz) * c, c)
                }
            }
        }
    }
}

// does the open segment (a,b) pass through the INTERIOR of the box?
// (boundary grazing does not block; endpoints on faces are safe)
def sp3_hits_box(ax, ay, az, bx, by, bz : float; x0, y0, z0, x1, y1, z1 : float) : bool {
    let dx = bx - ax
    let dy = by - ay
    let dz = bz - az
    var t0 = 0.0
    var t1 = 1.0
    if (abs(dx) < 1.0e-12) {
        if (ax <= x0 || ax >= x1) { return false }
    } else {
        var ta = (x0 - ax) / dx
        var tb = (x1 - ax) / dx
        if (ta > tb) {
            let tmp = ta
            ta = tb
            tb = tmp
        }
        if (ta > t0) { t0 = ta }
        if (tb < t1) { t1 = tb }
        if (t0 >= t1) { return false }
    }
    if (abs(dy) < 1.0e-12) {
        if (ay <= y0 || ay >= y1) { return false }
    } else {
        var ta = (y0 - ay) / dy
        var tb = (y1 - ay) / dy
        if (ta > tb) {
            let tmp = ta
            ta = tb
            tb = tmp
        }
        if (ta > t0) { t0 = ta }
        if (tb < t1) { t1 = tb }
        if (t0 >= t1) { return false }
    }
    if (abs(dz) < 1.0e-12) {
        if (az <= z0 || az >= z1) { return false }
    } else {
        var ta = (z0 - az) / dz
        var tb = (z1 - az) / dz
        if (ta > tb) {
            let tmp = ta
            ta = tb
            tb = tmp
        }
        if (ta > t0) { t0 = ta }
        if (tb < t1) { t1 = tb }
        if (t0 >= t1) { return false }
    }
    return t1 > 0.0 && t0 < 1.0 && t0 < t1 - 1.0e-12
}

def sp3_crossings(ax, ay, az, bx, by, bz : float) : int {
    var n = 0
    for (i in range(length(sp3_x0))) {
        if (sp3_hits_box(ax, ay, az, bx, by, bz, sp3_x0[i], sp3_y0[i], sp3_z0[i], sp3_x1[i], sp3_y1[i], sp3_z1[i])) {
            n = n + 1
        }
    }
    return n
}

def sp3_los(ax, ay, az, bx, by, bz : float) : bool {
    for (i in range(length(sp3_x0))) {
        if (sp3_hits_box(ax, ay, az, bx, by, bz, sp3_x0[i], sp3_y0[i], sp3_z0[i], sp3_x1[i], sp3_y1[i], sp3_z1[i])) {
            return false
        }
    }
    return true
}

// shortest source->edge->listener path over one box edge (ternary
// search on the edge segment; the sum of two distances is convex)
def sp3_edge_path(sx, sy, sz, lx, ly, lz : float; ax, ay, az, bx, by, bz : float) : SpEdge {
    var lo = 0.0
    var hi = 1.0
    let dx = bx - ax
    let dy = by - ay
    let dz = bz - az
    for (it in range(24)) {
        let m1 = lo + (hi - lo) / 3.0
        let m2 = hi - (hi - lo) / 3.0
        let p1x = ax + dx * m1
        let p1y = ay + dy * m1
        let p1z = az + dz * m1
        let p2x = ax + dx * m2
        let p2y = ay + dy * m2
        let p2z = az + dz * m2
        let d1x = p1x - sx
        let d1y = p1y - sy
        let d1z = p1z - sz
        let e1x = p1x - lx
        let e1y = p1y - ly
        let e1z = p1z - lz
        let f1 = sqrt(d1x * d1x + d1y * d1y + d1z * d1z) + sqrt(e1x * e1x + e1y * e1y + e1z * e1z)
        let d2x = p2x - sx
        let d2y = p2y - sy
        let d2z = p2z - sz
        let e2x = p2x - lx
        let e2y = p2y - ly
        let e2z = p2z - lz
        let f2 = sqrt(d2x * d2x + d2y * d2y + d2z * d2z) + sqrt(e2x * e2x + e2y * e2y + e2z * e2z)
        if (f1 < f2) { hi = m2 }
        else { lo = m1 }
    }
    let t = (lo + hi) * 0.5
    let px = ax + dx * t
    let py = ay + dy * t
    let pz = az + dz * t
    let ddx = px - sx
    let ddy = py - sy
    let ddz = pz - sz
    let eex = px - lx
    let eey = py - ly
    let eez = pz - lz
    let pd = sqrt(ddx * ddx + ddy * ddy + ddz * ddz) + sqrt(eex * eex + eey * eey + eez * eez)
    return SpEdge(found = 1, ex = px, ey = py, ez = pz, pd = pd)
}

def sp3_try_edge(pair : SpEdgePair; sx, sy, sz, lx, ly, lz : float; ax, ay, az, bx, by, bz : float) : SpEdgePair {
    // cheap reject: the midpoint path is an UPPER bound, so the valid
    // LOWER bound is midpd - edge_len (any point of the edge is within
    // half an edge of the midpoint per leg); only then may we prune
    let mx = (ax + bx) * 0.5
    let my = (ay + by) * 0.5
    let mz = (az + bz) * 0.5
    let dsx = mx - sx
    let dsy = my - sy
    let dsz = mz - sz
    let dlx = mx - lx
    let dly = my - ly
    let dlz = mz - lz
    let midpd = sqrt(dsx * dsx + dsy * dsy + dsz * dsz) + sqrt(dlx * dlx + dly * dly + dlz * dlz)
    let ex2 = bx - ax
    let ey2 = by - ay
    let ez2 = bz - az
    let elen = sqrt(ex2 * ex2 + ey2 * ey2 + ez2 * ez2)
    if (pair.a.found == 1 && pair.b.found == 1 && midpd - elen >= pair.b.pd) { return pair }
    let e = sp3_edge_path(sx, sy, sz, lx, ly, lz, ax, ay, az, bx, by, bz)
    if (pair.a.found == 1 && pair.b.found == 1 && e.pd >= pair.b.pd) { return pair }
    // both legs must be clear of the boxes (the edge point sits on a
    // face; the slab test treats the boundary as non-blocking)
    if (sp3_los(sx, sy, sz, e.ex, e.ey, e.ez) == false) { return pair }
    if (sp3_los(e.ex, e.ey, e.ez, lx, ly, lz) == false) { return pair }
    return sp_edge_offer(pair, e)
}

// top-2 distinct 3D edge paths of the whole box set
def sp3_find_edges(sx, sy, sz, lx, ly, lz : float) : SpEdgePair {
    var pair = SpEdgePair(a = SpEdge(found = 0), b = SpEdge(found = 0), n = 0)
    for (i in range(length(sp3_x0))) {
        let x0 = sp3_x0[i]
        let y0 = sp3_y0[i]
        let z0 = sp3_z0[i]
        let x1 = sp3_x1[i]
        let y1 = sp3_y1[i]
        let z1 = sp3_z1[i]
        // 4 edges along x
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y0, z0, x1, y0, z0)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y1, z0, x1, y1, z0)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y0, z1, x1, y0, z1)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y1, z1, x1, y1, z1)
        // 4 along y
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y0, z0, x0, y1, z0)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x1, y0, z0, x1, y1, z0)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y0, z1, x0, y1, z1)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x1, y0, z1, x1, y1, z1)
        // 4 along z
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y0, z0, x0, y0, z1)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x1, y0, z0, x1, y0, z1)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x0, y1, z0, x0, y1, z1)
        pair = sp3_try_edge(pair, sx, sy, sz, lx, ly, lz, x1, y1, z0, x1, y1, z1)
    }
    return pair
}

struct Sp3Field {
    direct_db : float = 0.0
    occluded : int = 0
    nbox : int = 0
    npaths : int = 0
    p1x : float = 0.0
    p1y : float = 0.0
    p1z : float = 0.0
    p1db : float = 0.0
    p2x : float = 0.0
    p2y : float = 0.0
    p2z : float = 0.0
    p2db : float = 0.0
}

// the heard field: 3D direct (transmission through crossed cubes) vs
// the incoherent top-2 edge diffraction sum
def sp3_field(db, bright : float; sx, sy, sz, lx, ly, lz : float) : Sp3Field {
    var f = Sp3Field(direct_db = 0.0)
    let ddx = lx - sx
    let ddy = ly - sy
    let ddz = lz - sz
    let d3 = sqrt(ddx * ddx + ddy * ddy + ddz * ddz)
    let nbox = sp3_crossings(sx, sy, sz, lx, ly, lz)
    f.nbox = nbox
    f.occluded = nbox > 0 ? 1 : 0
    let occl = sp_occlude_db(nbox)
    let occl_hf = sp_occlude_hf_db(nbox)
    let dlf = db + sp_band_lf_db(bright) - sp_spread_db(d3) - sp_air_lf_db(d3) - occl
    let dhf = db + sp_band_hf_db(bright) - sp_spread_db(d3) - sp_air_hf_db(bright, d3) - occl_hf
    var best = sp_total_db(dlf, dhf)
    if (nbox > 0) {
        let pair = sp3_find_edges(sx, sy, sz, lx, ly, lz)
        var lf1 = -200.0
        var hf1 = -200.0
        var lf2 = -200.0
        var hf2 = -200.0
        if (pair.a.found == 1) {
            let delta = pair.a.pd - d3
            if (delta > 1.0e-4) {
                let ilf = sp_diff_lf_db(delta)
                let ihf = sp_diff_hf_db(delta)
                let flf = db + sp_band_lf_db(bright) - sp_spread_db(pair.a.pd) - sp_air_lf_db(pair.a.pd) - ilf
                let fhf = db + sp_band_hf_db(bright) - sp_spread_db(pair.a.pd) - sp_air_hf_db(bright, pair.a.pd) - ihf
                let ftot = sp_total_db(flf, fhf)
                if (ftot >= SP_ARRIVAL_FLOOR) {
                    let fg = clamp(0.9 * pow(10.0, (ftot - db) / 20.0), 0.0, 0.9)
                    if (fg >= 0.02) {
                        f.npaths = f.npaths + 1
                        f.p1x = pair.a.ex
                        f.p1y = pair.a.ey
                        f.p1z = pair.a.ez
                        f.p1db = ftot
                        lf1 = flf
                        hf1 = fhf
                    }
                }
            }
        }
        if (pair.b.found == 1) {
            let delta = pair.b.pd - d3
            if (delta > 1.0e-4) {
                let ilf = sp_diff_lf_db(delta)
                let ihf = sp_diff_hf_db(delta)
                let flf = db + sp_band_lf_db(bright) - sp_spread_db(pair.b.pd) - sp_air_lf_db(pair.b.pd) - ilf
                let fhf = db + sp_band_hf_db(bright) - sp_spread_db(pair.b.pd) - sp_air_hf_db(bright, pair.b.pd) - ihf
                let ftot = sp_total_db(flf, fhf)
                if (ftot >= SP_ARRIVAL_FLOOR) {
                    let fg = clamp(0.9 * pow(10.0, (ftot - db) / 20.0), 0.0, 0.9)
                    if (fg >= 0.02) {
                        f.npaths = f.npaths + 1
                        f.p2x = pair.b.ex
                        f.p2y = pair.b.ey
                        f.p2z = pair.b.ez
                        f.p2db = ftot
                        lf2 = flf
                        hf2 = fhf
                    }
                }
            }
        }
        if (f.npaths > 0) {
            // incoherent power sum of the two edge arrivals per band
            let plf = 10.0 * log10(pow(10.0, lf1 / 10.0) + pow(10.0, lf2 / 10.0))
            let phf = 10.0 * log10(pow(10.0, hf1 / 10.0) + pow(10.0, hf2 / 10.0))
            let edge_db = sp_total_db(plf, phf)
            if (edge_db > best) { best = edge_db }
        }
    }
    f.direct_db = best
    return f
}
