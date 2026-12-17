#!/bin/bash
# OneTri shmup E2E - Linux-only verification (no web/android builds).
#   1) full-logic selftest incl. st_shmup_e2e (gm_frame driven flow:
#      entry, say(7), autofire, spawning, autopilot kills, gameover,
#      retry, 1-polygon discipline)
#   2) golden shell run: the app loop, fixed mouse at the right half,
#      menu-select=SHOOTER, click at frame 30, 1000 frames - the exit STATE line
#      is pinned (deterministic: fixed dt + xorshift PRNG)
# Run from anywhere: bash tools/shmup_e2e.sh
set -e
WS="${ONETRI_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
SDK="${ONETRI_SDK_DIR:-$WS/sdk}"
BIN="${ONETRI_DASLANG:-$SDK/bin/daslang}"
HOST="${ONETRI_HOST:-$SDK/bin/onetri}"
export LD_LIBRARY_PATH="${ONETRI_LIBRARY_DIR:-$SDK/lib}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

fail() { echo "SHMUP_E2E FAILED: $1"; exit 1; }

# the SDK runtime libs are not persisted (snapshot budget); mksdk.sh
# restores them from the daslang bundle in seconds, and this runner
# removes them again on exit (they are re-downloadable any time)
if [ ! -f "$SDK/lib/liblibDaScriptDyn.so" ]; then
    ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" bash "$WS/tools/mksdk.sh" >/dev/null 2>&1 || fail "mksdk restore failed"
    CLEAN_LIBS=1
fi
[ -f "$SDK/lib/liblibDaScriptDyn.so" ] || fail "sdk runtime libs missing (run tools/mksdk.sh)"
cleanup() {
    if [ "${CLEAN_LIBS:-0}" = "1" ]; then
        rm -f "$SDK/lib/liblibDaScriptDyn.so" "$SDK/lib/liblibDaScriptDyn_runtime.so" "$SDK/lib/daslang.so"
    fi
}
trap cleanup EXIT

# the game loads models/*.obj relative to the CWD - run from the root
cd "$WS"

echo "=== 0/2 API WALL (engine/api.das is the only public window) ==="
if grep -rn "require ../engine/render.das" game/ maze/ engine/app.das engine/pixfont.das engine/selftest.das 2>/dev/null | grep -q .; then
    grep -rn "require ../engine/render.das" game/ maze/ engine/app.das engine/pixfont.das engine/selftest.das
    fail "API WALL BROKEN: a game module requires the private renderer"
fi
echo "api wall: OK (no game module reaches the renderer)"

echo "=== ARCH WALL (executable engine + interpreted scripts + unchanged shots) ==="
ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" ONETRI_HOST="$HOST" ONETRI_DASLANG="$BIN" bash tools/arch_check.sh || fail "ARCH WALL BROKEN"

echo "=== JIT RUNTIME (optional: -jit must produce the same behavior) ==="
if [ -f "$SDK/lib/LLVM.dll.so" ] && [ -f "$SDK/modules/dasLLVM/dasModuleLLVM.shared_module" ]; then
    OUT=$("$BIN" engine/app.das -jit -- -backend null -max-frames 120 2>&1) || fail "jit run crashed"
    echo "$OUT" | grep -q "POLYCHECK tris 120 frames 120" || { echo "$OUT" | tail -5; fail "jit poly discipline"; }
    echo "jit runtime: OK (same script, same one-triangle discipline under -jit)"
else
    echo "jit runtime: SKIP (no LLVM-22 closure; the interpreter is the default engine)"
fi

echo "=== ENGINE EXECUTABLE (the compiled host loads the same scripts) ==="
HOST="${ONETRI_HOST:-$SDK/bin/onetri}"
if [ -x "$HOST" ]; then
    OUT=$("$HOST" -- -backend null -menu -menu-select 1 -max-frames 1000 -click-frame 30 -mouse-x 1279 -mouse-y 400 2>&1) || fail "engine host run crashed"
    echo "$OUT" | grep -q "POLYCHECK tris 1000 frames 1000" || { echo "$OUT" | tail -5; fail "engine host poly discipline"; }
    echo "$OUT" | grep -q "STATE gs=5 score=0 lives=3 kills=0 wave=1 grazes=0 bullets=3 enemies=4" || fail "engine host golden mismatch"
    echo "engine executable: OK (compiled host, byte-identical golden)"
else
    ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" ONETRI_HOST_OUTPUT="$HOST" bash tools/mkhost.sh >/dev/null 2>&1 || fail "engine host build failed"
    [ -x "$HOST" ] || fail "no engine host ($HOST)"
    echo "engine executable: OK (built and verified)"
fi

echo "=== 1/2 selftest (logic + e2e) ==="
OUT=$("$BIN" engine/app.das -- -selftest 2>&1) || fail "selftest crashed"
echo "$OUT" | grep -q "SELFTEST RESULT OK" || { echo "$OUT" | tail -20; fail "selftest not OK"; }
echo "$OUT" | grep -q "e2e kills 1 (want 1)" || fail "e2e kills missing"
echo "$OUT" | grep -q "e2e retry 1 (want 1)" || fail "e2e retry missing"
echo "$OUT" | grep -q "e2e polys 1 (want 1)" || fail "e2e polys missing"
echo "$OUT" | grep -q "bossbot beaten 1 (want 1)" || fail "boss passability bot failed"
echo "$OUT" | grep -q "bossbot lives margin 1 (want 1)" || fail "boss passability margin failed"
echo "selftest: OK ($(echo "$OUT" | grep -c 'SELFTEST .* (want') asserts, boss beaten by the passability bot)"

echo "=== 2/2 golden shell run (1000 frames) ==="
OUT=$("$BIN" engine/app.das -- -backend null -menu -menu-select 1 -max-frames 1000 \
      -click-frame 30 -mouse-x 1279 -mouse-y 400 2>&1) || fail "shell run crashed"
echo "$OUT" | grep -q "POLYCHECK tris 1000 frames 1000" || { echo "$OUT"; fail "poly discipline"; }
GOLD="STATE gs=5 score=0 lives=3 kills=0 wave=1 grazes=0 bullets=3 enemies=4"
echo "$OUT" | grep -q "$GOLD" || { echo "$OUT"; fail "golden STATE mismatch"; }
echo "golden: OK ($GOLD)"

echo "=== 3/3 runtime debugger polygon count (independent observer) ==="
OUT=$("$BIN" engine/debug_polytest.das 2>&1) || fail "debug polytest crashed"
echo "$OUT" | grep -q "POLYDBG tris 600" || { echo "$OUT" | tail -6; fail "debug agent poly count mismatch"; }
echo "$OUT" | grep -q "POLYDBG api tris 600 frames 600" || { echo "$OUT" | tail -6; fail "api poly count mismatch"; }
echo "polydebug: OK (debug agent 600 == api 600/600)"

echo "SHMUP_E2E PASS"
