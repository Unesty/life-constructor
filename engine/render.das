options gen2
// ------------------------------------------------------------------------
// OneTri ENGINE RENDERER - PRIVATE IMPLEMENTATION.
// Games must NOT require this module: the only public window into the
// engine is engine/api.das (the global I3 handle: I3.init/
// I3.frame_begin/I3.tri/I3.frame_end/...). Requires are non-transitive, so as long as a game
// module does not require render.das directly, the internals below are
// unreachable and the one-triangle-one-pass rule cannot be broken
// conveniently. tools/*_e2e.sh assert exactly that (API WALL).
// Rule R1/R3: the game draws exactly ONE triangle per frame through this
// module; poly_tris/poly_frames must stay equal (checked at exit).
// Two backends, identical API:
//   1 = OpenGL 3.3 (desktop window)
//   0 = null      - headless LOGIC verification: the frame's triangle
//                   is only COUNTED (STATE/POLYCHECK path); there is NO
//                   rasterizer of our own - soft rasterization is
//                   llvmpipe's job through the GL backend (user
//                   directive 2026-09-12: "удали свою софт
//                   растеризацию пикселей")
// Screenshots dump PPM (intermediate only; tools/ppm2webp.py converts to
// LOSSLESS WebP - never PNG, user directive 2026-09-12).
// ------------------------------------------------------------------------
require opengl/opengl_boost
require daslib/safe_addr
require daslib/fio
require math

let SCR_W = 1280
let SCR_H = 800
// the REAL framebuffer size the host window gave us (set through
// I3.viewport; the pen and the dumps follow it). The game itself is
// always authored in the logical 1280x800 space above; on a differently
// shaped surface the picture is letterboxed into rimpl_vp_* instead of
// being stretched or clipped.
var rimpl_fb_w = SCR_W
var rimpl_fb_h = SCR_H
var rimpl_vp_x = 0
var rimpl_vp_y = 0
var rimpl_vp_w = SCR_W
var rimpl_vp_h = SCR_H

// background clear color (games set it through I3.bg; default black)
var rimpl_bg_r = 0.0
var rimpl_bg_g = 0.0
var rimpl_bg_b = 0.0

def rimpl_set_bg(r, g, b : float) {
    rimpl_bg_r = r
    rimpl_bg_g = g
    rimpl_bg_b = b
}

// ---- polygon counters (invariant: equal counts at exit)
var poly_tris   = 0
var poly_frames = 0

def rimpl_poly_tris : int     { return poly_tris }
def rimpl_poly_frames : int   { return poly_frames }

var r_backend     = 1     // 1 = gl, 0 = null
var rimpl_shot_path   = ""
var rimpl_shot_frame  = -1
var rimpl_shot_taken  = false

// ========================================================================
// GL backend (desktop)
// ========================================================================
// Explicit attribute locations are REQUIRED: the GLSL linker is free to
// assign its own locations to unqualified inputs, and some GLES3 drivers
// (Android) pick the reverse order (v_position=1, v_color=0), which makes
// the engine's bind_vertex_buffer(0/1) feed positions from color and
// collapse every triangle to a point - the Android black screen.
var @in @location = 0 v_position : float2
var @in @location = 1 v_color : float3
var @inout f_color : float3
var @out f_FragColor : float4

[vertex_program]
def r_vs {
    f_color = v_color
    // pixel coords (1280x800, y down - same as the dasbox build) -> clip
    gl_Position = float4(v_position.x/640.0 - 1.0, 1.0 - v_position.y/400.0, 0.0, 1.0)
}

[fragment_program]
def r_fs {
    f_FragColor = float4(f_color, 1.0)
}

[vertex_buffer]
struct Vertex {
    xy : float2
    rgb : float3
}

var r_program : uint
var r_vao : uint
var r_vbo : uint

def r_gl_init {
    r_program = create_shader_program(@@r_vs, @@r_fs)
    glGenVertexArrays(1, safe_addr(r_vao))
    glBindVertexArray(r_vao)
    glGenBuffers(1, safe_addr(r_vbo))
    glBindBuffer(GL_ARRAY_BUFFER, r_vbo)
    var vs : array<Vertex> = [Vertex(xy=float2(0.0,0.0), rgb=float3(0.0,0.0,0.0)), Vertex(xy=float2(0.0,0.0), rgb=float3(0.0,0.0,0.0)), Vertex(xy=float2(0.0,0.0), rgb=float3(0.0,0.0,0.0))]
    glBufferData(GL_ARRAY_BUFFER, vs, GL_DYNAMIC_DRAW)
    bind_vertex_buffer(null, type<Vertex>)
}

