#!/bin/bash
# Full Android build restore for OneTri (survives /var/tmp rotations).
# Stages with markers under /var/tmp/android/ - each step is skipped when
# its marker exists, so re-running after a rotation resumes where it can.
#   step1  swap + cmake/ninja
#   step2  downloads: NDK r26d, build-tools r34, platform-33-ext5
#   step3  unpack NDK + build-tools + platform
#   step4  fetch daScript v0.6.5 source tarball
#   step5  patch dascript (android crash handler, dasLR1 off)
#   step6  cmake configure (NDK toolchain, arm64-v8a, api 26)
#   step7  ninja libDaScript libDasModuleAudio   (the long one)
#   step8  cmake configure + build libonetri.so
#   step9  stage assets + assemble the APK
set -e
A=/var/tmp/android
WS=/home/user/onetri
HERE=$WS/tools/android
mkdir -p $A

step() { [ -f "$A/$1.done" ] && { echo "skip $1"; return 1; }; return 0; }
done_() { touch "$A/$1.done"; }

# ---- step1: swap + build tools
if step step1; then
  if ! swapon --show 2>/dev/null | grep -q .; then
    sudo rm -f /var/tmp/swapfile; fallocate -l 4G /var/tmp/swapfile 2>/dev/null || dd if=/dev/zero of=/var/tmp/swapfile bs=1M count=4096 status=none
    chmod 600 /var/tmp/swapfile && mkswap /var/tmp/swapfile >/dev/null && sudo swapon /var/tmp/swapfile 2>/dev/null || true
  fi
  command -v cmake >/dev/null || sudo apt-get install -y cmake >/dev/null 2>&1
  command -v ninja >/dev/null || sudo apt-get install -y ninja-build >/dev/null 2>&1
  command -v bison >/dev/null || sudo apt-get install -y bison flex >/dev/null 2>&1
  done_ step1
fi
echo "cmake: $(cmake --version | head -1), ninja: $(ninja --version)"

# ---- step2: downloads (resumable)
mkdir -p $A/dl
dl() { [ -s "$A/dl/$2" ] || curl -L -C - -o "$A/dl/$2" "$1"; }
if step step2; then
  dl https://dl.google.com/android/repository/android-ndk-r26d-linux.zip ndk.zip &
  dl https://dl.google.com/android/repository/build-tools_r34-linux.zip bt.zip &
  dl https://dl.google.com/android/repository/platform-33-ext5_r01.zip pf.zip &
  dl https://codeload.github.com/GaijinEntertainment/daScript/tar.gz/refs/tags/v0.6.5 das.tar.gz &
  wait
  ls -la $A/dl
  done_ step2
fi

# ---- step3: unpack
if step step3; then
  [ -d $A/ndk ] || { unzip -q $A/dl/ndk.zip -d $A && mv $A/android-ndk-r26d $A/ndk; }
  [ -d $A/bt ] || { mkdir -p $A/bt_x && unzip -q $A/dl/bt.zip -d $A/bt_x && mv $A/bt_x/* $A/bt; }
  [ -d $A/pf_dir ] || { unzip -q $A/dl/pf.zip -d $A/pf_dir; }
  done_ step3
fi
ls $A/ndk | head -2; ls $A/bt | head -3; ls $A/pf_dir | head -2

# ---- step4: daScript sources
if step step4; then
  [ -d $A/dascript ] || { mkdir -p $A/dascript && tar xzf $A/dl/das.tar.gz -C $A/dascript --strip-components=1; }
  done_ step4
fi

# ---- step5: patches
if step step5; then
  cd $A/dascript
  python3 "$HERE/patch_dascript.py" "$A/dascript"
  # dasLR1's CMake references the desktop daslang target (not built for android)
  [ -f modules/dasLR1/CMakeLists.txt ] && mv modules/dasLR1/CMakeLists.txt modules/dasLR1/CMakeLists.txt.off
  done_ step5
fi

# ---- step6: cmake configure
if step step6; then
  cd $A/dascript
  cmake -B build_android -G Ninja \
   -DCMAKE_TOOLCHAIN_FILE=$A/ndk/build/cmake/android.toolchain.cmake \
   -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release \
   -DDAS_GLFW_DISABLED=ON -DDAS_IMGUI_DISABLED=ON -DDAS_HV_DISABLED=ON \
   -DDAS_VULKAN_DISABLED=ON -DDAS_CUDA_DISABLED=ON -DDAS_MESHOPTIMIZER_DISABLED=ON \
   -DDAS_STBIMAGE_DISABLED=ON -DDAS_STDDLG_DISABLED=ON -DDAS_TERMINAL_DISABLED=ON \
   -DDAS_TREE_SITTER_DISABLED=ON -DDAS_TOOLS_DISABLED=ON -DDAS_AOT_EXAMPLES_DISABLED=ON \
   -DDAS_TUTORIAL_DISABLED=ON -DDAS_PUGIXML_DISABLED=ON \
   2>&1 | tail -3
  done_ step6
fi

# ---- step7: the long build (static core + audio module)
if step step7; then
  cd $A/dascript/build_android
  ninja libDaScript libDasModuleAudio 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" | tail -6
  ls -la $A/dascript/lib/liblibDaScript.a $A/dascript/lib/liblibDasModuleAudio.a
  done_ step7
fi

# ---- step8: the APK native library
if step step8; then
  cp $HERE/onetri_android.cpp $HERE/CMakeLists.txt $A/apk_src/ 2>/dev/null || {
    mkdir -p $A/apk_src; cp $HERE/onetri_android.cpp $HERE/CMakeLists.txt $A/apk_src/; }
  cd $A/apk_src
  cmake -B build -G Ninja \
   -DCMAKE_TOOLCHAIN_FILE=$A/ndk/build/cmake/android.toolchain.cmake \
   -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-26 -DCMAKE_BUILD_TYPE=Release \
   >/dev/null 2>&1
  cmake --build build 2>&1 | grep -E "error|FAILED" | head -10 || true
  ls -la build/libonetri.so
  done_ step8
fi

# ---- step9: assets + apk
if step step9; then
  mkdir -p $A/apk_src
  python3 $HERE/stage_assets.py
  # host smoke test (desktop SDK daslang, staged tree, project resolver)
  SM=$A/apk_src/assets
  (cd $SM && timeout 600 $WS/sdk/bin/daslang -project onetri.das_project -dasroot . \
     engine/app.das -- -backend null -max-frames 3 2>&1 | grep -E "ONETRI|POLYCHECK|error" | head -4)
  bash $HERE/build_apk.sh
  done_ step9
fi

echo MKANDROID_DONE
ls -la $WS/release/onetri-android.apk 2>/dev/null
