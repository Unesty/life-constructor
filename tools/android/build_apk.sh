#!/bin/bash
# Assemble the OneTri Android APK (no gradle, no Java code: NativeActivity
# with android:hasCode=false).
#
# Inputs:
#   AndroidManifest.xml in this directory
#   ANDROID_APK_SRC (default /var/tmp/android/apk_src):
#       build/libonetri.so + assets/
#   Android build-tools/platform/NDK from mkandroid.sh's environment.
#
# Usage: build_apk.sh [nativelib_dir] [assets_dir] [abi_dir] [out_apk]
set -e
WS="${ONETRI_WS:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
HERE="$WS/tools/android"
A="${ANDROID_BUILD_DIR:-/var/tmp/android}"
BT="${ANDROID_BT_DIR:-$A/bt}"
PLAT="${ANDROID_PLATFORM_JAR:-$A/pf_dir/android-33-ext5/android.jar}"
NDK="${ANDROID_NDK_DIR:-$A/ndk}"
OUT="${ANDROID_APK_BUILD:-$A/apk_build}"
NSRC="${1:-${ANDROID_APK_SRC:-$A/apk_src}}"
ASRC="${2:-${ANDROID_APK_SRC:-$A/apk_src}}"
LIBABI="${3:-arm64-v8a}"
OUTAPK="${4:-${ANDROID_APK_OUTPUT:-$WS/release/onetri-android.apk}}"
KEYTOOL="${KEYTOOL:-}"
if [ -z "$KEYTOOL" ]; then
  KEYTOOL="$(command -v keytool || true)"
fi
if [ -z "$KEYTOOL" ] && [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/keytool" ]; then
  KEYTOOL="$JAVA_HOME/bin/keytool"
fi
if [ -z "$KEYTOOL" ]; then
  for cand in /usr/lib/jvm/*/bin/keytool; do
    if [ -x "$cand" ]; then KEYTOOL="$cand"; break; fi
  done
fi
[ -n "$KEYTOOL" ] || { echo "keytool not found (install a JDK)" >&2; exit 1; }
mkdir -p "$OUT" "$(dirname "$OUTAPK")"

# 1. APK assets = staged assets MINUS the desktop smoke-test helpers
#    (x86 .so files, the SDK glfw/stbimage copies, descriptors whose
#    register_dynamic_module rows have no artifact on the device)
rm -rf "$OUT/assets"
cp -r "$ASRC/assets" "$OUT/assets"
rm -rf "$OUT/assets/modules/glfw_sdk" "$OUT/assets/modules/dasStbImage"
rm -f "$OUT"/assets/modules/*/*.shared_module
rm -f "$OUT"/assets/modules/*/.das_module
# Host smoke-test artifacts must not leak into the APK: aapt2 silently
# drops dotfiles/dot-directories and some *.manifest files, which would
# leave dirlist.txt pointing at assets that are not in the package.
rm -rf "$OUT/assets/.cache"
find "$OUT/assets" -name '*.manifest' -delete

# 2. regenerate dirlist for the pruned tree
python3 - "$OUT/assets" <<'PY'
import os, sys
out = sys.argv[1]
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
"$BT/aapt2" link -I "$PLAT" --manifest "$HERE/AndroidManifest.xml" \
    -A "$OUT/assets" -o "$OUT/base.apk"

# 4. add the native library into the apk
cd "$OUT"
mkdir -p "lib/$LIBABI"
cp "$NSRC/build/libonetri.so" "lib/$LIBABI/"
"$BT/llvm-strip" "lib/$LIBABI/libonetri.so" 2>/dev/null || true
NDK_STRIP="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip"
if [ -x "$NDK_STRIP" ]; then
  "$NDK_STRIP" "lib/$LIBABI/libonetri.so"
fi
zip -q -9 base.apk "lib/$LIBABI/libonetri.so"

# 5. align + sign (debug keystore, generated on the fly)
"$BT/zipalign" -f 4 base.apk aligned.apk
# A committed debug key keeps local and CI APKs on one signature, so a
# newer build installs as an update instead of failing with
# INSTALL_FAILED_UPDATE_INCOMPATIBLE. It is a debug key, not a release key.
KS="${ANDROID_DEBUG_KEYSTORE:-$HERE/debug.keystore}"
if [ ! -f "$KS" ]; then
  "$KEYTOOL" -genkeypair -keystore "$KS" -alias androiddebugkey \
    -storepass android -keypass android -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US" >/dev/null 2>&1
fi
"$BT/apksigner" sign --ks "$KS" --ks-pass pass:android --key-pass pass:android \
  --out "$OUTAPK" aligned.apk
"$BT/apksigner" verify --print-certs "$OUTAPK" | head -3
ls -la "$OUTAPK"
echo APK_OK
