// OneTri Android host - native build, NO HTML/WebView anywhere.
// One shared library (libonetri.so) in an APK that declares
// android.app.NativeActivity (android:hasCode=false). It contains:
//   - the daScript interpreter runtime (static, WITH the compiler, so the
//     device compiles engine/app.das from the bundled sources on first run
//     and caches the module tree in the app files directory);
//   - the dasAudio module (miniaudio: AAudio/OpenSLES on Android);
//   - the dasOpenGL module (the native GLES3 binding, same as the web build);
//   - the dasStbImage modules (opengl_boost requires the native stbimage);
//   - our GLFW-shaped native module backed by NativeActivity + EGL + touch,
//     so the game code (require glfw/glfw_boost) runs unmodified;
//   - a minimal host mirroring the daslang CLI compile_and_run flow.
//
// Everything runs on the android_native_app_glue thread (android_main):
// the game loop is one blocking call, and input/lifecycle events are pumped
// inside our glfwPollEvents / glfwSwapBuffers / glfwCreateWindow shims via
// ALooper_pollAll(0) - the standard single-thread NativeActivity pattern.
// No threads of ours, no SharedArrayBuffer, no JSPI needed on a native
// platform. Modules resolve through the bundled onetri.das_project
// (module_get), the native modules are linked into this monolith.
#ifdef ONETRI_DESKTOP_HARNESS
// desktop verification harness: the SAME module set and compile flow as the
// device, on Linux (no KVM in the build sandbox, so no Android emulator -
// this harness IS the self-test for the native build)
#include <unistd.h>
#include <sys/stat.h>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>
#include <cstdio>
#include <cstdlib>
#include <cstdarg>
#ifdef ONETRI_GL_HARNESS
// GL harness: real EGL/GLES on an Xvfb window (mesa llvmpipe or any host
// GLES via LD_LIBRARY_PATH) - the actual rendering self-test
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <X11/Xlib.h>
// X11 poisons the das headers (Bool, None, Status macros)
#undef Bool
#undef None
#undef Status
#undef True
#undef False
#endif
#else
#include <android_native_app_glue.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <android/log.h>
#include <android/asset_manager.h>
#include <android/native_activity.h>
#include <android/native_window.h>
#include <unistd.h>
#include <pthread.h>
#include <sys/stat.h>
#include <cmath>
#include <cstring>
#include <string>
#endif

#include "daScript/daScript.h"
#include "daScript/daScriptModule.h"
#include "daScript/ast/ast_handle.h"
#include "daScript/ast/dyn_modules.h"
#include "daScript/ast/ast_serializer.h"
#include "daScript/misc/sysos.h"
#include "daScript/misc/das_common.h"
#include "dasAudio.h"
#include "dasOpenGL.h"
#include "dasStbImage.h"

#ifdef ONETRI_DESKTOP_HARNESS
static void ot_log(const char * fmt, ...) {
    va_list ap; va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    fprintf(stderr, "\n");
    va_end(ap);
}
#define LOGI(...) ot_log(__VA_ARGS__)
#define LOGE(...) ot_log(__VA_ARGS__)
#else
#define LOGI(...) ((void)__android_log_print(ANDROID_LOG_INFO,  "onetri", __VA_ARGS__))
#define LOGE(...) ((void)__android_log_print(ANDROID_LOG_ERROR, "onetri", __VA_ARGS__))
#endif

struct GLFWwindow;
struct GLFWmonitor;

// file access factory - a GLOBAL-scope function in the compiler lib
// (ast_parse.cpp), not inside namespace das
das::FileAccessPtr get_file_access(char *pak);

// opaque window handles as das external types (the macro opens namespace
// das itself; both the declaration and the implementation live here)
MAKE_EXTERNAL_TYPE_FACTORY(GLFWwindow, GLFWwindow)
MAKE_EXTERNAL_TYPE_FACTORY(GLFWmonitor, GLFWmonitor)
IMPLEMENT_EXTERNAL_TYPE_FACTORY(GLFWwindow, GLFWwindow)
IMPLEMENT_EXTERNAL_TYPE_FACTORY(GLFWmonitor, GLFWmonitor)

