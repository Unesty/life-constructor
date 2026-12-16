options gen2
options persistent_heap
options rtti
options gc
options indenting = 4
// ------------------------------------------------------------------------
// Triangle chat UI - a tiny self-contained GLFW/OpenGL front-end.
//
// There is deliberately no third-party UI toolkit here.  Panels and the
// four mouth triangles go through one colored-triangle batch; text uses
// the SDK's stb_truetype helpers (dasStbImage/dasOpenGL).  The module owns
// the window, input queue and frame timing so chat/app.das stays UI-free.
// ------------------------------------------------------------------------
require glfw/glfw_boost
require opengl/opengl_boost
require opengl/opengl_ttf
require stbimage/stbimage_ttf
require daslib/safe_addr
require daslib/utf8_utils
require daslib/strings_boost
require math

var @in @location ui_v_position : float2
var @in @location ui_v_color : float4
var @inout ui_f_color : float4
var @out ui_f_frag : float4
var @uniform ui_v_size : float2

[vertex_program]
def ui_vs {
    ui_f_color = ui_v_color
    gl_Position = float4(ui_v_position.x * 2.0 / ui_v_size.x - 1.0,
                         1.0 - ui_v_position.y * 2.0 / ui_v_size.y, 0.0, 1.0)
}

[fragment_program]
def ui_fs {
    ui_f_frag = ui_f_color
}

[vertex_buffer]
struct UiVertex {
    xy : float2
    rgba : float4
}

var ui_window : GLFWwindow?
var ui_program : uint
var ui_vao : uint
var ui_vbo : uint
var ui_vertices : array<UiVertex>
var ui_font : Font
var ui_font_ok = false
var ui_font_line = 24.0
var ui_font_char_w = 12.0
var ui_w = 1280.0
var ui_h = 800.0
var ui_fb_w = 1280
var ui_fb_h = 800
var ui_last_time = 0.0lf
var ui_dt = 1.0 / 60.0
var ui_close = false

var ui_input = ""
var ui_submit = false
var ui_escape = false
var ui_scroll_accum = 0.0
var ui_mouse_down = false
var ui_mouse_pressed_flag = false
var ui_mouse_x = 0.0
var ui_mouse_y = 0.0

def private ui_glyph_index(cp : uint) : int {
    if (cp >= 32u && cp < 1280u) return int(cp) - 32
    return int('?') - 32
}

def private ui_cps_text(cps : array<uint>; from, to : int) : string {
    var bytes : array<uint8>
    for (i in range(from, to)) {
        utf8_encode(bytes, cps[i])
    }
    return string(bytes)
}

def private ui_backspace {
    var cps <- utf8_decode(ui_input)
    if (!empty(cps)) {
        cps |> pop()
        ui_input = ui_cps_text(cps, 0, length(cps))
    }
}

def private ui_append_cp(cp : uint) {
    if (cp < 32u || cp == 127u) return
    ui_input += string(utf8_encode(cp))
}

def ui_input_text : string {
    return ui_input
}

def ui_clear_input {
    ui_input = ""
}

def ui_consume_submit : bool {
    let r = ui_submit
    ui_submit = false
    return r
}

def ui_consume_escape : bool {
    let r = ui_escape
    ui_escape = false
    return r
}

def ui_take_scroll : float {
    let r = ui_scroll_accum
    ui_scroll_accum = 0.0
    return r
}

def ui_mouse_pressed : bool {
    return ui_mouse_pressed_flag
}

def ui_mouse_pos : float2 {
    return float2(ui_mouse_x, ui_mouse_y)
}

def ui_request_close {
    ui_close = true
}

def ui_should_close : bool {
    return ui_close || (ui_window != null && glfwWindowShouldClose(ui_window) != 0)
}

def ui_char_width : float {
    return ui_font_char_w
}

def ui_line_height : float {
    return ui_font_line
}

