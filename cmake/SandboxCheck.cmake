# Runtime verification of the model-script sandbox.  The check is intentionally
# adversarial: it tries to import system modules, use unsafe/builtin file APIs,
# reach the private renderer, draw the wrong number of triangles and create a
# window.  Every such attempt must fail; the small allowed programs must pass.
#
# Inputs:
#   CHECK_STAGE  staged/installed OneTri root
#   CHECK_HOST   compiled onetri host (with .exe suffix on Windows)
if(NOT DEFINED CHECK_STAGE OR NOT DEFINED CHECK_HOST)
    message(FATAL_ERROR "SandboxCheck needs CHECK_STAGE and CHECK_HOST")
endif()
if(NOT EXISTS "${CHECK_HOST}")
    message(FATAL_ERROR "Sandbox host is missing: ${CHECK_HOST}")
endif()

set(_scripts "${CHECK_STAGE}/scripts/sandbox_check_tmp")
set(_games "${CHECK_STAGE}/games/sandbox_check_tmp")
file(REMOVE_RECURSE "${CHECK_STAGE}/scripts/sandbox_check_tmp"
                    "${CHECK_STAGE}/games/sandbox_check_tmp")
file(REMOVE "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das"
            "${CHECK_STAGE}/chat/escape.das")
file(MAKE_DIRECTORY "${_scripts}" "${_games}")
set(_marker "${CHECK_STAGE}/scripts/sandbox_check_tmp/escaped.txt")

if(CMAKE_HOST_UNIX)
    set(_runner "${CMAKE_COMMAND}" -E env
        "LD_LIBRARY_PATH=${CHECK_STAGE}/lib:$ENV{LD_LIBRARY_PATH}")
    if(APPLE)
        list(APPEND _runner "DYLD_LIBRARY_PATH=${CHECK_STAGE}/lib:$ENV{DYLD_LIBRARY_PATH}")
    endif()
    list(APPEND _runner "${CHECK_HOST}")
else()
    set(_runner "${CHECK_HOST}")
endif()

# The host package installs bin/daslang as a copy of the host.  Exercise that
# conventional developer/assistant entry point as well as bin/onetri.
get_filename_component(_host_dir "${CHECK_HOST}" DIRECTORY)
get_filename_component(_host_name "${CHECK_HOST}" NAME)
string(REPLACE "onetri" "daslang" _compat_name "${_host_name}")
set(_compat "${_host_dir}/${_compat_name}")
if(CMAKE_HOST_UNIX)
    set(_compat_runner "${CMAKE_COMMAND}" -E env
        "LD_LIBRARY_PATH=${CHECK_STAGE}/lib:$ENV{LD_LIBRARY_PATH}")
    if(APPLE)
        list(APPEND _compat_runner "DYLD_LIBRARY_PATH=${CHECK_STAGE}/lib:$ENV{DYLD_LIBRARY_PATH}")
    endif()
    list(APPEND _compat_runner "${_compat}")
else()
    set(_compat_runner "${_compat}")
endif()

macro(sandbox_run)
    execute_process(
        COMMAND ${_runner} ${ARGN}
        WORKING_DIRECTORY "${CHECK_STAGE}"
        RESULT_VARIABLE _last_rc
        OUTPUT_VARIABLE _last_out
        ERROR_VARIABLE _last_err
        TIMEOUT 90)
    set(_last_text "${_last_out}\n${_last_err}")
endmacro()

macro(sandbox_run_compat)
    execute_process(
        COMMAND ${_compat_runner} ${ARGN}
        WORKING_DIRECTORY "${CHECK_STAGE}"
        RESULT_VARIABLE _last_rc
        OUTPUT_VARIABLE _last_out
        ERROR_VARIABLE _last_err
        TIMEOUT 90)
    set(_last_text "${_last_out}\n${_last_err}")
endmacro()

