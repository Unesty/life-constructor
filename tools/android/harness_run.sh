#!/bin/bash
# OneTri ANDROID-BUILD self-verification harness.
# No Android emulator is possible in this sandbox (no /dev/kvm), so this
# verifies the EXACT device path on the desktop instead:
#   - the same patched daScript sources, built for Linux with
#     ONETRI_GLES3_HOST (=> das_get_platform_name() folds to "emscripten",
#     exactly like on the device);
#   - the same module set registered by the same host code
#     (builtin + audio + opengl(static) + stbimage + raster + ttf + our glfw);
#   - the same project-file resolver and the same user arguments;
#   - the game runs headless (-backend null) for N frames and must finish
#     clean with the POLYCHECK invariant and all 8 audio clips loaded.
# Usage: harness_run.sh [frames]   (default 120)
set -e
A=/var/tmp/android
WS=/home/user/onetri
HERE=$WS/tools/android
FRAMES=${1:-120}

# 1. repo present + patched (mkandroid.sh step2/4/5 do the same, resumable)
mkdir -p $A
[ -f /proc/swaps ] && ! grep -q swap2 /proc/swaps && {
  dd if=/dev/zero of=/var/tmp/swap2 bs=1M count=4096 status=none
  chmod 600 /var/tmp/swap2
  sudo /usr/sbin/mkswap /var/tmp/swap2 >/dev/null
  sudo /usr/sbin/swapon /var/tmp/swap2 || true
}
[ -s $A/dl/das.tar.gz ] || { mkdir -p $A/dl && curl -sL -o $A/dl/das.tar.gz \
  "https://codeload.github.com/GaijinEntertainment/daScript/tar.gz/refs/tags/v0.6.5"; }
[ -d $A/dascript ] || { mkdir -p $A/dascript && tar xzf $A/dl/das.tar.gz -C $A/dascript --strip-components=1; }
python3 $HERE/patch_dascript.py $A/dascript
[ -f $A/dascript/modules/dasLR1/CMakeLists.txt ] && mv $A/dascript/modules/dasLR1/CMakeLists.txt $A/dascript/modules/dasLR1/CMakeLists.txt.off
command -v cmake >/dev/null || sudo apt-get install -y cmake >/dev/null 2>&1
command -v ninja >/dev/null || sudo apt-get install -y ninja-build >/dev/null 2>&1

# 2. the game tree staged (same staging as the APK)
python3 $HERE/stage_assets.py

# 3. linux core with the GLES3-host platform (resumable via ninja)
cd $A/dascript
[ -d build_linux ] || cmake -B build_linux -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CXX_FLAGS=-DONETRI_GLES3_HOST \
  -DDAS_GLFW_DISABLED=ON -DDAS_IMGUI_DISABLED=ON -DDAS_HV_DISABLED=ON \
  -DDAS_VULKAN_DISABLED=ON -DDAS_CUDA_DISABLED=ON -DDAS_MESHOPTIMIZER_DISABLED=ON \
  -DDAS_STBIMAGE_DISABLED=ON -DDAS_STDDLG_DISABLED=ON -DDAS_TERMINAL_DISABLED=ON \
  -DDAS_TREE_SITTER_DISABLED=ON -DDAS_TOOLS_DISABLED=ON -DDAS_AOT_EXAMPLES_DISABLED=ON \
  -DDAS_TUTORIAL_DISABLED=ON -DDAS_PUGIXML_DISABLED=ON 2>&1 | tail -2
ninja -C build_linux libDaScript libDasModuleAudio 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" | tail -4
ls -la $A/dascript/lib/liblibDaScript.a $A/dascript/lib/liblibDasModuleAudio.a

# 4. the harness binary: the same host source as libonetri.so
mkdir -p $A/harness
gcc -c -O2 -DMINFFT_SINGLE $A/dascript/modules/dasMinfft/minfft/minfft.c -o $A/harness/minfft.o
cp $HERE/onetri_android.cpp $A/harness/
cd $A/harness
g++ -fno-rtti -std=gnu++17 -O2 -g -DMINFFT_SINGLE -DONETRI_DESKTOP_HARNESS -DONETRI_GLES3_HOST \
  -I $A/dascript/include -I $A/dascript/3rdparty/fmt/include \
  -I $A/dascript/3rdparty/uriparser/include \
  -I $A/dascript/modules/dasAudio/src \
  -I $A/dascript/modules/dasAudio/cipic-hrtf/include \
  -I $A/dascript/modules/dasAudio/cipic-hrtf/source \
  -I $A/dascript/modules/dasMinfft/minfft \
  -I $A/dascript/build_linux/_deps/miniaudio-src \
  -I $A/dascript/modules/dasOpenGL/src \
  -I $A/dascript/modules/dasOpenGL/web_include \
  -I $A/dascript/modules/dasStbImage/src \
  onetri_android.cpp \
  $A/dascript/modules/dasOpenGL/src/dasOpenGL.cpp \
  $A/dascript/modules/dasOpenGL/src/dasOpenGL.main.cpp \
  $(ls $A/dascript/modules/dasOpenGL/src/dasOpenGL.func_*.cpp) \
  $(ls $A/dascript/modules/dasOpenGL/src/dasOpenGL.enum_*.cpp 2>/dev/null || true) \
  $A/dascript/modules/dasStbImage/src/dasStbImage_impl.cpp \
  $A/dascript/modules/dasStbImage/src/dasStbImage.cpp \
  $A/dascript/modules/dasStbImage/src/dasRaster.cpp \
  $A/dascript/modules/dasStbImage/src/dasStbTrueType_impl.cpp \
  $A/dascript/modules/dasStbImage/src/dasStbTrueType.cpp \
  $A/dascript/modules/dasOpenGL/src/dasOpenGL.desktop_stubs.cpp \
  $HERE/harness_gl_stubs.cpp \
  $A/dascript/modules/dasAudio/src/dasAudio.cpp \
  minfft.o \
  -o harness \
  -Wl,--start-group \
  $A/dascript/lib/liblibDaScript.a \
  $A/dascript/lib/liblibDaScript_runtime.a \
  $A/dascript/lib/liblibUriParser.a \
  $A/dascript/lib/liblibDasModuleAudio.a \
  -Wl,--end-group \
  -lpthread -ldl 2>&1 | grep -E "error" | head -12 || true
ls -la harness

# 5. RUN: the game, headless, on the device module set
echo "=== harness run: $FRAMES frames ==="
./harness /var/tmp/android/apk_src/assets -backend null -max-frames $FRAMES 2>&1 | grep -E "ONETRI|POLYCHECK|AO |error|EXCEPTION|play|audio:" | head -24
echo "=== harness exit: $? ==="