// ============================================================================
// GLFW-shaped backend: NativeActivity + EGL GLES3 + touch as mouse
// (harness mode: the same shims over a stub backend - compile-verify only)
// ============================================================================
namespace onetri {

#ifdef ONETRI_DESKTOP_HARNESS
// stand-in for android_app: the shared module shims only test
// g_app && g_app->window / g_app->destroyRequested
struct ot_dummy_app { int window = 0; int destroyRequested = 0; };
static ot_dummy_app *g_app = nullptr;   // always null on the harness
static bool g_egl_ok = true;
#ifdef ONETRI_GL_HARNESS
static EGLDisplay g_dpy = EGL_NO_DISPLAY;
static EGLContext g_ctx = EGL_NO_CONTEXT;
static EGLSurface g_sfc = EGL_NO_SURFACE;
static Display *g_xd = nullptr;
static Window g_xw = 0;
static int g_hwin_w = 1280, g_hwin_h = 800;
static int g_hframe = 0;   // frames since present started
#endif
static bool g_touch_down = false;
static double g_mouse_x = 640.0, g_mouse_y = 400.0;
static bool g_back_down = false;
static bool g_user_close = false;
static double g_start = 0.0;
static const int GAME_W = 1280, GAME_H = 800;
static double now_sec() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return double(ts.tv_sec) + double(ts.tv_nsec) * 1e-9;
}
static void poll_once() {}
#ifdef ONETRI_GL_HARNESS
static void glh_save_shot() {
    char name[80];
    snprintf(name, sizeof(name), "/home/user/onetri/verify/glharness_%03d.ppm", g_hframe / 100);
    FILE *f = fopen(name, "wb");
    if (!f) return;
    std::vector<uint8_t> px(size_t(g_hwin_w) * g_hwin_h * 4);
    glReadPixels(0, 0, g_hwin_w, g_hwin_h, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    fprintf(f, "P6\n%d %d\n255\n", g_hwin_w, g_hwin_h);
    std::vector<uint8_t> rgb(size_t(g_hwin_w) * g_hwin_h * 3);
    for (int i = 0; i < g_hwin_w * g_hwin_h; i++) {
        rgb[i*3+0] = px[i*4+0]; rgb[i*3+1] = px[i*4+1]; rgb[i*3+2] = px[i*4+2];
    }
    fwrite(rgb.data(), 1, rgb.size(), f);
    fclose(f);
    unsigned char c[4] = {0,0,0,0};
    glReadPixels(GAME_W/2, GAME_H/2, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);
    fprintf(stderr, "GLH shot %s err=0x%x center=(%d,%d,%d,%d)\n", name,
            (unsigned)glGetError(), c[0], c[1], c[2], c[3]);
}
static bool egl_init_for_window() {
    g_xd = XOpenDisplay(nullptr);
    if (!g_xd) { fprintf(stderr, "GLH: no X display\n"); return false; }
    g_dpy = eglGetDisplay((EGLNativeDisplayType)g_xd);
    if (!eglInitialize(g_dpy, nullptr, nullptr)) { fprintf(stderr, "GLH: eglInitialize fail 0x%x\n", eglGetError()); return false; }
    const EGLint cfg_attr[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT, EGL_NONE };
    EGLConfig cfg; EGLint n = 0;
    if (!eglChooseConfig(g_dpy, cfg_attr, &cfg, 1, &n) || n < 1) { fprintf(stderr, "GLH: no config\n"); return false; }
    if (const char * ws = getenv("GLH_WIN")) {
        int w = 0, h = 0;
        if (sscanf(ws, "%dx%d", &w, &h) == 2 && w > 0 && h > 0) {
            g_hwin_w = w; g_hwin_h = h;
        }
    }
    g_xw = XCreateSimpleWindow(g_xd, DefaultRootWindow(g_xd), 0, 0, g_hwin_w, g_hwin_h, 0, 0, 0);
    XMapWindow(g_xd, g_xw); XFlush(g_xd);
    g_sfc = eglCreateWindowSurface(g_dpy, cfg, (EGLNativeWindowType)g_xw, nullptr);
    if (g_sfc == EGL_NO_SURFACE) { fprintf(stderr, "GLH: surface fail 0x%x\n", eglGetError()); return false; }
    const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    g_ctx = eglCreateContext(g_dpy, cfg, EGL_NO_CONTEXT, ctx_attr);
    if (g_ctx == EGL_NO_CONTEXT) { fprintf(stderr, "GLH: ctx fail 0x%x\n", eglGetError()); return false; }
    eglMakeCurrent(g_dpy, g_sfc, g_sfc, g_ctx);
    g_egl_ok = true;
    fprintf(stderr, "GLH: egl ready %s\n", (const char *)glGetString(GL_RENDERER));
    return true;
}
#else
static bool egl_init_for_window() { return true; }
#endif
static void egl_kill_surface() {}
static bool egl_swap() { return true; }
#else
static android_app *g_app = nullptr;
static EGLDisplay g_dpy = EGL_NO_DISPLAY;
static EGLContext g_ctx = EGL_NO_CONTEXT;
static EGLSurface g_sfc = EGL_NO_SURFACE;
static EGLConfig g_cfg = nullptr;
static bool g_egl_ok = false;
static int g_win_w = 0, g_win_h = 0;
static int g_vp_x = 0, g_vp_y = 0, g_vp_w = 0, g_vp_h = 0; // letterbox viewport
static bool g_touch_down = false;
static double g_mouse_x = 640.0, g_mouse_y = 400.0; // game space (1280x800)
static bool g_back_down = false;
static bool g_user_close = false;
static double g_start = 0.0;

static const int GAME_W = 1280, GAME_H = 800;

static double now_sec() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return double(ts.tv_sec) + double(ts.tv_nsec) * 1e-9;
}

static void compute_viewport() {
    if (g_win_w <= 0 || g_win_h <= 0) return;
    double sx = double(g_win_w) / GAME_W, sy = double(g_win_h) / GAME_H;
    double s = sx < sy ? sx : sy;
    g_vp_w = int(std::floor(GAME_W * s));
    g_vp_h = int(std::floor(GAME_H * s));
    g_vp_x = (g_win_w - g_vp_w) / 2;
    g_vp_y = (g_win_h - g_vp_h) / 2;
}

static bool egl_choose_config(EGLConfig *out_cfg, int samples) {
    const EGLint cfg_attr[] = {
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
        EGL_SAMPLE_BUFFERS, samples > 0 ? 1 : 0,
        EGL_SAMPLES, samples,
        EGL_NONE };
    EGLConfig cfg = nullptr;
    EGLint n = 0;
    if (!eglChooseConfig(g_dpy, cfg_attr, &cfg, 1, &n) || n < 1) return false;
    *out_cfg = cfg;
    return true;
}

