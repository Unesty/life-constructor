#!/usr/bin/env python3
# Apply the OneTri Android/GLES3-host patches to the daScript source tree
# (idempotent: safe to re-run). Called from mkandroid.sh step5.
import os, sys

REPO = sys.argv[1] if len(sys.argv) > 1 else "/var/tmp/android/dascript"
os.chdir(REPO)

def patch(path, old, new, tag):
    s = open(path).read()
    if tag in s:
        print("already:", tag)
        return
    assert s.count(old) == 1, "anchor not found in %s: %r" % (path, old[:80])
    open(path, "w").write(s.replace(old, new))
    print("patched:", tag)

# 1. android bionic has no execinfo backtrace_symbols: exclude android from
#    the base crash handler (header condition + cpp branch)
patch("include/daScript/misc/crash_handler.h",
      "DAS_USE_BASE_CRASH_HANDLER && (defined(_WIN32) || ((defined(__linux__) || defined(__APPLE__)) && !defined(__EMSCRIPTEN__)))",
      "DAS_USE_BASE_CRASH_HANDLER && (defined(_WIN32) || ((defined(__linux__) || defined(__APPLE__)) && !defined(__EMSCRIPTEN__) && !defined(__ANDROID__)))",
      "!defined(__EMSCRIPTEN__) && !defined(__ANDROID__)))\n#define DAS_CRASH_HANDLER_PLATFORM_SUPPORTED 1")
patch("src/hal/crash_handler.cpp",
      "#elif DAS_CRASH_HANDLER_PLATFORM_SUPPORTED && ((defined(__linux__) || defined(__APPLE__)) && !defined(__EMSCRIPTEN__))",
      "#elif DAS_CRASH_HANDLER_PLATFORM_SUPPORTED && ((defined(__linux__) || defined(__APPLE__)) && !defined(__EMSCRIPTEN__) && !defined(__ANDROID__))",
      "!defined(__EMSCRIPTEN__) && !defined(__ANDROID__))")

# 2. GLES3 targets (android .so, desktop harness) present themselves to the
#    das layer as the emscripten platform: opengl_boost_internal folds
#    WEBGL_BUILD off it (GLES3 has no GL4.5 DSA - the device failed to
#    compile opengl_boost on exactly those call sites), glsl_internal emits
#    "#version 300 es". Nothing else in daslib/the game reads the string.
patch("src/builtin/module_builtin_runtime.cpp",
      """    const char * das_get_platform_name() {
        #if defined(_WIN32) || defined(_WIN64)""",
      """    const char * das_get_platform_name() {
        #if defined(ONETRI_GLES3_HOST)
            return "emscripten";
        #elif defined(_WIN32) || defined(_WIN64)""",
      "defined(ONETRI_GLES3_HOST)")

# 3. the GLES3 host links real libGLESv3 functions; the desktop-only link
#    stubs for the 7 buffer wrappers must not shadow them (on device they
#    silently no-op every buffer call)
patch("modules/dasOpenGL/src/dasOpenGL.main.cpp",
      "#ifndef __EMSCRIPTEN__",
      "#if !defined(__EMSCRIPTEN__) && !defined(ONETRI_GLES3_HOST)",
      "!defined(ONETRI_GLES3_HOST)")

print("patch_dascript: done")
