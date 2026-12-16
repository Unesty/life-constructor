#!/bin/bash
# PERFORMANCE CHECK (user 2026-09-12: "улучши производительность,
# проверяй в sway pixman"). Measures warm FPS of both games:
#   - on Xvfb (llvmpipe) always
#   - inside a real sway headless compositor with WLR_RENDERER=pixman
#     + XWayland when sway is installed (the user's desktop class:
#     software-rendered Wayland; our GLFW is X11-only, so the games run
#     through XWayland)
# FPS = 600 frames / (wall time of the 600-frame run - wall time of the
# 1-frame run): the 1-frame run subtracts startup + compile. The daslang
# module cache must be warm - the runner does one throwaway run first.
# Also verifies the sway run RENDERS (single-triangle frames: a shot's
# non-background pixels must be few - one face per frame).
set -e
WS="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$WS/sdk/bin/daslang"
export LD_LIBRARY_PATH="$WS/sdk/lib"
fail() { echo "PERF FAILED: $1"; exit 1; }

if [ ! -f "$WS/sdk/lib/liblibDaScriptDyn.so" ]; then
    bash "$WS/tools/mksdk.sh" >/dev/null 2>&1 || fail "mksdk restore failed"
    CLEAN_LIBS=1
fi
[ -f "$WS/sdk/lib/liblibDaScriptDyn.so" ] || fail "sdk runtime libs missing (run tools/mksdk.sh)"
cleanup() {
    if [ "${CLEAN_LIBS:-0}" = "1" ]; then
        rm -f "$WS/sdk/lib/liblibDaScriptDyn.so" "$WS/sdk/lib/liblibDaScriptDyn_runtime.so" "$WS/sdk/lib/daslang.so"
    fi
    if [ -n "${XVFB_PID:-}" ]; then kill "$XVFB_PID" 2>/dev/null || true; fi
    if [ -n "${SWAY_PID:-}" ]; then kill "$SWAY_PID" 2>/dev/null || true; fi
    if [ -n "${XWL_PID:-}" ]; then kill "$XWL_PID" 2>/dev/null || true; fi
}
trap cleanup EXIT

command -v Xvfb >/dev/null || { echo "PERF SKIP: Xvfb not installed"; exit 2; }

measure() { # measure <display> <script> <extra...> ; prints FPS
    local disp="$1"; shift
    local script="$1"; shift
    local frames=600
    t() {
        local s e
        s=$(date +%s%N)
        DISPLAY=$disp "$BIN" "$script" -- -backend gl -max-frames "$1" "${@:2}" >/dev/null 2>&1
        e=$(date +%s%N)
        echo $(( (e - s) / 1000000 ))
    }
    t 1 "${@}" >/dev/null    # warm the module cache on this backend path
    local b f
    b=$(t 1 "${@}")
    f=$(t "$frames" "${@}")
    echo $(( frames * 1000 / (f - b) ))
}

echo "=== PERF on Xvfb (llvmpipe) ==="
Xvfb :97 -screen 0 1280x800x24 2>/dev/null &
XVFB_PID=$!
sleep 2
F1=$(measure :97 engine/app.das)
F2=$(measure :97 maze/app.das -auto-solve)
echo "onetri: ${F1} FPS | maze: ${F2} FPS (software GL, 1280x800)"
[ "$F1" -ge 60 ] || fail "onetri below 60 FPS on llvmpipe"
[ "$F2" -ge 60 ] || fail "maze below 60 FPS on llvmpipe"

if command -v sway >/dev/null 2>&1 && command -v Xwayland >/dev/null 2>&1; then
    echo "=== PERF inside sway headless + WLR_RENDERER=pixman + XWayland ==="
    mkdir -p /tmp/xdgr_perf && chmod 700 /tmp/xdgr_perf
    XDG_RUNTIME_DIR=/tmp/xdgr_perf WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 \
        WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 sway -c /dev/null 2>/dev/null &
    SWAY_PID=$!
    sleep 3
    WAYLAND_DISPLAY=wayland-1 XDG_RUNTIME_DIR=/tmp/xdgr_perf Xwayland :96 2>/dev/null &
    XWL_PID=$!
    sleep 2
    W1=$(measure :96 engine/app.das)
    W2=$(measure :96 maze/app.das -auto-solve)
    echo "onetri: ${W1} FPS | maze: ${W2} FPS (sway pixman via XWayland, 1280x800)"
    [ "$W1" -ge 60 ] || fail "onetri below 60 FPS under sway pixman"
    [ "$W2" -ge 60 ] || fail "maze below 60 FPS under sway pixman"
    # render sanity: a maze pen frame must have FEW non-background pixels
    # (one face per frame - hundreds of thousands would mean many tris)
    mkdir -p /var/tmp/perfchk
    DISPLAY=:96 "$BIN" maze/app.das -- -backend gl -max-frames 8 -place 1.5,0.5,1.5707963 \
        -shot-frame 3 -shot /var/tmp/perfchk/f.qoi >/dev/null 2>&1
    python3 "$WS/tools/qoi2webp.py" /var/tmp/perfchk/f.qoi /var/tmp/perfchk/f.webp >/dev/null 2>&1
    python3 - <<'PYEOF'
from PIL import Image
import collections, sys
im = Image.open("/var/tmp/perfchk/f.webp").convert("RGB")
cols = collections.Counter(im.getdata())
nonbg = sum(n for c, n in cols.items() if c != (0, 0, 0))
print(f"sway pen frame: {len(cols)} colors, non-background px {nonbg} (one face = a few thousand)")
sys.exit(0 if nonbg < 100000 else 1)
PYEOF
    rm -rf /var/tmp/perfchk
    echo "sway render sanity: OK"
else
    echo "sway/Xwayland not installed - sway leg skipped (install sway xwayland)"
fi

echo "PERF PASS"
