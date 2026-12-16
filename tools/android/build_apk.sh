#!/bin/bash
# Assemble the OneTri Android APK (no gradle, no Java code: NativeActivity
# with android:hasCode=false). Inputs:
#   tools/android/AndroidManifest.xml (this dir)
#   /var/tmp/android/apk_src/build/libonetri.so      (native lib)
#   /var/tmp/android/apk_src/assets/                  (staged das tree)
# Usage: build_apk.sh [nativelib_dir] [assets_dir] [abi_dir] [out_apk]
set -e
BT=/var/tmp/android/bt
PLAT=/var/tmp/android/pf_dir/android-33-ext5/android.jar
WS=/home/user/onetri
OUT=/var/tmp/android/apk_build
NSRC=${1:-/var/tmp/android/apk_src}
ASRC=${2:-/var/tmp/android/apk_src}
LIBABI=${3:-arm64-v8a}
OUTAPK=${4:-$WS/release/onetri-android.apk}
rm -rf "$OUT" && mkdir -p "$OUT"

# 1. APK assets = staged assets MINUS the desktop smoke-test helpers
#    (x86 .so files, the SDK glfw/stbimage copies, descriptors whose
#    register_dynamic_module rows have no artifact on the device)
rm -rf "$OUT/assets"
cp -r "$ASRC/assets" "$OUT/assets"
rm -rf "$OUT/assets/modules/glfw_sdk" "$OUT/assets/modules/dasStbImage"
rm -f "$OUT/assets/modules"/*/*.shared_module
rm -f "$OUT/assets/modules"/*/*.manifest
rm -f "$OUT/assets/modules"/*/.das_module

# 2. regenerate dirlist for the pruned tree
python3 - <<'PY'
import os
out = "/var/tmp/android/apk_build/assets"
paths = []
for root, _, files in os.walk(out):
    for f in sorted(files):
        rel = os.path.relpath(os.path.join(root, f), out)
        paths.append(rel.replace(os.sep, "/"))
paths.sort()
with open(os.path.join(out, "dirlist.txt"), "w") as f:
    f.write("\n".join(paths) + "\n")
print("dirlist:", len(paths), "files")
PY

# 3. manifest + assets -> base apk
"$BT/aapt2" link -I "$PLAT" --manifest "$WS/tools/android/AndroidManifest.xml" \
    -A "$OUT/assets" -o "$OUT/base.apk"

# 4. add the native library into the apk (uncompressed so it maps from resources)
cd "$OUT" && mkdir -p lib/$LIBABI
cp "$NSRC/build/libonetri.so" lib/$LIBABI/
"$BT/llvm-strip" lib/$LIBABI/libonetri.so 2>/dev/null || true
NDK_STRIP=/var/tmp/android/ndk/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip
$NDK_STRIP lib/$LIBABI/libonetri.so
zip -q -9 base.apk lib/$LIBABI/libonetri.so

# 5. align + sign (debug keystore, generated on the fly)
"$BT/zipalign" -f 4 base.apk aligned.apk
KS=/var/tmp/android/debug.keystore
if [ ! -f "$KS" ]; then
  /usr/lib/jvm/jdk-11/bin/keytool -genkeypair -keystore "$KS" -alias androiddebugkey \
    -storepass android -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
fi
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
  --out "$OUTAPK" aligned.apk
"$BT/apksigner" verify --print-certs "$OUTAPK" | head -3
ls -la "$OUTAPK"
echo APK_OK