def r_gl_tri(ax, ay, bx, by, cx, cy : float; col : float3) {
    var vs : array<Vertex> = [Vertex(xy=float2(ax,ay), rgb=col), Vertex(xy=float2(bx,by), rgb=col), Vertex(xy=float2(cx,cy), rgb=col)]
    glBindVertexArray(r_vao)
    glUseProgram(r_program)
    glBufferData(GL_ARRAY_BUFFER, vs, GL_DYNAMIC_DRAW)
    glDrawArrays(GL_TRIANGLES, 0, 3)
}

// ========================================================================
// null backend (headless LOGIC verification - no pixels, no rasterizer)
// ========================================================================
def r_null_init {
}

// ========================================================================
// unified API
// ========================================================================
def rimpl_init(backend : int) {
    r_backend = backend
    if (backend == 1) {
        r_gl_init()
    } else {
        r_null_init()
    }
}

def rimpl_frame_begin {
    poly_frames ++
    if (r_backend == 1) {
        // Clear the whole drawable first: the areas outside the logical
        // 16:10 picture must be stable black bars, not leftovers from the
        // previous frame (or uninitialized surface memory on a phone).
        if (rimpl_vp_x != 0 || rimpl_vp_y != 0 || rimpl_vp_w != rimpl_fb_w || rimpl_vp_h != rimpl_fb_h) {
            glViewport(0, 0, rimpl_fb_w, rimpl_fb_h)
            glClearColor(0.0, 0.0, 0.0, 1.0)
            glClear(GL_COLOR_BUFFER_BIT)
        }
        glViewport(rimpl_vp_x, rimpl_vp_y, rimpl_vp_w, rimpl_vp_h)
        glClearColor(rimpl_bg_r, rimpl_bg_g, rimpl_bg_b, 1.0)
        glClear(GL_COLOR_BUFFER_BIT)
    }
}

// THE single triangle draw of the frame. The body is dispatched through
// a FUNCTION VARIABLE on purpose: indirect calls go through the runtime
// function table, so a daslang debug agent (onInstrumentFunction) counts
// every triangle INDEPENDENTLY of the poly counters - the engine is
// auditable by the runtime debugger (engine/debug_polytest.das).
def rimpl_one_triangle(ax, ay, bx, by, cx, cy : float; col : float3) {
    poly_tris ++
    if (r_backend == 1) {
        r_gl_tri(ax, ay, bx, by, cx, cy, col)
    }
    // null backend: counted only - the pen has no pixels here
}
var rimpl_one_triangle_dispatch : function<(ax : float, ay : float, bx : float, by : float, cx : float, cy : float, col : float3) : void> = @@rimpl_one_triangle

def rimpl_tri(ax, ay, bx, by, cx, cy : float; col : float3) {
    rimpl_one_triangle_dispatch(ax, ay, bx, by, cx, cy, col)
}

// ---- QOI dump (intermediate; qoi2webp.py -> lossless .webp, then the
//      qoi is deleted). QOI chosen over PPM: lossless AND small (~35 KB
//      for our flat shots vs ~3 MB PPM). Final persisted format is ONLY
//      lossless .webp (user directive - never png).
def r_write_qoi(path : string; w, h : int; rgb : array<uint8>) {
    var out : array<uint8>
    // header: "qoif" + BE32 w + BE32 h + channels 3 + colorspace 0
    push(out, 113u8); push(out, 111u8); push(out, 105u8); push(out, 102u8)
    push(out, uint8((w >> 24) & 255)); push(out, uint8((w >> 16) & 255))
    push(out, uint8((w >> 8) & 255));  push(out, uint8(w & 255))
    push(out, uint8((h >> 24) & 255)); push(out, uint8((h >> 16) & 255))
    push(out, uint8((h >> 8) & 255));  push(out, uint8(h & 255))
    push(out, 3u8); push(out, 0u8)
    // encode
    var index : array<int64>
    resize(index, 64)
    for (i in range(64)) { index[i] = -1 }
    var pr = 0; var pg = 0; var pb = 0
    var run = 0
    let npix = w * h
    for (p in range(npix)) {
        let o  = p * 3
        let r  = int(rgb[o + 0])
        let g  = int(rgb[o + 1])
        let b  = int(rgb[o + 2])
        if (r == pr && g == pg && b == pb) {
            run ++
            if (run == 62 || p == npix - 1) {
                push(out, uint8(0xc0 | (run - 1)))
                run = 0
            }
            continue
        }
        if (run > 0) {
            push(out, uint8(0xc0 | (run - 1)))
            run = 0
        }
        let key = (r * 3 + g * 5 + b * 7) % 64
        if (index[key] == int64(r * 65536 + g * 256 + b)) {
            push(out, uint8(key))
        } elif (r - pr >= -2 && r - pr <= 1 && g - pg >= -2 && g - pg <= 1 && b - pb >= -2 && b - pb <= 1) {
            push(out, uint8(0x40 | ((r - pr + 2) << 4) | ((g - pg + 2) << 2) | (b - pb + 2)))
        } elif (g - pg >= -32 && g - pg <= 31 && r - g - pr + pg >= -8 && r - g - pr + pg <= 7 && b - g - pb + pg >= -8 && b - g - pb + pg <= 7) {
            push(out, uint8(0x80 | (g - pg + 32)))
            push(out, uint8(((r - g - pr + pg + 8) << 4) | (b - g - pb + pg + 8)))
        } else {
            push(out, 254u8)
            push(out, uint8(r)); push(out, uint8(g)); push(out, uint8(b))
        }
        index[key] = int64(r * 65536 + g * 256 + b)
        pr = r; pg = g; pb = b
    }
    if (run > 0) {
        push(out, uint8(0xc0 | (run - 1)))
    }
    fopen(path, "wb") $(f) {
        fwrite(f, out)
    }
}