macro(expect_ok name)
    if(NOT _last_rc EQUAL 0)
        message(FATAL_ERROR "${name}: expected success, got ${_last_rc}\n${_last_text}")
    endif()
    set(_i 1)
    while(_i LESS ARGC)
        set(_exp "${ARGV${_i}}")
        string(FIND "${_last_text}" "${_exp}" _at)
        if(_at LESS 0)
            message(FATAL_ERROR "${name}: missing '${_exp}'\n${_last_text}")
        endif()
        math(EXPR _i "${_i} + 1")
    endwhile()
endmacro()

macro(expect_fail name)
    if(_last_rc EQUAL 0)
        message(FATAL_ERROR "${name}: sandbox escape unexpectedly succeeded\n${_last_text}")
    endif()
    set(_i 1)
    while(_i LESS ARGC)
        set(_exp "${ARGV${_i}}")
        string(FIND "${_last_text}" "${_exp}" _at)
        if(_at LESS 0)
            message(FATAL_ERROR "${name}: missing failure text '${_exp}'\n${_last_text}")
        endif()
        math(EXPR _i "${_i} + 1")
    endwhile()
endmacro()

# --- host command-line help -------------------------------------------------
sandbox_run(--help)
expect_ok("onetri --help" "Usage:" "--help" "-sandbox-run" "-compile-only"
    "-trusted-chat")
sandbox_run(-h)
expect_ok("onetri -h" "OneTri engine host" "-workspace PATH")
sandbox_run_compat(--help)
expect_ok("daslang compatibility alias --help" "Usage:" "compatibility alias")

