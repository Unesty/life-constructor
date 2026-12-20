#!/bin/bash
# Full Android build restore for OneTri (survives /var/tmp rotations).
#
# The build is split into resumable pieces: downloads and the daScript
# source/build tree live under ANDROID_BUILD_DIR, while the game and host
# sources are rebuilt every time. Re-running is therefore safe and cheap.
#
# Environment overrides (used by CI):
#   ONETRI_WS              repository checkout (default: script's repo)
#   ANDROID_BUILD_DIR      scratch/download/build directory
#                          (default /var/tmp/android)
#   ANDROID_NDK_DIR        Android NDK (default $ANDROID_BUILD_DIR/ndk)
#   ANDROID_BT_DIR         Android build-tools (default .../bt)
#   ANDROID_PLATFORM_JAR   android.jar for aapt2 (default .../android-33-ext5)
#   ANDROID_DAS_ROOT       patched daScript tree (default .../dascript)
#   ANDROID_APK_SRC        APK staging dir (default .../apk_src)
#   ANDROID_APK_OUTPUT     final APK (default $ONETRI_WS/release/...)
#   DASLANG_HOST           desktop daslang used for the optional smoke test
#   CI=true                do not try to create a swap file
set -e
WS="${ONETRI_WS:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
HERE="$WS/tools/android"
A="${ANDROID_BUILD_DIR:-/var/tmp/android}"
DAS="${ANDROID_DAS_ROOT:-$A/dascript}"
NDK="${ANDROID_NDK_DIR:-$A/ndk}"
BT="${ANDROID_BT_DIR:-$A/bt}"
PLAT="${ANDROID_PLATFORM_JAR:-$A/pf_dir/android-33-ext5/android.jar}"
APK_SRC="${ANDROID_APK_SRC:-$A/apk_src}"
ABI="${ANDROID_ABI:-arm64-v8a}"
export ONETRI_WS="$WS" ANDROID_BUILD_DIR="$A" ANDROID_DAS_ROOT="$DAS"
export ANDROID_NDK_DIR="$NDK" ANDROID_BT_DIR="$BT" ANDROID_PLATFORM_JAR="$PLAT"
export ANDROID_APK_SRC="$APK_SRC"
mkdir -p "$A/dl"

# ---- step1: build tools -------------------------------------------------
if [ "${CI:-}" != "true" ] && ! swapon --show 2>/dev/null | grep -q .; then
  # The local sandbox has little RAM; the daScript compile links better
  # with a swap cushion. Hosted CI runners already have enough memory.
  sudo rm -f /var/tmp/swapfile
  fallocate -l 4G /var/tmp/swapfile 2>/dev/null || dd if=/dev/zero of=/var/tmp/swapfile bs=1M count=4096 status=none
  chmod 600 /var/tmp/swapfile && mkswap /var/tmp/swapfile >/dev/null && sudo swapon /var/tmp/swapfile 2>/dev/null || true
fi
missing=""
for t in cmake ninja bison flex unzip curl zip; do
  command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
if [ -n "$missing" ] && command -v apt-get >/dev/null 2>&1; then
  echo "installing host tools:$missing"
  sudo apt-get update >/dev/null
  sudo apt-get install -y $missing >/dev/null
fi
echo "cmake: $(cmake --version | head -1), ninja: $(ninja --version)"

# ---- step2: downloads ---------------------------------------------------
# Only fetch SDK pieces that are not already present (CI supplies them
# through sdkmanager) and the pinned daScript source tarball.
dl() { [ -s "$A/dl/$2" ] || curl -fsSL -C - -o "$A/dl/$2" "$1"; }
jobs=""
if [ ! -d "$NDK" ]; then dl https://dl.google.com/android/repository/android-ndk-r26d-linux.zip ndk.zip & jobs=1; fi
if [ ! -d "$BT" ]; then dl https://dl.google.com/android/repository/build-tools_r34-linux.zip bt.zip & jobs=1; fi
if [ ! -f "$PLAT" ]; then dl https://dl.google.com/android/repository/platform-33-ext5_r01.zip pf.zip & jobs=1; fi
if [ ! -f "$DAS/CMakeLists.txt" ]; then dl https://codeload.github.com/GaijinEntertainment/daScript/tar.gz/refs/tags/v0.6.5 das.tar.gz & jobs=1; fi
[ -z "$jobs" ] || wait

# ---- step3: unpack ------------------------------------------------------
if [ ! -d "$NDK" ]; then
  unzip -q "$A/dl/ndk.zip" -d "$A" && mv "$A/android-ndk-r26d" "$NDK"
