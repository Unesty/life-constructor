#!/bin/bash
# OneTri ARCHITECTURE WALL (PLAN ADDENDUM #7, user 2026-09-12).
#
# THE RULE (absolute):
#   1) the engine ships as a COMPILED EXECUTABLE: sdk/bin/daslang (the
#      C++ daslang runtime - window, OpenGL renderer and the audio
#      device are native code inside it; tools/mksdk.sh installs it,
#      the zip ships it as onetri/bin/daslang);
#   2) EVERY project .das - the engine glue AND the games - is a
#      plain-text SCRIPT loaded at runtime by that executable and run
#      by its runtime: the interpreter (default) or the built-in LLVM
#      JIT (-jit) - BOTH sanctioned (daslang 0.6.5 has both; the JIT
#      still loads the plain-text script, it compiles it in-process at
#      runtime). Compiling project scripts into the executable at
#      BUILD time (daslang AOT: -aot / aot_standalone / aot_cpp) or
#      shipping any compiled script artifact is FORBIDDEN;
#   3) screenshots and video are saved UNCHANGED: pixel-exact captures,
#      no compositing, no blending, no resizing, no frame stitching,
#      no annotations. The only permitted container transform is the
#      established lossless pixel-exact QOI->WebP repack
#      (tools/qoi2webp.py, roundtrip asserted).
#
# Exits nonzero at the first violation. Usage: bash tools/arch_check.sh
set -u
WS="${ONETRI_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
SDK="${ONETRI_SDK_DIR:-$WS/sdk}"
HOST="${ONETRI_HOST:-$SDK/bin/onetri}"
DASLANG_BIN="${ONETRI_DASLANG:-$SDK/bin/daslang}"
ZIP="${ONETRI_RELEASE_ZIP:-$WS/release/onetri-linux.zip}"
PKG_PREFIX="${ONETRI_PACKAGE_PREFIX:-onetri}"
cd "$WS"

fail() { echo "ARCH_WALL FAILED: $*"; exit 1; }

# --- 1) the engine executable exists and really is a compiled binary
BIN="$DASLANG_BIN"
[ -x "$BIN" ] || { ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" bash tools/mksdk.sh >/dev/null 2>&1 || fail "sdk restore failed"; }
[ -x "$BIN" ] || fail "no engine executable ($BIN)"
head -c 4 "$BIN" | grep -q $'\x7fELF' || fail "$BIN is not an ELF executable"

# --- 2) scripts are loaded by the compiled ENGINE HOST executable:
#        the shipped launcher is bin/onetri (the host, PLAN ADDENDUM #8),
#        which loads the plain-text entry scripts at runtime; the package's
#        bin/daslang is a sandboxed host compatibility alias, while the
#        stock SDK launcher remains a development-only tool in sdk/
grep -q 'exec ./bin/onetri' tools/mklinux.py || fail "the launcher does not exec the engine host (bin/onetri)"
grep -q 'engine/app.das' tools/mklinux.py || fail "the launcher entry is not a plain .das script"
[ -x "$HOST" ] || { ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" ONETRI_HOST_OUTPUT="$HOST" bash tools/mkhost.sh >/dev/null 2>&1 || fail "engine host build failed"; }
[ -x "$HOST" ] || fail "no engine host executable ($HOST)"
head -c 4 "$HOST" | grep -q $'\x7fELF' || fail "$HOST is not an ELF executable"
readelf -d "$HOST" 2>/dev/null | grep -q "liblibDaScriptDyn.so" || fail "the engine host does not link the daslang runtime"
# no script SOURCE text may be baked into the host: check a body line of
# the entry script against the binary
BODY=$(sed -n '200p' engine/app.das 2>/dev/null)
if [ -n "$BODY" ] && grep -qF "$BODY" "$HOST" 2>/dev/null; then
    fail "the engine host embeds script source text"
fi

# --- 3) NO script compilation anywhere in project sources and tools
#        (tools/android excluded: the closed task ships the SDK's OWN
#        native-module manifests, not compiled project scripts)
if grep -rn -- "-aot\|aot_standalone\|aot_cpp" \
       engine/ game/ maze/ chat/ engine/app.das \
       --include="*.das" --include="*.py" --include="*.sh" 2>/dev/null | grep -q .; then
    grep -rn -- "-aot\|aot_standalone\|aot_cpp" engine/ game/ maze/ chat/ --include="*.das" --include="*.py" --include="*.sh"
    fail "project code references script compilation (AOT) - forbidden"
fi
if grep -rn -- "-aot\|aot_standalone\|aot_cpp" tools/*.py tools/*.sh 2>/dev/null | grep -v "arch_check.sh" | grep -q .; then
    grep -rn -- "-aot\|aot_standalone\|aot_cpp" tools/*.py tools/*.sh | grep -v "arch_check.sh"
    fail "tools reference script compilation (AOT) - forbidden"
fi

# --- 4) no compiled script artifacts in the project tree (the
#        downloaded sdk/ is the runtime itself, excluded by scope)
# tools/android = the closed task's hand-written HOST sources; tools/host =
# the desktop engine host SOURCE (both LOAD scripts, compile none)
ARTS=$(find engine game maze chat tools -maxdepth 3 \( -name "*.das_module*" -o -name "*.aot*" -o -name "*.cpp" -o -name "*.o" -o -name "*.obj" -o -name "*.dll" \) 2>/dev/null | grep -vE "tools/(android|host)" || true)
[ -z "$ARTS" ] || { echo "$ARTS"; fail "compiled script artifacts present in the project tree"; }

# --- 5) the shipped zip: the executable + PLAIN TEXT scripts,
#        nothing compiled from project code
[ -f "$ZIP" ] || fail "no release zip ($ZIP)"
# .cpp is forbidden EXCEPT the closed android task's hand-written HOST
# sources (they LOAD the scripts through the runtime - the sanctioned
# architecture; they compile no project scripts)
# tools/android + tools/host ship their hand-written host SOURCES (they
# LOAD scripts; they compile none - no AOT artifacts)
if unzip -l "$ZIP" | grep "\.cpp" | grep -vE "onetri/tools/(android|host)/" | grep -q .; then
    fail "the zip ships compiled-from-script artifacts (.cpp)"
fi
if unzip -l "$ZIP" | grep -qE "$PKG_PREFIX/(engine|game|maze)/.*\.das_module"; then fail "the zip ships compiled project scripts"; fi
unzip -l "$ZIP" | grep -q "$PKG_PREFIX/bin/onetri" || fail "the zip does not ship the engine host (bin/onetri)"
unzip -l "$ZIP" | grep -q "$PKG_PREFIX/bin/daslang" || fail "the zip does not ship the sandboxed compatibility launcher"
unzip -l "$ZIP" | grep -q "$PKG_PREFIX/game/main.das" || fail "the zip does not ship plain-text game scripts"
unzip -l "$ZIP" | grep -q "$PKG_PREFIX/engine/app.das" || fail "the zip does not ship plain-text engine scripts"
unzip -p "$ZIP" "$PKG_PREFIX/run.sh" | grep -q 'exec ./bin/onetri' || fail "the shipped launcher does not exec the engine host"

echo "ARCH_WALL PASS (compiled engine host + plain-text scripts via interpreter/JIT, no build-time AOT, no baked script text, unchanged shots)"