def r_gl_dump(path : string) {
    var rgba : array<uint8>
    resize(rgba, rimpl_fb_w * rimpl_fb_h * 4)
    glReadPixels(0, 0, rimpl_fb_w, rimpl_fb_h, GL_RGBA, GL_UNSIGNED_BYTE, unsafe(addr(rgba[0])))
    var rgb : array<uint8>
    resize(rgb, rimpl_fb_w * rimpl_fb_h * 3)
    for (y in range(rimpl_fb_h)) {
        let src = (rimpl_fb_h - 1 - y) * rimpl_fb_w * 4    // GL is bottom-up
        let dst = y * rimpl_fb_w * 3
        for (x in range(rimpl_fb_w)) {
            rgb[dst + x*3 + 0] = rgba[src + x*4 + 0]
            rgb[dst + x*3 + 1] = rgba[src + x*4 + 1]
            rgb[dst + x*3 + 2] = rgba[src + x*4 + 2]
        }
    }
    r_write_qoi(path, rimpl_fb_w, rimpl_fb_h, rgb)
}

def rimpl_viewport(w, h : int) {
    rimpl_fb_w = w > 0 ? w : SCR_W
    rimpl_fb_h = h > 0 ? h : SCR_H
    // Fit the fixed logical 1280x800 image inside the real drawable.
    // glViewport uses bottom-left coordinates, exactly like the touch
    // mapping in the native host, so both use the same centered origin.
    let sx = float(rimpl_fb_w) / float(SCR_W)
    let sy = float(rimpl_fb_h) / float(SCR_H)
    let s = min(sx, sy)
    rimpl_vp_w = int(floor(float(SCR_W) * s))
    rimpl_vp_h = int(floor(float(SCR_H) * s))
    if (rimpl_vp_w < 1) {
        rimpl_vp_w = 1
    }
    if (rimpl_vp_h < 1) {
        rimpl_vp_h = 1
    }
    rimpl_vp_x = (rimpl_fb_w - rimpl_vp_w) / 2
    rimpl_vp_y = (rimpl_fb_h - rimpl_vp_h) / 2
    glViewport(rimpl_vp_x, rimpl_vp_y, rimpl_vp_w, rimpl_vp_h)
}

// host plumbing for the -shot CLI (games never touch the internals)
def rimpl_shot(path : string; frame : int) {
    if (path != "") {
        rimpl_shot_path = path
        rimpl_shot_frame = frame
        // a new shot request arms the one-shot trigger again (the trail
        // verification schedules one dump per selected frame)
        rimpl_shot_taken = false
    }
}

// host-only plumbing: dump EVERY frame in [from, to) as
// "{dir}/f{N}.qoi" (GL backend only; verification composites assemble
// them outside the engine)
var rimpl_shot_dir = ""
var rimpl_shot_from = -1
var rimpl_shot_to = -1

def rimpl_shot_range(dirp : string; from_f, to_f : int) {
    if (dirp != "") {
        rimpl_shot_dir = dirp
        rimpl_shot_from = from_f
        rimpl_shot_to = to_f
    }
}

def rimpl_frame_end {
    if (rimpl_shot_dir != "" && poly_frames - 1 >= rimpl_shot_from && poly_frames - 1 < rimpl_shot_to) {
        if (r_backend == 1) {
            r_gl_dump("{rimpl_shot_dir}/f{poly_frames - 1}.qoi")
        } else {
            print("ONETRI ERROR: -shot-dir needs -backend gl (null is logic-only)\n")
        }
    }
    if (!rimpl_shot_taken && rimpl_shot_path != "" && poly_frames - 1 == rimpl_shot_frame) {
        if (r_backend == 1) {
            r_gl_dump(rimpl_shot_path)
            rimpl_shot_taken = true
            print("ONETRI shot written {rimpl_shot_path}\n")
        } else {
            // fail loud: the null backend has no rasterizer (soft
            // rasterization is llvmpipe's job through the GL backend)
            print("ONETRI ERROR: -shot needs -backend gl (null is logic-only)\n")
        }
    }
}
