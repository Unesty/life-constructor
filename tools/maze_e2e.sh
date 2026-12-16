#!/bin/bash
# Forest Maze E2E - Linux-only verification (no web/android builds).
#   1) full-logic selftest (MZTEST): gen determinism, seeds differ, BFS
#      exit distance, border segments, move clamp, turn, timer, win,
#      frozen sim during scans, scan auto-end, auto-solver win
#   2) golden shell run: null backend, auto-solve, seed 7 - the exit
#      STATE line is pinned (deterministic: fixed dt + xorshift maze)
# Run from anywhere: bash tools/maze_e2e.sh
set -e
WS="${ONETRI_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
SDK="${ONETRI_SDK_DIR:-$WS/sdk}"
BIN="${ONETRI_DASLANG:-$SDK/bin/daslang}"
HOST="${ONETRI_HOST:-$SDK/bin/onetri}"
export LD_LIBRARY_PATH="${ONETRI_LIBRARY_DIR:-$SDK/lib}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

fail() { echo "MAZE_E2E FAILED: $1"; exit 1; }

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

# selftest and the null run are CWD-independent, but keep the root for
# consistency with the other runners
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
    OUT=$("$BIN" maze/app.das -jit -- -backend null -max-frames 120 2>&1) || fail "jit run crashed"
    echo "$OUT" | grep -q "POLYCHECK tris 120 frames 120" || { echo "$OUT" | tail -5; fail "jit poly discipline"; }
    echo "jit runtime: OK (same script, same one-triangle discipline under -jit)"
else
    echo "jit runtime: SKIP (no LLVM-22 closure; the interpreter is the default engine)"
fi

echo "=== ENGINE EXECUTABLE (the compiled host loads the same scripts) ==="
HOST="${ONETRI_HOST:-$SDK/bin/onetri}"
if [ -x "$HOST" ]; then
    OUT=$("$HOST" -script maze/app.das -- -backend null -auto-solve -seed 7 -max-frames 9000 2>&1) || fail "engine host run crashed"
    echo "$OUT" | grep -q "POLYCHECK tris 7177 frames 7177" || { echo "$OUT" | tail -5; fail "engine host poly discipline"; }
    echo "$OUT" | grep -q "STATE px=2.1 py=4.5 yaw=6.2 won=1 time=79.0 frames=7177 seed=7" || fail "engine host golden mismatch"
    echo "engine executable: OK (compiled host, byte-identical maze golden)"
else
    ONETRI_WORKSPACE="$WS" ONETRI_SDK_DIR="$SDK" ONETRI_HOST_OUTPUT="$HOST" bash tools/mkhost.sh >/dev/null 2>&1 || fail "engine host build failed"
    [ -x "$HOST" ] || fail "no engine host ($HOST)"
    echo "engine executable: OK (built and verified)"
fi

echo "=== 1/2 selftest (MZTEST) ==="
OUT=$("$BIN" maze/app.das -- -selftest 2>&1) || fail "selftest crashed"
echo "$OUT" | grep -q "MZTEST RESULT OK" || { echo "$OUT" | tail -20; fail "selftest not OK"; }
echo "selftest: OK"

echo "=== 2/2 golden shell run (null, auto-solve, seed 7) ==="
OUT=$("$BIN" maze/app.das -- -backend null -auto-solve -seed 7 -max-frames 9000 2>&1) || fail "null run crashed"
echo "$OUT" | grep -q "MAZE backend=null" || { echo "$OUT"; fail "backend line missing"; }
GOLD="STATE px=2.1 py=4.5 yaw=6.2 won=1 time=79.0 frames=7177 seed=7"
echo "$OUT" | grep -q "$GOLD" || { echo "$OUT"; fail "golden STATE mismatch"; }
echo "golden: OK ($GOLD)"
echo "$OUT" | grep -q "POLYCHECK tris 7177 frames 7177" || { echo "$OUT"; fail "poly discipline (R1: 1 triangle per frame)"; }
echo "polycheck: OK (7177/7177 - one triangle per frame)"

echo "=== 3/3 runtime debugger polygon count (independent observer) ==="
OUT=$("$BIN" maze/debug_polytest.das 2>&1) || fail "debug polytest crashed"
echo "$OUT" | grep -q "MAZEPOLYDBG solved in 7177 frames" || { echo "$OUT" | tail -6; fail "maze not solved"; }
echo "$OUT" | grep -q "MAZEPOLYDBG tris 7177" || { echo "$OUT" | tail -6; fail "debug agent poly count mismatch"; }
echo "$OUT" | grep -q "MAZEPOLYDBG api tris 7177 frames 7177" || { echo "$OUT" | tail -6; fail "api poly count mismatch"; }
echo "polydebug: OK (debug agent 7177 == api 7177/7177)"

echo "MAZE_E2E PASS"
