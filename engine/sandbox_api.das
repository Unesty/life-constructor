options gen2
// ------------------------------------------------------------------------
// OneTri SANDBOX ENGINE API - the only engine surface available to
// model-written engine games (games/*.das).  The host redirects a
// sandboxed `require .../engine/api.das` here, so untrusted code never
// sees the trusted host plumbing in engine/api.das:
//
//   * only the null (headless) backend exists - no GLFW window, no GL
//     context, no extra window, no screenshot/file-write plumbing;
//   * every frame must draw exactly one triangle through I3.frame/I3.tri;
//   * triangles outside a frame and a second triangle in one frame panic;
//   * drawing is still counted by engine/render.das, so POLYCHECK remains
//     an independent runtime invariant.
//
// This file is part of the trusted engine tree: the write tool rejects it
// and the host only lets engine/game files require the private renderer.
// ------------------------------------------------------------------------
require ../engine/render.das

enum RenderBackend {
    none
}

var private sb_in_frame = false
var private sb_tri_count = 0

struct SandboxI3Api {
    def init(backend : RenderBackend) {
        if (backend != RenderBackend.none) {
            panic("sandbox engine is headless: only RenderBackend.none is available")
        }
        rimpl_init(0)
    }

    def bg(r, g, b : float) {
        rimpl_set_bg(r, g, b)
    }

    def frame(cb : block<() : void>) {
        if (sb_in_frame) {
            panic("nested I3.frame is not allowed")
        }
        sb_in_frame = true
        sb_tri_count = 0
        // Force the null backend even when a program forgot I3.init.
        rimpl_init(0)
        rimpl_frame_begin()
        invoke(cb)
        rimpl_frame_end()
        sb_in_frame = false
        if (sb_tri_count != 1) {
            panic("sandbox engine requires exactly one triangle per I3.frame")
        }
    }

    def tri(ax, ay, bx, by, cx, cy : float; col : float3) {
        if (!sb_in_frame) {
            panic("I3.tri is only allowed inside I3.frame")
        }
        sb_tri_count ++
        if (sb_tri_count > 1) {
            panic("sandbox engine allows exactly one triangle per frame")
        }
        rimpl_tri(ax, ay, bx, by, cx, cy, col)
    }

    def poly_tris : int   { return rimpl_poly_tris() }
    def poly_frames : int { return rimpl_poly_frames() }
    def scr_w : int       { return SCR_W }
    def scr_h : int       { return SCR_H }
}

var I3 = SandboxI3Api()