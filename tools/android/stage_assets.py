#!/usr/bin/env python3
# Stage the Android APK asset tree for OneTri:
#   <staging>/daslib/*.das                  - the interpreter-side daslib (repo)
#   <staging>/modules/dasOpenGL/{.das_module,opengl,glsl} - das sources
#   <staging>/modules/dasGlsl/{.das_module,glsl}
#   <staging>/modules/dasAudio/{.das_module,audio}
#   <staging>/modules/glfw/glfw_boost.das   - the UNMODIFIED glfw_boost.das
#   <staging>/engine game models sounds     - the game tree (workspace copy)
#   <staging>/onetri.das_project            - the module resolver
# Plus dirlist.txt (every asset path, for the one-level AAssetDir walk).
# The desktop-host smoke test additionally gets the SDK shared modules
# (glfw_sdk/, dasStbImage/, *.shared_module) - build_apk.sh prunes them.
import os, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
WS   = os.environ.get("ONETRI_WS") or os.path.abspath(os.path.join(HERE, "..", ".."))
A    = os.environ.get("ANDROID_BUILD_DIR", "/var/tmp/android")
REPO = os.environ.get("ANDROID_DAS_ROOT", os.path.join(A, "dascript"))
OUT  = os.environ.get("ANDROID_APK_ASSETS") or os.path.join(
    os.environ.get("ANDROID_APK_SRC", os.path.join(A, "apk_src")), "assets")

def copy(src, dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst)

def copy_dir(src, dst, exts=(".das",)):
    n = 0
    for root, _, files in os.walk(src):
        for f in sorted(files):
            if exts and not f.endswith(exts):
                continue
            rel = os.path.relpath(os.path.join(root, f), src)
            copy(os.path.join(root, f), os.path.join(dst, rel))
            n += 1
    return n

if os.path.isdir(OUT):
    shutil.rmtree(OUT)
os.makedirs(OUT)

total = 0
# 1. daslib: the whole interpreted standard library
total += copy_dir(os.path.join(REPO, "daslib"), os.path.join(OUT, "daslib"), (".das",))

# 2. module das sources the program requires
md = os.path.join(REPO, "modules", "dasOpenGL")
copy(os.path.join(md, ".das_module"), os.path.join(OUT, "modules", "dasOpenGL", ".das_module"))
total += 1
total += copy_dir(os.path.join(md, "opengl"), os.path.join(OUT, "modules", "dasOpenGL", "opengl"))
total += copy_dir(os.path.join(md, "glsl"), os.path.join(OUT, "modules", "dasOpenGL", "glsl"))
md = os.path.join(REPO, "modules", "dasGlsl")
copy(os.path.join(md, ".das_module"), os.path.join(OUT, "modules", "dasGlsl", ".das_module"))
total += 1
total += copy_dir(os.path.join(md, "glsl"), os.path.join(OUT, "modules", "dasGlsl", "glsl"))
md = os.path.join(REPO, "modules", "dasAudio")
copy(os.path.join(md, ".das_module"), os.path.join(OUT, "modules", "dasAudio", ".das_module"))
total += 1
total += copy_dir(os.path.join(md, "audio"), os.path.join(OUT, "modules", "dasAudio", "audio"))

# 3. glfw_boost.das, unmodified from the repo
os.makedirs(os.path.join(OUT, "modules", "glfw"), exist_ok=True)
copy(os.path.join(REPO, "modules", "dasGlfw", "dasglfw", "glfw_boost.das"),
     os.path.join(OUT, "modules", "glfw", "glfw_boost.das"))
total += 1

# 3b. the resolver project file (module_get) - the require graph
copy(os.path.join(HERE, "onetri.das_project"), os.path.join(OUT, "onetri.das_project"))
total += 1

# 3c. user-facing editing instructions. The Android host extracts the
# tree to app-specific external storage, which is writable over USB/MTP or
# adb without root; this file explains the workflow next to the sources.
copy(os.path.join(HERE, "EDIT_DASCRIPT.txt"), os.path.join(OUT, "EDIT_DASCRIPT.txt"))
total += 1

# 4. the game tree
for d in ("engine", "game", "maze", "models", "sounds"):
    total += copy_dir(os.path.join(WS, d), os.path.join(OUT, d), None)

# 5. desktop-host smoke support (REMOVED before the APK is assembled):
#    the SDK shared modules let the desktop daslang satisfy the native
#    requires during the host smoke test - they are x86 binaries here.
SDKM = os.path.join(WS, "sdk", "modules")
if os.path.isdir(SDKM):
    for mod, fn in (("dasAudio", "dasModuleAudio.shared_module"),
                    ("dasOpenGL", "dasModuleOpenGL.shared_module")):
        copy(os.path.join(SDKM, mod, fn), os.path.join(OUT, "modules", mod, fn))
        total += 1
    shutil.copytree(os.path.join(SDKM, "dasGlfw"), os.path.join(OUT, "modules", "glfw_sdk"))
    total += sum(len(f) for _, _, f in os.walk(os.path.join(OUT, "modules", "glfw_sdk")))
    shutil.copytree(os.path.join(SDKM, "dasStbImage"), os.path.join(OUT, "modules", "dasStbImage"))
    total += sum(len(f) for _, _, f in os.walk(os.path.join(OUT, "modules", "dasStbImage")))
else:
    print("desktop smoke modules skipped (no staged SDK)")

# sanity: the game's require graph must resolve inside this tree
must = [
    "onetri.das_project",
    "EDIT_DASCRIPT.txt",
    "daslib/clargs.das", "daslib/fio.das", "daslib/strings_boost.das",
    "daslib/strings_convert.das", "daslib/safe_addr.das", "daslib/rtti.das",
    "daslib/base64.das", "daslib/jobque_boost.das",
    "modules/glfw/glfw_boost.das",
    "modules/dasOpenGL/opengl/opengl_boost.das",
    "modules/dasOpenGL/glsl/glsl_opengl.das",
    "modules/dasGlsl/glsl/glsl_internal.das",
    "modules/dasAudio/audio/audio_boost.das",
    "engine/app.das", "engine/render.das", "engine/sound.das",
    "game/main.das", "maze/maze_sim.das", "maze/maze_render.das",
    "sounds/voice_shoot.wav",
]
missing = [m for m in must if not os.path.exists(os.path.join(OUT, m))]
assert not missing, "missing assets: %s" % missing

# dirlist for the one-level AAssetDir walk
paths = []
for root, _, files in os.walk(OUT):
    for f in sorted(files):
        rel = os.path.relpath(os.path.join(root, f), OUT)
        paths.append(rel.replace(os.sep, "/"))
paths.sort()
with open(os.path.join(OUT, "dirlist.txt"), "w") as f:
    f.write("\n".join(paths) + "\n")

print("staged %d files + dirlist (%d listed)" % (total + 1, len(paths)))