def private ui_load_font {
    ui_font <- load_ttf("chat/fonts/droidsansmono.ttf",
        [pixel_height = 20.0, atlas_dim = int2(1024, 1024),
         first_char = 32, num_chars = 1248, oversampling = 2])
    if (!is_valid(ui_font) || empty(ui_font.bitmap.bytes)) {
        ui_font <- load_ttf("{get_das_root()}/modules/dasStbImage/fonts/droidsansmono.ttf",
            [pixel_height = 20.0, atlas_dim = int2(1024, 1024),
             first_char = 32, num_chars = 1248, oversampling = 2])
    }
    if (!is_valid(ui_font) || empty(ui_font.bitmap.bytes)) {
        ui_font_ok = false
        return
    }
    upload_font_texture(ui_font)
    ui_font_ok = true
    let metrics = font_metrics(ui_font)
    ui_font_line = max(20.0, metrics.line_height + 5.0)
    let idx = int('M') - 32
    if (idx >= 0 && idx < length(ui_font.chardata)) {
        ui_font_char_w = ui_font.chardata[idx].xadvance
    }
    if (ui_font_char_w < 4.0) {
        ui_font_char_w = 12.0
    }
}

def ui_init(title : string; width, height : int) : bool {
    if (glfwInit() == 0) return false
    glfwInitOpenGL(3, 3)
    ui_window = glfwCreateWindow(width, height, title, null, null)
    if (ui_window == null) {
        glfwTerminate()
        return false
    }
    glfwMakeContextCurrent(ui_window)
    glfwSwapInterval(1)
    ui_program = create_shader_program(@@ui_vs, @@ui_fs)
    glGenVertexArrays(1, safe_addr(ui_vao))
    glBindVertexArray(ui_vao)
    glGenBuffers(1, safe_addr(ui_vbo))
    glBindBuffer(GL_ARRAY_BUFFER, ui_vbo)
    glBindBuffer(GL_ARRAY_BUFFER, 0u)
    glBindVertexArray(0u)
    create_ttf_objects()
    ui_load_font()
    unsafe {
        glfwSetCharCallback(ui_window) @(w, cp) {
            ui_append_cp(cp)
        }
        glfwSetKeyCallback(ui_window) @(w, key, scancode, action, mods) {
            if (action == GLFW_PRESS || action == GLFW_REPEAT) {
                if (key == GLFW_KEY_BACKSPACE) {
                    ui_backspace()
                } elif (key == GLFW_KEY_ENTER || key == GLFW_KEY_KP_ENTER) {
                    ui_submit = true
                } elif (key == GLFW_KEY_ESCAPE) {
                    ui_escape = true
                }
            }
        }
        glfwSetScrollCallback(ui_window) @(w, x, y) {
            ui_scroll_accum += float(y)
        }
    }
    ui_last_time = glfwGetTime()
    return true
}

def ui_shutdown {
    if (ui_font_ok) {
        destroy_font_texture(ui_font)
        ui_font_ok = false
    }
    if (ui_window != null) {
        glfwDestroyWindow(ui_window)
        ui_window = null
    }
    glfwTerminate()
}

def ui_begin_frame : bool {
    if (ui_should_close()) return false
    glfwPollEvents()
    let now = glfwGetTime()
    var dt = float(now - ui_last_time)
    ui_last_time = now
    if (dt < 0.0001 || dt > 0.25) {
        dt = 1.0 / 60.0
    }
    ui_dt = dt
    glfwGetFramebufferSize(ui_window, ui_fb_w, ui_fb_h)
    ui_w = float(max(1, ui_fb_w))
    ui_h = float(max(1, ui_fb_h))
    glViewport(0, 0, ui_fb_w, ui_fb_h)
    glClearColor(0.025, 0.027, 0.035, 1.0)
    glClear(GL_COLOR_BUFFER_BIT)
    ui_vertices |> clear()
    let pos = glfwGetCursorPos(ui_window)
    ui_mouse_x = pos.x
    ui_mouse_y = pos.y
    let down = glfwGetMouseButton(ui_window, GLFW_MOUSE_BUTTON_1) != 0
    ui_mouse_pressed_flag = down && !ui_mouse_down
    ui_mouse_down = down
    return true
}

def ui_present {
    glfwSwapBuffers(ui_window)
}

def ui_dt_seconds : float {
    return ui_dt
}

def ui_width : float {
    return ui_w
}

def ui_height : float {
    return ui_h
}

def private ui_push_vertex(x, y : float; color : float4) {
    ui_vertices |> push(UiVertex(xy = float2(x, y), rgba = color))
}

