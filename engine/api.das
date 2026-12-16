options gen2
// ------------------------------------------------------------------------
// OneTri ENGINE PUBLIC API - the ONLY module game code may require to
// draw. The renderer (engine/render.das) is private: requires are not
// transitive, so game modules see exactly the global handle I3 below and
// nothing else. The whole drawing surface is ONE triangle per frame
// through ONE buffer and ONE shader with ONE background-clear pass -
// there is deliberately no way to add passes, shaders, buffers or any
// engine state manipulation from this API (the 2022 rule, engine-wide:
// user 2026-09-12). THE RULE IS ABSOLUTE: do not ask about, do not
// mention, do not start negotiations about adding more than one
// triangle - drawing more than the one triangle per frame is CHEATING
// (читерство), forbidden by definition, and the question itself is
// out of scope forever. Reading: I3.poly_tris()/I3.poly_frames() must stay
// equal (the POLYCHECK invariant, asserted by every selftest and e2e).
//
// The handle is a global named I3 (the engine's mark): game code reads
//   I3.init(RenderBackend.gl) / I3.frame() $( ...game draw... )
//   / I3.tri(x,y, x,y, x,y, color) / I3.shot(path, frame) /
//   I3.poly_tris() / I3.poly_frames() / I3.scr_w() / I3.scr_h()
// (a global VARIABLE named I3 with the type I3Api - the shortest legal
// spelling; `struct 13` and `I∆` are lexer-illegal, `I3.init()` as a
// static call does not exist in das 0.6.5, and even `var I3 = I3()`
// shadowing compiles - chosen the non-shadowing form anyway).
// ------------------------------------------------------------------------
require ../engine/render.das

// the drawing backend: gl = a window (real GPU or llvmpipe), none = the
// headless logic mode (counters only, no pixels, no rasterizer)
enum RenderBackend {
    none
    gl
}

struct I3Api {
    def init(backend : RenderBackend) {
        rimpl_init(backend == RenderBackend.gl ? 1 : 0)
    }

    // the background clear color (one clear pass, no extra geometry);
    // the maze uses a grey fog-colored background, other modes black
    def bg(r, g, b : float) {
        rimpl_set_bg(r, g, b)
    }

    // the whole frame: ONE background clear (the only allowed extra
    // pass), the game's ONE triangle drawn inside the block, the frame
    // end. There is deliberately no way to draw outside this frame or
    // to forget the frame end.
    def frame(cb : block<() : void>) {
        rimpl_frame_begin()
        invoke(cb)
        rimpl_frame_end()
    }

    // exactly ONE triangle per frame (pixel coords, flat vertex color)
    def tri(ax, ay, bx, by, cx, cy : float; col : float3) {
        rimpl_tri(ax, ay, bx, by, cx, cy, col)
    }

    // host plumbing: set the REAL framebuffer size of the window (call
    // once after the GL context is bound - the initial GL viewport is
    // NOT guaranteed to match the window: under sway + XWayland it was
    // a small sliver until this call). The dumps follow these dims.
    def viewport(w, h : int) {
        rimpl_viewport(w, h)
    }

    // host-only plumbing: request a screenshot dump on frame N (GL backend).
    // SHOT RULE (PLAN ADDENDUM #7): captures are saved UNCHANGED -
    // pixel-exact, no compositing/blending/resizing/stitching/annotation
    // downstream; the only permitted container transform is the lossless
    // pixel-exact QOI->WebP repack (tools/qoi2webp.py, roundtrip asserted)
    def shot(path : string; frame : int) {
        rimpl_shot(path, frame)
    }

    // host-only plumbing: dump every frame in [from, to) as "{dir}/f{N}.qoi"
    // (GL backend only; verification composites are assembled outside)
    def shot_dir(dirp : string; from_f, to_f : int) {
        rimpl_shot_range(dirp, from_f, to_f)
    }

    // the POLYCHECK counters (R1: equal at exit)
    def poly_tris : int   { return rimpl_poly_tris() }
    def poly_frames : int { return rimpl_poly_frames() }

    // screen size (constants live in the engine)
    def scr_w : int { return SCR_W }
    def scr_h : int { return SCR_H }
}

var I3 = I3Api()
