// Minimal ES3 repro of the OneTri draw path (render.das r_gl_init/r_gl_tri):
// VAO + VBO, per-frame glBufferData + glDrawArrays, ES3 shaders with
// pixel-coord -> clip transform, exactly as the game does.
// Build:  gcc -O1 es3probe.c -o es3probe -lEGL -lGLESv2 -lpthread
// Run with the emulator's host SwiftShader first:
//   LD_LIBRARY_PATH=/var/tmp/android/sdk/emulator/lib64/gles_swiftshader:\
//                  /var/tmp/android/sdk/emulator/lib64 ./es3probe
#include <stdio.h>
#include <string.h>
#include <EGL/egl.h>
#include <X11/Xlib.h>
#include <GLES3/gl3.h>

static const char *VS =
    "#version 300 es\n"
    "precision highp float;\n"
    "in vec2 v_position;\n"
    "in vec3 v_color;\n"
    "out vec3 f_color;\n"
    "void main() {\n"
    "    f_color = v_color;\n"
    "    gl_Position = vec4(v_position.x/640.0 - 1.0, 1.0 - v_position.y/400.0, 0.0, 1.0);\n"
    "}\n";
static const char *FS =
    "#version 300 es\n"
    "precision highp float;\n"
    "in vec3 f_color;\n"
    "out vec4 f_FragColor;\n"
    "void main() { f_FragColor = vec4(f_color, 1.0); }\n";

struct Vertex { float xy[2]; float rgb[3]; };  // 20 bytes, as the game

static GLuint compile(GLuint prog, GLenum type, const char *src) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, NULL);
    glCompileShader(s);
    GLint st = 0; glGetShaderiv(s, GL_COMPILE_STATUS, &st);
    if (!st) { char log[1024]; glGetShaderInfoLog(s, 1024, NULL, log);
               printf("SHADER COMPILE FAIL: %s\n", log); return 0; }
    glAttachShader(prog, s);
    glDeleteShader(s);
    return s;
}

int main() {
    // ---- EGL: pbuffer surface, ES3 context (headless host test)
    EGLDisplay dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (dpy == EGL_NO_DISPLAY) { printf("eglGetDisplay failed\n"); return 1; }
    if (!eglInitialize(dpy, NULL, NULL)) { printf("eglInitialize failed 0x%x\n", eglGetError()); return 1; }
    printf("EGL vendor: %s\n", eglQueryString(dpy, EGL_VENDOR));
    const EGLint cfg_attr[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_NONE };
    EGLConfig cfg; EGLint n = 0;
    if (!eglChooseConfig(dpy, cfg_attr, &cfg, 1, &n) || n < 1) { printf("no config\n"); return 1; }
    const EGLint cfg_attr_win[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_NONE };
    if (!eglChooseConfig(dpy, cfg_attr_win, &cfg, 1, &n) || n < 1) { printf("no win config\n"); return 1; }
    Display *xd = XOpenDisplay(NULL);
    if (!xd) { printf("no X display\n"); return 1; }
    Window xw = XCreateSimpleWindow(xd, DefaultRootWindow(xd), 0, 0, 1280, 800, 0, 0, 0);
    XMapWindow(xd, xw); XFlush(xd);
    EGLSurface sfc = eglCreateWindowSurface(dpy, cfg, (EGLNativeWindowType)xw, NULL);
    if (sfc == EGL_NO_SURFACE) { printf("win surface failed 0x%x\n", eglGetError()); return 1; }
    const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    EGLContext ctx = eglCreateContext(dpy, cfg, EGL_NO_CONTEXT, ctx_attr);
    if (ctx == EGL_NO_CONTEXT) { printf("ctx failed 0x%x\n", eglGetError()); return 1; }
    eglMakeCurrent(dpy, sfc, sfc, ctx);
    printf("GL_RENDERER: %s\n", (const char *)glGetString(GL_RENDERER));

    // ---- program
    GLuint prog = glCreateProgram();
    if (!compile(prog, GL_VERTEX_SHADER, VS)) return 1;
    if (!compile(prog, GL_FRAGMENT_SHADER, FS)) return 1;
    glLinkProgram(prog);
    GLint lst = 0; glGetProgramiv(prog, GL_LINK_STATUS, &lst);
    if (!lst) { char log[1024]; glGetProgramInfoLog(prog, 1024, NULL, log);
                printf("LINK FAIL: %s\n", log); return 1; }

    // ---- VAO + VBO, attribs bound ONCE with the VBO bound (as render.das)
    GLuint vao = 0, vbo = 0;
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGenBuffers(1, &vbo);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    struct Vertex z[3]; memset(z, 0, sizeof(z));
    glBufferData(GL_ARRAY_BUFFER, sizeof(z), z, GL_DYNAMIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 20, (const void *)0);
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 3, GL_FLOAT, GL_FALSE, 20, (const void *)8);
    glUseProgram(prog);

    // ---- frame: clear black, one WHITE triangle dead center (as r_gl_tri)
    glClearColor(0, 0, 0, 1);
    glClear(GL_COLOR_BUFFER_BIT);
    glViewport(0, 0, 1280, 800);
    struct Vertex t[3] = {
        {{ 640.0f, 300.0f }, { 1.0f, 1.0f, 1.0f }},
        {{ 560.0f, 500.0f }, { 1.0f, 1.0f, 1.0f }},
        {{ 720.0f, 500.0f }, { 1.0f, 1.0f, 1.0f }},
    };
    glBufferData(GL_ARRAY_BUFFER, sizeof(t), t, GL_DYNAMIC_DRAW);
    glDrawArrays(GL_TRIANGLES, 0, 3);
    printf("post-draw glerror=0x%x\n", (unsigned)glGetError());

    // ---- readback
    unsigned char c[4] = {0,0,0,0};
    glReadPixels(640, 400, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);  // inside the triangle
    printf("triangle pixel = (%d,%d,%d,%d)\n", c[0], c[1], c[2], c[3]);
    glReadPixels(100, 100, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);  // background
    printf("background pixel = (%d,%d,%d,%d)\n", c[0], c[1], c[2], c[3]);
    return (c[0] > 200) ? 0 : 2;
}