def ui_rect(x, y, w, h : float; color : float4) {
    ui_push_vertex(x, y, color)
    ui_push_vertex(x + w, y, color)
    ui_push_vertex(x + w, y + h, color)
    ui_push_vertex(x, y, color)
    ui_push_vertex(x + w, y + h, color)
    ui_push_vertex(x, y + h, color)
}

def ui_triangle(a, b, c : float2; color : float4) {
    ui_push_vertex(a.x, a.y, color)
    ui_push_vertex(b.x, b.y, color)
    ui_push_vertex(c.x, c.y, color)
}

def ui_flush {
    if (empty(ui_vertices)) return
    glBindVertexArray(ui_vao)
    glBindBuffer(GL_ARRAY_BUFFER, ui_vbo)
    glBufferData(GL_ARRAY_BUFFER, ui_vertices, GL_DYNAMIC_DRAW)
    bind_vertex_buffer(null, type<UiVertex>)
    glUseProgram(ui_program)
    ui_v_size = float2(ui_w, ui_h)
    ui_vs_bind_uniform(ui_program)
    glEnable(GL_BLEND)
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA)
    glDrawArrays(GL_TRIANGLES, 0, length(ui_vertices))
    glDisable(GL_BLEND)
    glUseProgram(0u)
    glBindVertexArray(0u)
    ui_vertices |> clear()
}

def private ui_text_quads(text : string; var quads : array<FontVertex>) {
    var cps <- utf8_decode(text)
    var xpos = 0.0
    for (cp in cps) {
        let idx = ui_glyph_index(cp)
        let q = stbtt_packed_quad(ui_font.chardata, ui_font.bitmap.width,
                                  ui_font.bitmap.height, idx, xpos)
        quads |> push(FontVertex(xy = float2(q.x0, q.y0), uv = float2(q.s0, q.t0)))
        quads |> push(FontVertex(xy = float2(q.x1, q.y0), uv = float2(q.s1, q.t0)))
        quads |> push(FontVertex(xy = float2(q.x1, q.y1), uv = float2(q.s1, q.t1)))
        quads |> push(FontVertex(xy = float2(q.x0, q.y1), uv = float2(q.s0, q.t1)))
    }
}

def ui_text_width(text : string) : float {
    if (!ui_font_ok) return 0.0
    var cps <- utf8_decode(text)
    var width = 0.0
    for (cp in cps) {
        let idx = ui_glyph_index(cp)
        if (idx >= 0 && idx < length(ui_font.chardata)) {
            width += ui_font.chardata[idx].xadvance
        } else {
            width += ui_font_char_w
        }
    }
    return width
}

def ui_text(text : string; x, y : float; color : float3) {
    if (!ui_font_ok || empty(text)) return
    var quads : array<FontVertex>
    ui_text_quads(text, quads)
    if (!empty(quads)) {
        ui_font |> draw_quads_2d(quads, int(ui_w), int(ui_h), int(x), int(y), color)
    }
}

def ui_wrap(text : string; max_width : float) : array<string> {
    var lines : array<string>
    if (!ui_font_ok || max_width < 8.0) {
        lines |> push(text)
        return <- lines
    }
    for (raw in split(text, "\n")) {
        var cps <- utf8_decode(raw)
        var line : array<uint>
        var line_w = 0.0
        for (cp in cps) {
            let idx = ui_glyph_index(cp)
            var cw = ui_font_char_w
            if (idx >= 0 && idx < length(ui_font.chardata)) {
                cw = ui_font.chardata[idx].xadvance
            }
            if (!empty(line) && line_w + cw > max_width) {
                // Prefer a word boundary; hard-break only long tokens.
                var cut = length(line)
                while (cut > 0 && line[cut - 1] != uint(' ')) {
                    cut --
                }
                if (cut > 0) {
                    lines |> push(ui_cps_text(line, 0, cut))
                    line = line[cut..length(line)]
                } else {
                    lines |> push(ui_cps_text(line, 0, length(line)))
                    line |> clear()
                }
                line_w = 0.0
                for (c in line) {
                    let ci = ui_glyph_index(c)
                    line_w += ci >= 0 && ci < length(ui_font.chardata) ? ui_font.chardata[ci].xadvance : ui_font_char_w
                }
            }
            line |> push(cp)
            line_w += cw
        }
        lines |> push(ui_cps_text(line, 0, length(line)))
    }
    return <- lines
}
