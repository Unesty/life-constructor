#!/bin/bash
# OneTri - build the ENGINE HOST executable (tools/host/onetri_host.cpp)
# against a daslang SDK/bundle's runtime shared libraries.
#
# The host is the compiled engine (PLAN ADDENDUM #8): it loads the plain-text
# scripts at runtime; nothing from the game tree is baked into the binary.
# All paths are overridable so this helper is usable outside the original VM:
#
#   ONETRI_WORKSPACE       source checkout       (default: script's parent)
#   ONETRI_SDK_DIR         runtime/content tree  (default: <workspace>/sdk)
#   ONETRI_DASLANG_SDK_DIR official SDK/bundle   (default: DASLANG_ROOT or
#                                                 /var/tmp/dsdk/daslang_bundle)
#   ONETRI_DASLANG_INCLUDE_DIR / ONETRI_DASLANG_LIBRARY_DIR
#   ONETRI_HOST_OUTPUT     output executable     (default: <sdk>/bin/onetri)
#   ONETRI_RUNTIME_LIBDIR  runtime lib dirname   (default: lib)
#   ONETRI_HOST_RPATH      ELF runpath           (default: $ORIGIN/../lib)
#   CXX                    C++ compiler          (default: c++)
#
# The CMake build (cmake -S . -B build) is the portable path; this script is
# kept for the existing VM regression stand and for quick manual rebuilds.
set -e
WS="${ONETRI_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
B="${ONETRI_DASLANG_SDK_DIR:-${DASLANG_ROOT:-/var/tmp/dsdk/daslang_bundle}}"
SDK="${ONETRI_SDK_DIR:-$WS/sdk}"
INC="${ONETRI_DASLANG_INCLUDE_DIR:-$B/include}"
LIB="${ONETRI_DASLANG_LIBRARY_DIR:-$SDK/lib}"
OUT="${ONETRI_HOST_OUTPUT:-$SDK/bin/onetri}"
RDIR="${ONETRI_RUNTIME_LIBDIR:-lib}"
RPATH="${ONETRI_HOST_RPATH:-\$ORIGIN/../$RDIR}"
CXX="${CXX:-c++}"

[ -d "$INC/daScript" ] || { echo "[mkhost] no daslang headers at $INC"; exit 1; }
command -v "$CXX" >/dev/null 2>&1 || { echo "[mkhost] no C++ compiler ($CXX)"; exit 1; }
[ -f "$LIB/liblibDaScriptDyn.so" ] || {
    echo "[mkhost] no runtime libs at $LIB (run tools/mksdk.sh or pass ONETRI_DASLANG_LIBRARY_DIR)"
    exit 1
}
EXTRA_INCLUDES=()
[ ! -d "$B/3rdparty/fmt/include" ] || EXTRA_INCLUDES+=("-I$B/3rdparty/fmt/include")
[ ! -d "$B/3rdparty/uriparser/include" ] || EXTRA_INCLUDES+=("-I$B/3rdparty/uriparser/include")
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT.tmp"
if ! "$CXX" -std=gnu++17 -O2 -g -fno-rtti \
    -I "$INC" \
    "${EXTRA_INCLUDES[@]}" \
    "$WS/tools/host/onetri_host.cpp" \
    -o "$OUT.tmp" \
    -L "$LIB" \
    -llibDaScriptDyn -llibDaScriptDyn_runtime \
    -lpthread -ldl \
    -Wl,-rpath,"$RPATH"; then
    rm -f "$OUT.tmp"
    echo "[mkhost] engine host build failed"
    exit 1
fi
mv "$OUT.tmp" "$OUT"
chmod 755 "$OUT"
echo "[mkhost] engine host built: $OUT"