static bool egl_init_for_window() {
    if (g_egl_ok) return true;
    if (!g_app || !g_app->window) return false;
    if (g_dpy == EGL_NO_DISPLAY) {
        g_dpy = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (g_dpy == EGL_NO_DISPLAY) return false;
        if (!eglInitialize(g_dpy, nullptr, nullptr)) return false;
    }
    if (g_ctx == EGL_NO_CONTEXT) {
        // The game requests 16x MSAA. Ask the driver for it, then fall back
        // to 4x and finally to a non-multisampled window config on GPUs that
        // do not expose a 16-sample config.
        EGLConfig cfg = nullptr;
        int requested_samples = 16;
        if (!egl_choose_config(&cfg, 16)) {
            requested_samples = 4;
            if (!egl_choose_config(&cfg, 4)) {
                requested_samples = 0;
                if (!egl_choose_config(&cfg, 0)) return false;
            }
        }
        g_cfg = cfg;
        EGLint actual_samples = 0;
        eglGetConfigAttrib(g_dpy, g_cfg, EGL_SAMPLES, &actual_samples);
        const EGLint ctx_attr[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
        g_ctx = eglCreateContext(g_dpy, g_cfg, EGL_NO_CONTEXT, ctx_attr);
        if (g_ctx == EGL_NO_CONTEXT) {
            LOGE("eglCreateContext failed err=0x%x", (unsigned)eglGetError());
            return false;
        }
        LOGI("egl context created msaa=%d (requested %d)",
             (int)actual_samples, requested_samples);
    }
    // The NativeActivity window is destroyed when the app goes to the
    // background. Recreate only the EGLSurface and keep the EGLContext (and
    // therefore the game's shaders, VAO and VBO) alive across that round
    // trip; destroying the context here leaves the engine drawing with
    // deleted GL objects and a permanent black screen after resume.
    if (g_sfc != EGL_NO_SURFACE) {
        eglDestroySurface(g_dpy, g_sfc);
        g_sfc = EGL_NO_SURFACE;
    }
    g_sfc = eglCreateWindowSurface(g_dpy, g_cfg, g_app->window, nullptr);
    if (g_sfc == EGL_NO_SURFACE) {
        LOGE("eglCreateWindowSurface failed err=0x%x", (unsigned)eglGetError());
        return false;
    }
    if (!eglMakeCurrent(g_dpy, g_sfc, g_sfc, g_ctx)) {
        LOGE("eglMakeCurrent failed err=0x%x", (unsigned)eglGetError());
        return false;
    }
    eglSwapInterval(g_dpy, 1);
    g_win_w = ANativeWindow_getWidth(g_app->window);
    g_win_h = ANativeWindow_getHeight(g_app->window);
    compute_viewport();
    g_egl_ok = true;
    glViewport(g_vp_x, g_vp_y, g_vp_w, g_vp_h);
    LOGI("egl ready win=%dx%d viewport=%d,%d %dx%d renderer=%s version=%s",
         g_win_w, g_win_h, g_vp_x, g_vp_y, g_vp_w, g_vp_h,
         glGetString(GL_RENDERER) ? (const char *)glGetString(GL_RENDERER) : "?",
         glGetString(GL_VERSION) ? (const char *)glGetString(GL_VERSION) : "?");
    return true;
}

#ifdef ONETRI_DEBUG_PROBE
// Read the back buffer a few times per second so a "black screen" can be
// distinguished from "nothing was drawn" and from "drawn but not shown".
static void probe_frame() {
    static int frame_no = 0;
    if ((frame_no++ % 60) != 0) return;
    GLint vp[4] = {0, 0, 0, 0};
    glGetIntegerv(GL_VIEWPORT, vp);
    if (vp[2] <= 0 || vp[3] <= 0) {
        LOGI("probe frame=%d bad viewport=%d,%d %dx%d", frame_no - 1,
             vp[0], vp[1], vp[2], vp[3]);
        return;
    }
    std::vector<unsigned char> px(size_t(vp[2]) * size_t(vp[3]) * 4);
    glReadPixels(vp[0], vp[1], vp[2], vp[3], GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    uint64_t nonblack = 0;
    int maxc = 0;
    for (size_t i = 0; i < px.size(); i += 4) {
        int m = px[i] > px[i + 1] ? px[i] : px[i + 1];
        if (px[i + 2] > m) m = px[i + 2];
        if (m > 16) nonblack++;
        if (m > maxc) maxc = m;
    }
    LOGI("probe frame=%d viewport=%d,%d %dx%d nonblack=%llu/%d max=%d err=0x%x",
         frame_no - 1, vp[0], vp[1], vp[2], vp[3],
         (unsigned long long)nonblack, vp[2] * vp[3], maxc,
         (unsigned)glGetError());
}
#endif

static void egl_kill_surface() {
    // The NativeActivity window is gone while the app is in the
    // background, but the EGLContext (and all game GL objects) must survive
    // until the process dies. Only drop the window surface here.
    if (g_dpy != EGL_NO_DISPLAY) {
        eglMakeCurrent(g_dpy, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (g_sfc != EGL_NO_SURFACE) {
            eglDestroySurface(g_dpy, g_sfc);
            g_sfc = EGL_NO_SURFACE;
        }
    }
    g_egl_ok = false;
    LOGI("egl surface released (context kept)");
}

// pump activity/input events without blocking; called from the game's
// poll points (the loop itself is a blocking native call)
static void poll_once() {
    int events;
    android_poll_source *source;
    int ident = ALooper_pollAll(0, nullptr, &events, (void **)&source);
    if (ident >= 0 && source && g_app) source->process(g_app, source);
}

static void map_touch(int win_x, int win_y) {
    double gx = (win_x - g_vp_x) / double(g_vp_w ? g_vp_w : 1) * GAME_W;
    double gy = (win_y - g_vp_y) / double(g_vp_h ? g_vp_h : 1) * GAME_H;
    g_mouse_x = gx < 0 ? 0 : (gx > GAME_W - 1 ? GAME_W - 1 : gx);
    g_mouse_y = gy < 0 ? 0 : (gy > GAME_H - 1 ? GAME_H - 1 : gy);
}

static int32_t on_input(android_app *, AInputEvent *ev) {
    int32_t type = AInputEvent_getType(ev);
    if (type == AINPUT_EVENT_TYPE_MOTION) {
        int32_t action = AMotionEvent_getAction(ev) & AMOTION_EVENT_ACTION_MASK;
        if (action == AMOTION_EVENT_ACTION_DOWN || action == AMOTION_EVENT_ACTION_MOVE) {
            map_touch(int(AMotionEvent_getX(ev, 0)), int(AMotionEvent_getY(ev, 0)));
            if (action == AMOTION_EVENT_ACTION_DOWN) g_touch_down = true;
        } else if (action == AMOTION_EVENT_ACTION_UP || action == AMOTION_EVENT_ACTION_CANCEL) {
            map_touch(int(AMotionEvent_getX(ev, 0)), int(AMotionEvent_getY(ev, 0)));
            g_touch_down = false;
        }
        return 1;
    }
    if (type == AINPUT_EVENT_TYPE_KEY) {
        int32_t code = AKeyEvent_getKeyCode(ev);
        if (code == AKEYCODE_BACK) {
            int32_t action = AKeyEvent_getAction(ev);
            g_back_down = (action == AKEY_EVENT_ACTION_DOWN);
            if (action == AKEY_EVENT_ACTION_UP) g_user_close = true; // back = ESC
            return 1;
        }
    }
    return 0;
}

static void on_cmd(android_app *, int32_t cmd) {
    switch (cmd) {
    case APP_CMD_INIT_WINDOW:
        LOGI("lifecycle INIT_WINDOW");
        if (!egl_init_for_window()) LOGE("egl init failed");
        break;
    case APP_CMD_TERM_WINDOW:
        LOGI("lifecycle TERM_WINDOW");
        egl_kill_surface();
        break;
    case APP_CMD_PAUSE:
        LOGI("lifecycle PAUSE");
        break;
    case APP_CMD_RESUME:
        LOGI("lifecycle RESUME");
        break;
    case APP_CMD_STOP:
        LOGI("lifecycle STOP");
        break;
    case APP_CMD_DESTROY:
        LOGI("lifecycle DESTROY");
        break;
    default: break;
    }
}
#endif // ONETRI_DESKTOP_HARNESS

} // namespace onetri

// ============================================================================
// das native module "glfw" - the GLFW surface glfw_boost and the game use
// ============================================================================
namespace das {

static int32_t  ot_glfw_init() { return 1; }
static void     ot_glfw_terminate() {}
static void     ot_glfw_window_hint(int, int) {}   // GLES3 always; hints ignored
static GLFWwindow *ot_glfw_create_window(int, int, const char *, GLFWmonitor *, GLFWwindow *) {
#ifdef ONETRI_GL_HARNESS
    if (!onetri::egl_init_for_window()) {
        fprintf(stderr, "GLH: egl init failed in createWindow\n");
        return nullptr;
    }
    return reinterpret_cast<GLFWwindow *>(reinterpret_cast<void *>(intptr_t(0x1)));
#else
    // wait until the activity hands us a window (or the user leaves)
    for (int i = 0; i < 1500 && !(onetri::g_app && onetri::g_app->window); i++) {
        if (onetri::g_user_close) return nullptr;
        usleep(20000);
        onetri::poll_once();
    }
    if (!onetri::egl_init_for_window()) {
        LOGE("egl init failed in createWindow");
        return nullptr;
    }
    return reinterpret_cast<GLFWwindow *>(reinterpret_cast<void *>(intptr_t(0x1)));
#endif
}
static void ot_glfw_make_context_current(GLFWwindow *) {}
static int  ot_glfw_window_should_close(GLFWwindow *) {
    return (onetri::g_user_close || (onetri::g_app && onetri::g_app->destroyRequested)) ? 1 : 0;
}
static void ot_glfw_poll_events() { onetri::poll_once(); }
// ---- in-game framebuffer capture (the emulator's compositor screencap
// returns garbage under TCG; read our own back buffer instead).
// Self-test builds only (ONETRI_EMU_SELFTEST) - release builds compile
// this to nothing.
#if defined(ONETRI_EMU_SELFTEST) && !defined(ONETRI_DESKTOP_HARNESS)
static void ot_save_shot() {
    static int shot_no = 0;
    if (shot_no >= 64 || !onetri::g_app) return;
    char name[64];
    snprintf(name, sizeof(name), "/shot%02d.ppm", shot_no++);
    const int w = onetri::GAME_W, h = onetri::GAME_H;
    std::vector<uint8_t> px(size_t(w) * h * 4);
    static bool probed = false;
    if (!probed) {
        probed = true;
        GLint fb = -1, vp[4] = {0,0,0,0};
        glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fb);
        glGetIntegerv(GL_VIEWPORT, vp);
        const unsigned char *cv = glGetString(GL_RENDERER);
        LOGI("gl renderer=%s fb=%d vp=%d,%d,%dx%d", cv ? (const char*)cv : "?",
             fb, vp[0], vp[1], vp[2], vp[3]);
    }
    unsigned char c[4] = {0,0,0,0};
    glReadPixels(w/2, h/2, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, c);
    LOGI("probe center=%02x%02x%02x%02x err=%d", c[0], c[1], c[2], c[3], (int)glGetError());
    glReadPixels(0, 0, w, h, GL_RGBA, GL_UNSIGNED_BYTE, px.data());
    GLenum err = glGetError();
    if (err != GL_NO_ERROR) { LOGI("shot glerror %d", (int)err); return; }
    std::vector<uint8_t> rgb(size_t(w) * h * 3);
    for (int i = 0; i < w * h; i++) {
        rgb[i*3+0] = px[i*4+0]; rgb[i*3+1] = px[i*4+1]; rgb[i*3+2] = px[i*4+2];
    }
    // internal copy + pullable external copy (Android/data/... on API 29
    // is readable by adb)
    std::string path = std::string(onetri::g_app->activity->internalDataPath) + name;
    FILE *f = fopen(path.c_str(), "wb");
    if (f) {
        fprintf(f, "P6\n%d %d\n255\n", w, h);
        fwrite(rgb.data(), 1, rgb.size(), f);
        fclose(f);
    }
    std::string epath = std::string(onetri::g_app->activity->externalDataPath) + name;
    FILE *ef = fopen(epath.c_str(), "wb");
    if (ef) {
        fprintf(ef, "P6\n%d %d\n255\n", w, h);
        fwrite(rgb.data(), 1, rgb.size(), ef);
        fclose(ef);
    }
    LOGI("shot saved %s", name);
}
#endif // !ONETRI_DESKTOP_HARNESS
static void ot_glfw_swap_buffers(GLFWwindow *) {
#if defined(ONETRI_GL_HARNESS)
    static int shot1 = getenv("GLH_SHOT1") ? atoi(getenv("GLH_SHOT1")) : 200;
    static int tap_f = getenv("GLH_TAP")    ? atoi(getenv("GLH_TAP"))    : 240;
    static int shot2 = getenv("GLH_SHOT2") ? atoi(getenv("GLH_SHOT2")) : 300;
    static int shot3 = getenv("GLH_SHOT3") ? atoi(getenv("GLH_SHOT3")) : -1;
    static int end_f = getenv("GLH_END")   ? atoi(getenv("GLH_END"))   : 380;
    onetri::g_hframe++;
    // host verification usually runs unthrottled; GLH_REALTIME makes the
    // game's time-based opening/menu animations reach the same states a
    // phone shows.
    if (getenv("GLH_REALTIME")) usleep(16000);
    // shot the title (scan on), then (late) the scan-off title with the
    // idle spinner, tap LEFT (=> catching), shot the catching scene
    if (onetri::g_hframe == shot1 || onetri::g_hframe == shot2 || onetri::g_hframe == shot3)
        onetri::glh_save_shot();
    if (onetri::g_hframe == tap_f) {
        onetri::g_mouse_x = onetri::GAME_W * 0.25f;
        onetri::g_mouse_y = onetri::GAME_H * 0.5f;
        onetri::g_touch_down = true;
        fprintf(stderr, "GLH sim tap left at frame %d\n", tap_f);
    } else if (onetri::g_hframe == tap_f + 2) {
        onetri::g_touch_down = false;
    }
    if (onetri::g_hframe >= end_f)
        onetri::g_user_close = true;
    if (onetri::g_egl_ok) {
        GLenum resid = glGetError();
        if (resid != GL_NO_ERROR)
            fprintf(stderr, "GLH residual glerror 0x%x at frame %d\n", resid, onetri::g_hframe);
        eglSwapBuffers(onetri::g_dpy, onetri::g_sfc);
    }
#elif defined(ONETRI_DESKTOP_HARNESS)
    onetri::poll_once();
#else
    // while the surface is away (activity paused) wait, still pumping events.
    // Do not call into GL while the app is in the background: some mobile
    // drivers assume a current context and crash/misrender otherwise.
    while (!onetri::g_egl_ok && !onetri::g_user_close
           && !(onetri::g_app && onetri::g_app->destroyRequested)) {
        onetri::poll_once();
        usleep(20000);
    }
    if (onetri::g_egl_ok && onetri::g_dpy != EGL_NO_DISPLAY && onetri::g_sfc != EGL_NO_SURFACE) {
#ifdef ONETRI_DEBUG_PROBE
        onetri::probe_frame();
#endif
#ifdef ONETRI_EMU_SELFTEST
        // emulator self-test scaffolding: in-game framebuffer shots, a
        // deterministic 45 s sim-tap (title -> catching), swap logging
        static int frame_no = 0;
        static bool prev_touch = false;
        static double simt = -1.0;
        frame_no++;
        double t = onetri::now_sec() - onetri::g_start;
        if (simt < 0 && t > 45.0) {
            simt = t;
            onetri::g_mouse_x = onetri::GAME_W * 0.25f;
            onetri::g_mouse_y = onetri::GAME_H * 0.5f;
            onetri::g_touch_down = true;
            LOGI("sim tap left at %.1fs", t);
        } else if (simt > 0 && t > simt + 0.3 && onetri::g_touch_down) {
            onetri::g_touch_down = false;   // release after ~2 frames
        }
        bool click = onetri::g_touch_down && !prev_touch;
        prev_touch = onetri::g_touch_down;
        if (click) LOGI("click seen at %.1fs mouse=%.0f,%.0f", t,
                        onetri::g_mouse_x, onetri::g_mouse_y);
        if ((frame_no % 120 == 0) || click)
            ot_save_shot();
        static int swlog = 0;
        if (swlog++ < 3) {
            EGLBoolean rc = eglSwapBuffers(onetri::g_dpy, onetri::g_sfc);
            LOGI("eglSwapBuffers rc=%d err=0x%x", (int)rc, (unsigned)eglGetError());
        } else
            eglSwapBuffers(onetri::g_dpy, onetri::g_sfc);
#else
        eglSwapBuffers(onetri::g_dpy, onetri::g_sfc);
#endif
    }
#endif
}
static double ot_glfw_get_time() { return onetri::now_sec() - onetri::g_start; }
static void ot_glfw_get_cursor_pos(GLFWwindow *, double *x, double *y) {
    if (x) *x = onetri::g_mouse_x;
    if (y) *y = onetri::g_mouse_y;
}
static int ot_glfw_get_mouse_button(GLFWwindow *, int btn) {
    return btn == 0 && onetri::g_touch_down ? 1 : 0;
}
static void ot_glfw_set_cursor_pos(GLFWwindow *, double x, double y) {
    // The engine uses this to recenter the look cursor; on touch there is
    // no pointer to warp, so just keep the logical position in sync.
    onetri::g_mouse_x = float(x);
    onetri::g_mouse_y = float(y);
}
static void ot_glfw_set_window_title(GLFWwindow *, const char *) {}
static void ot_glfw_set_input_mode(GLFWwindow *, int, int) {}
static int ot_glfw_get_key(GLFWwindow *, int key) {
    return key == 256 && onetri::g_back_down ? 1 : 0;   // VK_ESCAPE = back button
}
static void ot_glfw_destroy_window(GLFWwindow *) {}
static void ot_glfw_get_framebuffer_size(GLFWwindow *, int *w, int *h) {
#ifdef ONETRI_GL_HARNESS
    if (w) *w = onetri::g_hwin_w;
    if (h) *h = onetri::g_hwin_h;
#else
    // the game asks for the real drawable size; its logical 1280x800
    // coordinates are letterboxed by the renderer/native host.
    if (w) *w = onetri::g_win_w > 0 ? onetri::g_win_w : onetri::GAME_W;
    if (h) *h = onetri::g_win_h > 0 ? onetri::g_win_h : onetri::GAME_H;
#endif
}

class Module_glfw : public Module {
protected:
    bool initialized = false;
public:
    Module_glfw() : Module("glfw") {}
    bool initDependencies() override {
        if (initialized) return true;
        initialized = true;
        // the daslang builtin module registers as "$" - there is no module
        // named "builtin", and require("builtin") returned nullptr making
        // this init fail on device ("Unable to initialize some modules:
        // glfw"). The generated modules just add the builtin library:
        ModuleLibrary lib(this);
        lib.addBuiltInModule();
        LOGI("glfw module: registering externs");
        addConstant<int>(*this, "GLFW_CONTEXT_VERSION_MAJOR", 0x00020004);
        addConstant<int>(*this, "GLFW_CONTEXT_VERSION_MINOR", 0x00020005);
        addConstant<int>(*this, "GLFW_OPENGL_PROFILE", 0x00022001);
        addConstant<int>(*this, "GLFW_OPENGL_CORE_PROFILE", 0x00032001);
        addConstant<int>(*this, "GLFW_OPENGL_COMPAT_PROFILE", 0x00032002);
        addConstant<int>(*this, "GLFW_OPENGL_FORWARD_COMPAT", 0x00022003);
        addConstant<int>(*this, "GLFW_CONTEXT_DEBUG", 0x00022006);
        addConstant<int>(*this, "GLFW_SAMPLES", 0x0002100D);
        addConstant<int>(*this, "GLFW_CURSOR", 0x00033001);
        addConstant<int>(*this, "GLFW_CURSOR_NORMAL", 0x00034001);
        addConstant<int>(*this, "GLFW_CURSOR_DISABLED", 0x00034003);
        // keys the game reads (values are the GLFW/USB key codes)
        const struct { const char * name; int value; } keys[] = {
            {"GLFW_KEY_SPACE", 32}, {"GLFW_KEY_APOSTROPHE", 39},
            {"GLFW_KEY_COMMA", 44}, {"GLFW_KEY_MINUS", 45},
            {"GLFW_KEY_PERIOD", 46}, {"GLFW_KEY_SLASH", 47},
            {"GLFW_KEY_0", 48}, {"GLFW_KEY_1", 49}, {"GLFW_KEY_2", 50},
            {"GLFW_KEY_3", 51}, {"GLFW_KEY_4", 52}, {"GLFW_KEY_5", 53},
            {"GLFW_KEY_6", 54}, {"GLFW_KEY_7", 55}, {"GLFW_KEY_8", 56},
            {"GLFW_KEY_9", 57}, {"GLFW_KEY_SEMICOLON", 59},
            {"GLFW_KEY_EQUAL", 61},
            {"GLFW_KEY_A", 65}, {"GLFW_KEY_B", 66}, {"GLFW_KEY_C", 67},
            {"GLFW_KEY_D", 68}, {"GLFW_KEY_E", 69}, {"GLFW_KEY_F", 70},
            {"GLFW_KEY_G", 71}, {"GLFW_KEY_H", 72}, {"GLFW_KEY_I", 73},
            {"GLFW_KEY_J", 74}, {"GLFW_KEY_K", 75}, {"GLFW_KEY_L", 76},
            {"GLFW_KEY_M", 77}, {"GLFW_KEY_N", 78}, {"GLFW_KEY_O", 79},
            {"GLFW_KEY_P", 80}, {"GLFW_KEY_Q", 81}, {"GLFW_KEY_R", 82},
            {"GLFW_KEY_S", 83}, {"GLFW_KEY_T", 84}, {"GLFW_KEY_U", 85},
            {"GLFW_KEY_V", 86}, {"GLFW_KEY_W", 87}, {"GLFW_KEY_X", 88},
            {"GLFW_KEY_Y", 89}, {"GLFW_KEY_Z", 90},
            {"GLFW_KEY_ESCAPE", 256}, {"GLFW_KEY_ENTER", 257},
            {"GLFW_KEY_TAB", 258}, {"GLFW_KEY_BACKSPACE", 259},
            {"GLFW_KEY_INSERT", 260}, {"GLFW_KEY_DELETE", 261},
            {"GLFW_KEY_RIGHT", 262}, {"GLFW_KEY_LEFT", 263},
            {"GLFW_KEY_DOWN", 264}, {"GLFW_KEY_UP", 265},
            {"GLFW_KEY_PAGE_UP", 266}, {"GLFW_KEY_PAGE_DOWN", 267},
            {"GLFW_KEY_HOME", 268}, {"GLFW_KEY_END", 269},
            {"GLFW_KEY_LEFT_SHIFT", 340}, {"GLFW_KEY_LEFT_CONTROL", 341},
            {"GLFW_KEY_LEFT_ALT", 342},
            {"GLFW_KEY_RIGHT_SHIFT", 344}, {"GLFW_KEY_RIGHT_CONTROL", 345},
            {"GLFW_KEY_RIGHT_ALT", 346},
        };
        for (const auto &k : keys) addConstant<int>(*this, k.name, k.value);
        // opaque handle types need module-local annotations, exactly like the
        // generated dasGLFW does (dasGLFW.dummy.add.inc) - makeHandleType looks
        // them up in the owning module first
        addAnnotation(new DummyTypeAnnotation("GLFWmonitor", "GLFWmonitor", 1, 1));
        addAnnotation(new DummyTypeAnnotation("GLFWwindow", "GLFWwindow", 1, 1));
        addExtern<DAS_BIND_FUN(ot_glfw_init)>(*this, lib, "glfwInit",
            SideEffects::accessExternal, "ot_glfw_init");
        addExtern<DAS_BIND_FUN(ot_glfw_terminate)>(*this, lib, "glfwTerminate",
            SideEffects::modifyExternal, "ot_glfw_terminate");
        addExtern<DAS_BIND_FUN(ot_glfw_window_hint)>(*this, lib, "glfwWindowHint",
            SideEffects::accessExternal, "ot_glfw_window_hint");
        addExtern<DAS_BIND_FUN(ot_glfw_create_window)>(*this, lib, "glfwCreateWindow",
            SideEffects::accessExternal, "ot_glfw_create_window");
        addExtern<DAS_BIND_FUN(ot_glfw_make_context_current)>(*this, lib, "glfwMakeContextCurrent",
            SideEffects::accessExternal, "ot_glfw_make_context_current");
        addExtern<DAS_BIND_FUN(ot_glfw_window_should_close)>(*this, lib, "glfwWindowShouldClose",
            SideEffects::accessExternal, "ot_glfw_window_should_close");
        addExtern<DAS_BIND_FUN(ot_glfw_poll_events)>(*this, lib, "glfwPollEvents",
            SideEffects::modifyExternal, "ot_glfw_poll_events");
        addExtern<DAS_BIND_FUN(ot_glfw_swap_buffers)>(*this, lib, "glfwSwapBuffers",
            SideEffects::modifyExternal, "ot_glfw_swap_buffers");
        addExtern<DAS_BIND_FUN(ot_glfw_get_time)>(*this, lib, "glfwGetTime",
            SideEffects::accessExternal, "ot_glfw_get_time");
        addExtern<DAS_BIND_FUN(ot_glfw_get_cursor_pos)>(*this, lib, "glfwGetCursorPos",
            SideEffects::modifyExternal, "ot_glfw_get_cursor_pos");
        addExtern<DAS_BIND_FUN(ot_glfw_set_cursor_pos)>(*this, lib, "glfwSetCursorPos",
            SideEffects::modifyExternal, "ot_glfw_set_cursor_pos");
        addExtern<DAS_BIND_FUN(ot_glfw_set_window_title)>(*this, lib, "glfwSetWindowTitle",
            SideEffects::modifyExternal, "ot_glfw_set_window_title");
        addExtern<DAS_BIND_FUN(ot_glfw_set_input_mode)>(*this, lib, "glfwSetInputMode",
            SideEffects::modifyExternal, "ot_glfw_set_input_mode");
        addExtern<DAS_BIND_FUN(ot_glfw_get_mouse_button)>(*this, lib, "glfwGetMouseButton",
            SideEffects::accessExternal, "ot_glfw_get_mouse_button");
        addExtern<DAS_BIND_FUN(ot_glfw_get_key)>(*this, lib, "glfwGetKey",
            SideEffects::accessExternal, "ot_glfw_get_key");
        addExtern<DAS_BIND_FUN(ot_glfw_destroy_window)>(*this, lib, "glfwDestroyWindow",
            SideEffects::accessExternal, "ot_glfw_destroy_window");
        addExtern<DAS_BIND_FUN(ot_glfw_get_framebuffer_size)>(*this, lib, "glfwGetFramebufferSize",
            SideEffects::accessExternal, "ot_glfw_get_framebuffer_size");
        LOGI("glfw module: externs registered, init ok");
        return true;
    }
    virtual ModuleAotType aotRequire(TextWriter &) const override {
        return ModuleAotType::cpp;
    }
};
REGISTER_MODULE_IN_NAMESPACE(Module_glfw, das);

} // namespace das

// static native modules pulled into this monolith (external "C" entry
// points generated by REGISTER_MODULE_IN_NAMESPACE in each module .cpp)
extern "C" das::Module * register_Module_Audio();
extern "C" das::Module * register_Module_dasOpenGL();
extern "C" das::Module * register_Module_StbImage();
extern "C" das::Module * register_Module_Raster();
extern "C" das::Module * register_Module_StbTrueType();
extern "C" das::Module * register_Module_glfw();

namespace onetri {

#ifndef ONETRI_DESKTOP_HARNESS
// ============================================================================
// stdout/stderr -> logcat
// ============================================================================
static int g_logcat_pipe[2] = { -1, -1 };
static void *logcat_thread_fn(void *) {
    char buf[1024];
    ssize_t n;
    while ((n = read(g_logcat_pipe[0], buf, sizeof(buf) - 1)) > 0) {
        buf[n] = 0;
        char *p = buf, *nl;
        while ((nl = strchr(p, '\n'))) { *nl = 0; if (*p) LOGI("%s", p); p = nl + 1; }
        if (*p) LOGI("%s", p);
    }
    return nullptr;
}
static void redirect_stdio_to_logcat() {
    if (pipe(g_logcat_pipe) != 0) return;
    dup2(g_logcat_pipe[1], STDOUT_FILENO);
    dup2(g_logcat_pipe[1], STDERR_FILENO);
    static pthread_t th;
    pthread_create(&th, nullptr, logcat_thread_fn, nullptr);
}

// ============================================================================
// asset extraction: the APK assets/ IS the das_root tree
// (daslib, modules, engine, game, models, sounds, onetri.das_project).
// dirlist.txt lists every staged file (AAssetDir cannot recurse); copied
// once into the app files directory.
// ============================================================================
static void mkdirs(const std::string &p) {
    std::string cur;
    size_t i = 0;
    while (i < p.size()) {
        size_t j = p.find('/', i);
        if (j == std::string::npos) j = p.size();
        cur = p.substr(0, j);
        if (!cur.empty()) mkdir(cur.c_str(), 0775);
        i = j + 1;
    }
}

// The editable das_root lives in app-specific external storage. It needs
// no permissions and is reachable over USB/MTP or adb without root:
//   Android/data/io.daslang.onetri/files/onetri/
// Fall back to internal storage only if the device has no external files
// directory at all.
static std::string writable_data_path(android_app *app) {
    const char *ext = app->activity->externalDataPath;
    if (ext && *ext) return std::string(ext) + "/onetri";
    LOGI("external data path unavailable; using internal storage");
    return std::string(app->activity->internalDataPath) + "/onetri";
}

// Extract the APK's asset tree once, then preserve user edits. Existing
// files are never overwritten; deleting a file (or the whole tree) and
// restarting restores the APK original. dirlist.txt and the editing
// instructions are refreshed because they are metadata, not game code.
static void extract_assets(android_app *app, const std::string &base) {
    mkdirs(base);
    AAssetManager *am = app->activity->assetManager;
    AAsset *ld = AAssetManager_open(am, "dirlist.txt", AASSET_MODE_BUFFER);
    if (!ld) { LOGE("no dirlist.txt asset"); return; }
    const char *data = (const char *)AAsset_getBuffer(ld);
    off_t len = AAsset_getLength(ld);
    std::string list(data, len);
    AAsset_close(ld);
    size_t pos = 0;
    int n = 0, kept = 0;
    while (pos <= list.size()) {
        size_t e = list.find('\n', pos);
        if (e == std::string::npos) e = list.size();
        std::string path = list.substr(pos, e - pos);
        while (!path.empty() && (path.back() == '\r' || path.back() == '\n')) path.pop_back();
        if (!path.empty()) {
            std::string dst = base + "/" + path;
            std::string dir = dst.substr(0, dst.find_last_of('/'));
            if (!dir.empty()) mkdirs(dir);
            bool metadata = (path == "dirlist.txt" || path == "EDIT_DASCRIPT.txt");
            struct stat st;
            if (!metadata && stat(dst.c_str(), &st) == 0) {
                kept++;
            } else {
                AAsset *a = AAssetManager_open(am, path.c_str(), AASSET_MODE_STREAMING);
                if (a) {
                    FILE *f = fopen(dst.c_str(), "wb");
                    if (f) {
                        char buf[65536];
                        int r;
                        while ((r = AAsset_read(a, buf, sizeof(buf))) > 0)
                            fwrite(buf, 1, r, f);
                        fclose(f);
                        chmod(dst.c_str(), 0664);
                        n++;
                    } else {
                        LOGE("cannot write %s", dst.c_str());
                    }
                    AAsset_close(a);
                } else {
                    LOGE("asset missing: %s", path.c_str());
                }
            }
        }
        if (e == list.size()) break;
        pos = e + 1;
    }
    LOGI("extracted %d asset files, kept %d existing files in %s",
         n, kept, base.c_str());
}
#endif // ONETRI_DESKTOP_HARNESS

static int run_game(const std::string &base, const std::vector<std::string> &extra_args) {
    using namespace das;
    // the daslang CLI registration order: builtins, static modules, Initialize
    register_builtin_modules();
    NEED_MODULE(Module_Audio);
    NEED_MODULE(Module_dasOpenGL);
    NEED_MODULE(Module_StbImage);
    NEED_MODULE(Module_Raster);
    NEED_MODULE(Module_StbTrueType);
    NEED_MODULE(Module_glfw);
    Module::Initialize();
    chdir(base.c_str());
    setDasRoot(base);
    g_start = onetri::now_sec();

    TextWriter tout;
    int exitCode = 1;
    // modules resolve through the bundled project file (its module_get maps
    // glfw/opengl/glsl/audio requires onto the assets tree)
    auto access = get_file_access("onetri.das_project");
    ModuleFileCache moduleCache;
    ModuleGroup dummyGroup;
    CodeOfPolicies policies;
    policies.persistent_heap = true;
    moduleCache.install(ModuleFileCache::defaultPath("engine/app.das", "", ""),
                        ModuleFileCache::defaultPath("engine/app.das", "", ""), false);
    // The runtime reports platform "emscripten" (ONETRI_GLES3_HOST), so
    // dasGlsl emits "#version 300 es" for the GLES3 EGL context. No user
    // arguments are needed; parse_cli rejects anything it does not know.
    std::vector<char *> argv;
    argv.push_back((char *)"onetri");
    argv.push_back((char *)"engine/app.das");
    argv.push_back((char *)"--");
    for (auto &a : extra_args) argv.push_back((char *)a.c_str());
    setCommandLineArguments(int(argv.size()), argv.data());

    auto program = compileDaScript("engine/app.das", access, tout, dummyGroup, policies);
    if (!program) { LOGE("no program"); return 1; }
    if (program->failed()) {
        for (auto &err : program->errors)
            LOGE("%s", reportError(err.at, err.what, err.extra, err.fixme, err.cerr).c_str());
        return 1;
    }
    LOGI("dascript compiled");
    auto pctx = SimulateWithErrReport(program, tout);
    if (!pctx) { LOGE("simulate failed"); return 1; }
    LOGI("dascript running");
    auto fn = pctx->findFunction("main");
    if (!fn) { LOGE("main not found"); return 1; }
    pctx->restart();
    pctx->evalWithCatch(fn, nullptr);
    if (auto ex = pctx->getException()) {
        LOGE("EXCEPTION: %s at %s", ex, pctx->exceptionAt.describe().c_str());
        return 1;
    }
    LOGI("program finished");
    return 0;
}

} // namespace onetri

#ifdef ONETRI_DESKTOP_HARNESS
// harness entry: argv[1] = das root (the staged assets tree), the rest are
// passed to the game's parse_cli (e.g. -backend null -max-frames 60)
int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: harness <das_root> [game args...]\n"); return 2; }
    std::string base = argv[1];
    std::vector<std::string> extra;
    for (int i = 2; i < argc; i++) extra.push_back(argv[i]);
    int rc = onetri::run_game(base, extra);
    // module teardown balance (the CLI does the same)
    das::Module::Shutdown(true, true);
    return rc;
}
#else
extern "C" void android_main(android_app *app) {
    app->onAppCmd = onetri::on_cmd;
    app->onInputEvent = onetri::on_input;
    onetri::redirect_stdio_to_logcat();
    onetri::g_app = app;
    onetri::g_start = onetri::now_sec();
    int events;
    android_poll_source *source;
    // pump until the activity hands us a window
    while (!app->destroyRequested && !onetri::g_user_close && !app->window) {
        int ident = ALooper_pollAll(-1, nullptr, &events, (void **)&source);
        if (ident >= 0 && source) source->process(app, source);
    }
    if (app->window && !app->destroyRequested && !onetri::g_user_close) {
        std::string base = onetri::writable_data_path(app);
        LOGI("editable das root: %s", base.c_str());
        onetri::extract_assets(app, base);
        onetri::run_game(base, {});
        ANativeActivity_finish(app->activity);
    }
    // keep the poll loop alive until the system destroys the activity
    while (!app->destroyRequested) {
        int ident = ALooper_pollAll(-1, nullptr, &events, (void **)&source);
        if (ident >= 0 && source) source->process(app, source);
    }
}
#endif