fi
if [ ! -d "$BT" ]; then
  mkdir -p "$A/bt_x"
  unzip -q "$A/dl/bt.zip" -d "$A/bt_x"
  mv "$A/bt_x"/* "$BT"
fi
if [ ! -f "$PLAT" ]; then
  unzip -q "$A/dl/pf.zip" -d "$(dirname "$(dirname "$PLAT")")"
fi
ls "$NDK" | head -2
ls "$BT" | head -3
ls "$(dirname "$PLAT")" | head -2

# ---- step4: daScript sources -------------------------------------------
if [ ! -f "$DAS/CMakeLists.txt" ]; then
  mkdir -p "$DAS"
  tar xzf "$A/dl/das.tar.gz" -C "$DAS" --strip-components=1
fi

# ---- step5: patches -----------------------------------------------------
python3 "$HERE/patch_dascript.py" "$DAS"
# dasLR1's CMake references the desktop daslang target (not built for android)
if [ -f "$DAS/modules/dasLR1/CMakeLists.txt" ]; then
  mv "$DAS/modules/dasLR1/CMakeLists.txt" "$DAS/modules/dasLR1/CMakeLists.txt.off"
fi

# ---- step6: configure the Android daScript libraries -------------------
DASBD="$DAS/build_android"
# ONETRI_GLES3_HOST must be defined while building daScript itself:
# get_platform_name() then folds to "emscripten", so opengl_boost's
# compile-time WEBGL_BUILD drops the desktop-only GL 4.5 DSA calls.
# Without it the APK compiles but fails on the device with
# "no matching function" for glTextureParameteri, glNamedBufferData,
# glCreateBuffers and friends.
cmake -S "$DAS" -B "$DASBD" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_FLAGS=-DONETRI_GLES3_HOST \
  -DCMAKE_CXX_FLAGS=-DONETRI_GLES3_HOST \
  -DDAS_GLFW_DISABLED=ON -DDAS_IMGUI_DISABLED=ON -DDAS_HV_DISABLED=ON \
  -DDAS_VULKAN_DISABLED=ON -DDAS_CUDA_DISABLED=ON -DDAS_MESHOPTIMIZER_DISABLED=ON \
  -DDAS_STBIMAGE_DISABLED=ON -DDAS_STDDLG_DISABLED=ON -DDAS_TERMINAL_DISABLED=ON \
  -DDAS_TREE_SITTER_DISABLED=ON -DDAS_TOOLS_DISABLED=ON -DDAS_AOT_EXAMPLES_DISABLED=ON \
  -DDAS_TUTORIAL_DISABLED=ON -DDAS_PUGIXML_DISABLED=ON \
  2>&1 | tail -3

# ---- step7: static core + audio module ---------------------------------
cmake --build "$DASBD" --target libDaScript libDasModuleAudio --parallel 2
ls -la "$DAS/lib/liblibDaScript.a" "$DAS/lib/liblibDasModuleAudio.a"

# ---- step8: the APK native library -------------------------------------
mkdir -p "$APK_SRC"
cp "$HERE/onetri_android.cpp" "$HERE/CMakeLists.txt" "$APK_SRC/"
cmake -S "$APK_SRC" -B "$APK_SRC/build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI="$ABI" -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release \
  -DDAS="$DAS" -DDASBD="$DASBD" -DNDK="$NDK"
cmake --build "$APK_SRC/build" --parallel 2
ls -la "$APK_SRC/build/libonetri.so"

# ---- step9: assets + APK ------------------------------------------------
python3 "$HERE/stage_assets.py"
# Host smoke test: optional because a fresh checkout has no staged SDK.
HOST_DASLANG="${DASLANG_HOST:-}"
if [ -z "$HOST_DASLANG" ] && [ -x "$WS/sdk/bin/daslang" ]; then
  HOST_DASLANG="$WS/sdk/bin/daslang"
fi
if [ -n "$HOST_DASLANG" ] && [ -x "$HOST_DASLANG" ]; then
  (cd "$APK_SRC/assets" && timeout 600 "$HOST_DASLANG" -project onetri.das_project -dasroot . \
     engine/app.das -- -backend null -max-frames 3 2>&1 | grep -E "ONETRI|POLYCHECK|error" | head -4)
else
  echo "host smoke skipped (no desktop daslang)"
fi
bash "$HERE/build_apk.sh" "$APK_SRC" "$APK_SRC" "$ABI"
echo MKANDROID_DONE
ls -la "${ANDROID_APK_OUTPUT:-$WS/release/onetri-android.apk}"
