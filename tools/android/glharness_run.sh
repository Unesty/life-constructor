#!/bin/bash
# GL harness: the REAL das game rendering on a host GLES stack (Xvfb +
# mesa llvmpipe, or any GLES via LD_LIBRARY_PATH). Same module set and
# host code as the APK. Verifies the GLES3 draw path visually - the
# emulator's SwiftShader readback is broken under TCG, so the pixel
# verdict comes from here.
set -e
A=/var/tmp/android
WS=/home/user/onetri
HERE=$WS/tools/android
BD=${BD:-$A/dascript/build_linux_gles}

mkdir -p $A/glharness
gcc -c -O2 -DMINFFT_SINGLE $A/dascript/modules/dasMinfft/minfft/minfft.c -o $A/glharness/minfft.o
cp $HERE/onetri_android.cpp $A/glharness/
cd $A/glharness
g++ -fno-rtti -std=gnu++17 -O2 -g -DMINFFT_SINGLE \
  -DONETRI_DESKTOP_HARNESS -DONETRI_GL_HARNESS -DONETRI_GLES3_HOST \
  -I $A/dascript/include -I $A/dascript/3rdparty/fmt/include \
  -I $A/dascript/3rdparty/uriparser/include \
  -I $A/dascript/modules/dasAudio/src \
  -I $A/dascript/modules/dasAudio/cipic-hrtf/include \
  -I $A/dascript/modules/dasAudio/cipic-hrtf/source \
  -I $A/dascript/modules/dasMinfft/minfft \
  -I $BD/_deps/miniaudio-src \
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
  $A/dascript/modules/dasAudio/src/dasAudio.cpp \
  minfft.o \
  -o glharness \
  -Wl,--start-group \
  '$A/dascript/lib/liblib'DaScript.a \
  '$A/dascript/lib/liblib'DaScript_runtime.a \
  '$A/dascript/lib/liblib'UriParser.a \
  '$A/dascript/lib/liblib'DasModuleAudio.a \
  -Wl,--end-group \
  -lEGL -lGLESv2 -lX11 -lpthread -ldl 2>&1 | grep -E "error|undefined" | head -20 || true
ls -la glharness

# run on the staged assets tree; NO -backend null => the gl loop runs
pkill -f "[X]vfb :99" 2>/dev/null || true
nohup Xvfb :99 -screen 0 1280x800x24 > /tmp/xvfb.log 2>&1 &
sleep 2
echo "=== GL harness run (380 frames) ==="
DISPLAY=:99 timeout 600 ./glharness /var/tmp/android/apk_src/assets 2>&1 | \
  grep -aE "GLH|ONETRI|backend|AO loaded|error|EXCEPTION|panic|finished" | head -30
echo "=== shots ==="
ls -la $WS/verify/glharness_*.ppm 2>/dev/null || echo "no shots"