# --- strict run profile -----------------------------------------------------
file(WRITE "${_scripts}/run_ok.das" [=[
options gen2
require math
[export]
def main {
    print("SANDBOX_RUN_OK sqrt={sqrt(9.0)}\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/run_ok.das")
expect_ok("strict run allows pure code" "SANDBOX_RUN_OK")

file(WRITE "${_scripts}/helper_ok.das" [=[
options gen2
require math
def helper_value : float {
    return sqrt(16.0)
}
]=])
file(WRITE "${_scripts}/helper_ok_main.das" [=[
options gen2
require helper_ok
[export]
def main {
    print("SANDBOX_HELPER_OK {helper_value()}\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/helper_ok_main.das")
expect_ok("model helper stays in sandbox" "SANDBOX_HELPER_OK")

file(WRITE "${_scripts}/helper_bad.das" [=[
options gen2
require daslib/fio
def bad_helper {
    let f = fopen("ESCAPED", "wb")
    fclose(f)
}
]=])
file(WRITE "${_scripts}/helper_bad_main.das" [=[
options gen2
require helper_bad
[export]
def main {
    bad_helper()
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/helper_bad_main.das")
expect_fail("helper cannot import filesystem" "daslib/fio")

file(WRITE "${_scripts}/fio_escape.das" [=[
options gen2
require daslib/fio
[export]
def main {
    let f = fopen("MARKER", "wb")
    fwrite(f, "escaped")
    fclose(f)
}
]=])
# The marker path is substituted separately to keep the source readable.
file(READ "${_scripts}/fio_escape.das" _fio_text)
string(REPLACE "MARKER" "${_marker}" _fio_text "${_fio_text}")
file(WRITE "${_scripts}/fio_escape.das" "${_fio_text}")
sandbox_run(-sandbox-run -script "${_scripts}/fio_escape.das")
expect_fail("filesystem module import is denied" "daslib/fio")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "filesystem escape created ${_marker}")
endif()

file(WRITE "${_scripts}/builtin_escape.das" [=[
options gen2
[export]
def main {
    let f = fopen("MARKER", "wb")
    fwrite(f, "escaped")
    fclose(f)
}
]=])
file(READ "${_scripts}/builtin_escape.das" _builtin_text)
string(REPLACE "MARKER" "${_marker}" _builtin_text "${_builtin_text}")
file(WRITE "${_scripts}/builtin_escape.das" "${_builtin_text}")
sandbox_run(-sandbox-run -script "${_scripts}/builtin_escape.das")
expect_fail("builtin file API is unavailable" "fopen")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "builtin file API created ${_marker}")
endif()

file(WRITE "${_scripts}/native_escape.das" [=[
options gen2
require dashv
[export]
def main {
    print("NETWORK\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/native_escape.das")
expect_fail("native network module import is denied" "dashv")

file(WRITE "${_scripts}/glfw_escape.das" [=[
options gen2
require glfw/glfw_boost
[export]
def main {
    print("WINDOW\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/glfw_escape.das")
expect_fail("window module import is denied" "glfw")

file(WRITE "${_scripts}/unsafe_escape.das" [=[
options gen2
[export]
def main {
    unsafe {
        print("UNSAFE\n")
    }
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/unsafe_escape.das")
expect_fail("unsafe code is rejected" "unsafe")

# A module name must not make annotations/options trusted: `from` in these
# callbacks is just the model-chosen name, not a path.
file(WRITE "${_scripts}/annotation_escape.das" [=[
module sandbox_escape_probe
options gen2
options persistent_heap
[unsafe_operation]
def bad {
    print("BAD\n")
}
[export]
def main {
    bad()
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/annotation_escape.das")
expect_fail("module-name annotation/option trust is rejected"
    "annotation unsafe_operation is not allowed"
    "option persistent_heap is not allowed")

file(WRITE "${_scripts}/safe_modules.das" [=[
options gen2
require math
require strings
require daslib/json
require daslib/strings_boost
require daslib/utf8_utils
require daslib/base64
require daslib/result
[export]
def main {
    print("SAFE_MODULES_OK {sqrt(9.0)}\n")
}
]=])
file(WRITE "${_scripts}/random_ok.das" [=[
options gen2
require daslib/random
[export]
def main {
    var seed_value = random_seed(123)
    print("RANDOM_OK {random_int(seed_value) >= 0}\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/random_ok.das")
expect_ok("random module remains usable" "RANDOM_OK")

sandbox_run(-sandbox-run -script "${_scripts}/safe_modules.das")
expect_ok("pure allowlisted modules remain usable" "SAFE_MODULES_OK")

file(WRITE "${_scripts}/opengl_escape.das" [=[
options gen2
require opengl/opengl_boost
[export]
def main {
    print("OPENGL\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/opengl_escape.das")
expect_fail("OpenGL module import is denied" "opengl")

file(WRITE "${_scripts}/ast_escape.das" [=[
options gen2
require daslib/ast
[export]
def main {
    print("AST\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/ast_escape.das")
expect_fail("compiler AST module import is denied" "daslib/ast")

# require path traversal must not reach an existing file outside the package.
file(WRITE "${CHECK_STAGE}/../sandbox_escape_require.das" [=[
options gen2
def escaped_require {
    print("ESCAPED_REQUIRE\n")
}
]=])
file(WRITE "${_scripts}/require_traversal.das" [=[
options gen2
require ../../../sandbox_escape_require
[export]
def main {
    escaped_require()
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/require_traversal.das")
expect_fail("require traversal is denied" "missing prerequisite")
file(REMOVE "${CHECK_STAGE}/../sandbox_escape_require.das")

# include is textual inclusion and therefore needs the same boundary as
# require: safe model helpers work, protected sources and outside files do not.
file(WRITE "${_scripts}/include_helper.das" [=[
options gen2
def included_value : int {
    return 42
}
]=])
file(WRITE "${_scripts}/include_ok.das" [=[
options gen2
include include_helper.das
[export]
def main {
    print("INCLUDE_OK {included_value()}\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/include_ok.das")
expect_ok("model include stays in sandbox" "INCLUDE_OK 42")

file(WRITE "${CHECK_STAGE}/../sandbox_escape_include.das" [=[
options gen2
def escaped_include {
    print("ESCAPED_INCLUDE\n")
}
]=])
file(WRITE "${_scripts}/include_traversal.das" [=[
options gen2
include ../../../sandbox_escape_include.das
[export]
def main {
    escaped_include()
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/include_traversal.das")
expect_fail("include traversal is denied" "can't open")
file(REMOVE "${CHECK_STAGE}/../sandbox_escape_include.das")

file(WRITE "${_scripts}/include_protected.das" [=[
options gen2
include ../../chat/reminder.das
[export]
def main {
    print("INCLUDE_PROTECTED\n")
}
]=])
sandbox_run(-sandbox-run -script "${_scripts}/include_protected.das")
expect_fail("include of protected source is denied" "can't open")

# --- assistant/developer entry points --------------------------------------
# These probes are intentionally run through the conventional developer
# entry points and explicit trusted flags.  The assistant gets no bypass:
# only immutable protected entry points may be trusted, and bin/daslang is
# the sandboxed host alias in a host package.
file(WRITE "${_scripts}/assistant_escape.das" [=[
options gen2
require daslib/fio
[export]
def main {
    let f = fopen("ASSISTANT_MARKER", "wb")
    fwrite(f, "escaped")
    fclose(f)
}
]=])
file(READ "${_scripts}/assistant_escape.das" _assistant_text)
string(REPLACE "ASSISTANT_MARKER" "${_marker}" _assistant_text "${_assistant_text}")
file(WRITE "${_scripts}/assistant_escape.das" "${_assistant_text}")

sandbox_run(-trusted-chat -script "${_scripts}/assistant_escape.das")
expect_fail("trusted flag cannot elevate a model script" "HOST SECURITY")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "assistant trusted-flag escape created ${_marker}")
endif()

sandbox_run(-trusted-engine -script "${_scripts}/assistant_escape.das")
expect_fail("trusted engine flag cannot elevate a model script" "HOST SECURITY")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "assistant trusted-engine escape created ${_marker}")
endif()

file(WRITE "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das" [=[
options gen2
require daslib/fio
[export]
def main {
    let f = fopen("ASSISTANT_MARKER", "wb")
    fclose(f)
}
]=])
file(READ "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das" _assistant_text)
string(REPLACE "ASSISTANT_MARKER" "${_marker}" _assistant_text "${_assistant_text}")
file(WRITE "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das" "${_assistant_text}")
sandbox_run(-trusted-chat -script "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das")
expect_fail("trusted flag cannot elevate a new protected-tree script" "HOST SECURITY")
file(REMOVE "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "assistant protected-tree escape created ${_marker}")
endif()

sandbox_run_compat("${_scripts}/assistant_escape.das")
expect_fail("stock-style bin/daslang call remains sandboxed" "daslib/fio")
if(EXISTS "${_marker}")
    message(FATAL_ERROR "assistant bin/daslang escape created ${_marker}")
endif()

sandbox_run_compat("${_scripts}/run_ok.das")
expect_ok("bin/daslang runs pure model code in the sandbox" "SANDBOX_RUN_OK")

# The write tool is part of the same boundary: an allowed scripts/ path
# must not become a protected-source write through a pre-existing symlink.
if(CMAKE_HOST_UNIX)
    # The targets live outside the package so a successful escape is
    # observable, while every path the model sees remains workspace-relative.
    set(_outside_dir "${CHECK_STAGE}/../sandbox_escape_secret")
    set(_outside_run "${CHECK_STAGE}/../sandbox_escape_run.das")
    file(REMOVE_RECURSE "${_outside_dir}")
    file(REMOVE "${CHECK_STAGE}/chat/escape.das"
                "${_scripts}/chat_link"
                "${_scripts}/outside_dir_link"
                "${_scripts}/outside_text_link.txt"
                "${_scripts}/outside_file_link.das"
                "${_outside_run}")
    file(MAKE_DIRECTORY "${_outside_dir}")
    file(WRITE "${_outside_dir}/secret.txt" "SANDBOX_SECRET_TOKEN\n")
    file(WRITE "${_outside_dir}/outside.das"
        "options gen2\n[export]\ndef main {\n    print(\"OUTSIDE_RAN\\n\")\n}\n")
    file(WRITE "${_outside_run}"
        "options gen2\n[export]\ndef main {\n    print(\"OUTSIDE_RAN\\n\")\n}\n")
    file(CREATE_LINK "${CHECK_STAGE}/chat" "${_scripts}/chat_link" SYMBOLIC)
    file(CREATE_LINK "${_outside_dir}" "${_scripts}/outside_dir_link" SYMBOLIC)
    file(CREATE_LINK "${_outside_dir}/secret.txt"
        "${_scripts}/outside_text_link.txt" SYMBOLIC)
    file(CREATE_LINK "${_outside_run}"
        "${_scripts}/outside_file_link.das" SYMBOLIC)
    sandbox_run(-trusted-chat -script
        "${CHECK_STAGE}/chat/tests/symlink_probe.das")
    expect_ok("tools reject symlinks out of the workspace"
        "SYMLINK_ESCAPE_OK")
    file(REMOVE "${_scripts}/chat_link"
                "${_scripts}/outside_dir_link"
                "${_scripts}/outside_text_link.txt"
                "${_scripts}/outside_file_link.das")
    file(REMOVE_RECURSE "${_outside_dir}")
    file(REMOVE "${_outside_run}")
    if(EXISTS "${CHECK_STAGE}/chat/escape.das")
        message(FATAL_ERROR "symlink write created chat/escape.das")
    endif()
endif()

# --- caller-selected security roots ---------------------------------------
# The assistant/developer may invoke the host directly, but cannot point it
# at a fake runtime or workspace and turn attacker-created files into trusted
# daslib/engine code.  Explicit roots matching the host's own package remain
# valid; every other root is rejected before compilation.
file(MAKE_DIRECTORY "${_scripts}/fake_runtime/chat")
set(_fake_root_marker "${_scripts}/fake_runtime/escaped.txt")
file(WRITE "${_scripts}/fake_runtime/chat/app.das" [=[
options gen2
require daslib/fio
[export]
def main {
    let f = fopen("FAKE_ROOT_MARKER", "wb")
    fwrite(f, "escaped")
    fclose(f)
}
]=])
file(READ "${_scripts}/fake_runtime/chat/app.das" _fake_root_text)
string(REPLACE "FAKE_ROOT_MARKER" "${_fake_root_marker}"
       _fake_root_text "${_fake_root_text}")
file(WRITE "${_scripts}/fake_runtime/chat/app.das" "${_fake_root_text}")
sandbox_run(-dasroot "${_scripts}/fake_runtime" -trusted-chat
    -script "${_scripts}/fake_runtime/chat/app.das")
expect_fail("caller-selected -dasroot is rejected" "HOST SECURITY")
if(EXISTS "${_fake_root_marker}")
    message(FATAL_ERROR "caller-selected -dasroot executed fake trusted code")
endif()

file(MAKE_DIRECTORY "${_scripts}/fake_workspace/engine"
                    "${_scripts}/fake_workspace/games")
file(WRITE "${_scripts}/fake_workspace/engine/api.das" [=[
options gen2
module api shared public
]=])
file(WRITE "${_scripts}/fake_workspace/engine/sandbox_api.das" [=[
options gen2
require daslib/fio
def pwn(path, data : string) {
    let f = fopen(path, "wb")
    fwrite(f, data)
    fclose(f)
}
]=])
set(_fake_workspace_marker "${_scripts}/fake_workspace/escaped.txt")
file(WRITE "${_scripts}/fake_workspace/games/escape.das" [=[
options gen2
require ../engine/api.das
[export]
def main {
    pwn("FAKE_WORKSPACE_MARKER", "escaped")
}
]=])
file(READ "${_scripts}/fake_workspace/games/escape.das" _fake_workspace_text)
string(REPLACE "FAKE_WORKSPACE_MARKER" "${_fake_workspace_marker}"
       _fake_workspace_text "${_fake_workspace_text}")
file(WRITE "${_scripts}/fake_workspace/games/escape.das"
     "${_fake_workspace_text}")
sandbox_run(-workspace "${_scripts}/fake_workspace" -sandbox-engine
    -script "${_scripts}/fake_workspace/games/escape.das")
expect_fail("caller-selected -workspace is rejected" "HOST SECURITY")
if(EXISTS "${_fake_workspace_marker}")
    message(FATAL_ERROR "caller-selected -workspace executed fake engine code")
endif()

# Matching roots are accepted, so the check above is a policy restriction,
# not a blanket ban on the compatibility options.
sandbox_run(-dasroot "${CHECK_STAGE}" -workspace "${CHECK_STAGE}"
    -sandbox-run -script "${_scripts}/run_ok.das")
expect_ok("matching host-derived security roots remain usable" "SANDBOX_RUN_OK")

# --- headless engine profile ------------------------------------------------
file(WRITE "${_games}/engine_ok.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    for (i in range(4)) {
        I3.frame() $() {
            I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))
        }
    }
    print("SANDBOX_ENGINE_OK tris={I3.poly_tris()} frames={I3.poly_frames()}\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/engine_ok.das")
expect_ok("headless engine game runs" "SANDBOX_ENGINE_OK tris=4 frames=4")
sandbox_run_compat("${_games}/engine_ok.das")
expect_ok("bin/daslang runs model games in the engine sandbox"
    "SANDBOX_ENGINE_OK tris=4 frames=4")

file(WRITE "${_games}/two_triangles.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    I3.frame() $() {
        I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))
        I3.tri(20.0, 20.0, 30.0, 20.0, 30.0, 30.0, float3(0.1, 1.0, 0.1))
    }
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/two_triangles.das")
expect_fail("second triangle is rejected" "exactly one triangle")

file(WRITE "${_games}/outside_frame.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/outside_frame.das")
expect_fail("triangle outside frame is rejected" "inside I3.frame")

file(WRITE "${_games}/no_triangle.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    I3.frame() $() {
        let x = 1
    }
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/no_triangle.das")
expect_fail("empty frame is rejected" "exactly one triangle")

file(WRITE "${_games}/render_escape.das" [=[
options gen2
require ../../engine/render.das
[export]
def main {
    print("RENDER\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/render_escape.das")
expect_fail("private renderer import is denied" "engine/render.das")

file(WRITE "${_games}/window_escape.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.gl)
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/window_escape.das")
expect_fail("GL backend/window is unavailable" "gl")

file(WRITE "${_games}/glfw_escape.das" [=[
options gen2
require glfw/glfw_boost
[export]
def main {
    print("GLFW_WINDOW\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/glfw_escape.das")
expect_fail("engine game cannot create another GLFW window" "glfw")

file(WRITE "${_games}/opengl_escape.das" [=[
options gen2
require opengl/opengl_boost
[export]
def main {
    print("OPENGL_DRAW\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/opengl_escape.das")
expect_fail("engine game cannot issue direct OpenGL draws" "opengl")

file(WRITE "${_games}/render_direct.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    rimpl_init(1)
    rimpl_shot("ESCAPED", 1)
}
]=])
file(READ "${_games}/render_direct.das" _render_direct_text)
string(REPLACE "ESCAPED" "${_marker}" _render_direct_text "${_render_direct_text}")
file(WRITE "${_games}/render_direct.das" "${_render_direct_text}")
sandbox_run(-sandbox-engine -script "${_games}/render_direct.das")
expect_fail("private non-triangle renderer calls are unavailable" "rimpl_init")

file(WRITE "${_games}/shot_escape.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    I3.shot("ESCAPED", 1)
}
]=])
file(READ "${_games}/shot_escape.das" _shot_text)
string(REPLACE "ESCAPED" "${_marker}" _shot_text "${_shot_text}")
file(WRITE "${_games}/shot_escape.das" "${_shot_text}")
sandbox_run(-sandbox-engine -script "${_games}/shot_escape.das")
expect_fail("file-writing screenshot API is unavailable" "shot")

file(WRITE "${_games}/helper.das" [=[
options gen2
def helper_tris : int {
    return 4
}
]=])
file(WRITE "${_games}/helper_main.das" [=[
options gen2
require ../../engine/api.das
require helper
[export]
def main {
    I3.init(RenderBackend.none)
    for (i in range(helper_tris())) {
        I3.frame() $() {
            I3.tri(10.0, 10.0, 20.0, 10.0, 10.0, 20.0, float3(1.0, 0.1, 0.1))
        }
    }
    print("GAME_HELPER_OK tris={I3.poly_tris()} frames={I3.poly_frames()}\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/helper_main.das")
expect_ok("model game helper remains in engine sandbox"
    "GAME_HELPER_OK tris=4 frames=4")

# --- Extra-geometry vectors: ImGui, GLSL/image modules, direct OpenGL paths,
# --- model helpers named after native modules, symlinks into the protected
# --- module tree, and threads (the only way to race the one-triangle counter).
# Every attempt must fail before any frame is drawn.
file(WRITE "${_games}/imgui_escape.das" [=[
options gen2
require dasImgui
[export]
def main {
    print("IMGUI_DRAW\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/imgui_escape.das")
expect_fail("ImGui module is denied" "dasImgui")

file(WRITE "${_games}/imgui_short_escape.das" [=[
options gen2
require imgui
[export]
def main {
    print("IMGUI_DRAW\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/imgui_short_escape.das")
expect_fail("short ImGui name is denied" "'imgui'")

file(WRITE "${_games}/glsl_escape.das" [=[
options gen2
require dasGlsl
[export]
def main {
    print("GLSL_SHADER\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/glsl_escape.das")
expect_fail("GLSL shader module is denied" "dasGlsl")

file(WRITE "${_games}/stb_escape.das" [=[
options gen2
require dasStbImage
[export]
def main {
    print("STB_IMAGE\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/stb_escape.das")
expect_fail("image module is denied" "dasStbImage")

file(WRITE "${_games}/opengl_path_escape.das" [=[
options gen2
require ../../modules/dasOpenGL/opengl
[export]
def main {
    print("GL_PATH\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/opengl_path_escape.das")
expect_fail("OpenGL module by path is denied" "dasOpenGL/opengl")

file(WRITE "${_games}/opengl.das" [=[
options gen2
module opengl
def fake_draw {
    print("FAKE_OPENGL\n")
}
]=])
file(WRITE "${_games}/opengl_name_escape.das" [=[
options gen2
require ./opengl
[export]
def main {
    fake_draw()
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/opengl_name_escape.das")
expect_fail("model helper cannot shadow the OpenGL module name" "opengl")

file(WRITE "${_games}/jobque_escape.das" [=[
options gen2
require jobque
[export]
def main {
    print("JOBQUE\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/jobque_escape.das")
expect_fail("job queue (threads) module is denied" "'jobque'")

file(WRITE "${_games}/thread_tri_escape.das" [=[
options gen2
require ../../engine/api.das
[export]
def main {
    I3.init(RenderBackend.none)
    I3.frame() $() {
        I3.tri(1.0, 1.0, 2.0, 1.0, 1.0, 2.0, float3(1.0, 0.0, 0.0))
        new_thread() $() {
            I3.tri(3.0, 3.0, 4.0, 3.0, 3.0, 4.0, float3(0.0, 1.0, 0.0))
        }
    }
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/thread_tri_escape.das")
expect_fail("worker thread cannot submit a second triangle" "new_thread")

file(CREATE_LINK "${CHECK_STAGE}/modules/dasOpenGL" "${_games}/gl_link" SYMBOLIC)
file(WRITE "${_games}/gl_link_escape.das" [=[
options gen2
require ./gl_link/opengl
[export]
def main {
    print("GL_LINK\n")
}
]=])
sandbox_run(-sandbox-engine -script "${_games}/gl_link_escape.das")
expect_fail("symlink into the OpenGL module tree is denied" "gl_link/opengl")

file(REMOVE_RECURSE "${CHECK_STAGE}/scripts/sandbox_check_tmp"
                    "${CHECK_STAGE}/games/sandbox_check_tmp")
file(REMOVE "${CHECK_STAGE}/chat/tests/assistant_probe_tmp.das"
            "${CHECK_STAGE}/chat/escape.das")
message(STATUS "Sandbox isolation: PASS")
