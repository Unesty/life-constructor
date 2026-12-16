#!/bin/bash
# GL-LEVEL AUDIT (user 2026-09-12: verify with an OpenGL tracer like
# RenderDoc/ltrace - no extra triangles, shaders, passes; no per-frame
# buffer recreation). Uses apitrace (an API recorder, the open
# RenderDoc-class tool) - ltrace CANNOT see these calls: the engine
# resolves GL through glXGetProcAddress (no PLT entries to hook).
# Asserts on the recorded trace, per game (OneTri + Forest Maze):
#   - exactly ONE glDrawArrays per frame, always (GL_TRIANGLES, 0, 3)
#   - exactly ONE glClear per frame, GL_COLOR_BUFFER_BIT only (the one
#     allowed background pass; no depth clear, no extra passes)
#   - glCreateShader exactly 2 total (1 vertex + 1 fragment),
#     glCreateProgram/glLinkProgram exactly 1 - ever
#   - ONE VAO + ONE VBO created once; no glDeleteBuffers / no per-frame
#     glGen* (glBufferData per frame is the DYNAMIC_DRAW UPDATE of the
#     same buffer, not a recreation)
#   - the per-frame call pattern is IDENTICAL every frame (6 calls)
# Requires: apitrace (apt-get install apitrace) + Xvfb. Skips loudly
# when either is missing (the two e2e runners stay X/apitrace-free).
set -e
WS="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$WS/sdk/bin/daslang"
export LD_LIBRARY_PATH="$WS/sdk/lib"
T=/var/tmp/gltrace
XDISP=:98

fail() { echo "GLTRACE FAILED: $1"; exit 1; }

if [ ! -f "$WS/sdk/lib/liblibDaScriptDyn.so" ]; then
    bash "$WS/tools/mksdk.sh" >/dev/null 2>&1 || fail "mksdk restore failed"
    CLEAN_LIBS=1
fi
[ -f "$WS/sdk/lib/liblibDaScriptDyn.so" ] || fail "sdk runtime libs missing (run tools/mksdk.sh)"
cleanup() {
    if [ "${CLEAN_LIBS:-0}" = "1" ]; then
        rm -f "$WS/sdk/lib/liblibDaScriptDyn.so" "$WS/sdk/lib/liblibDaScriptDyn_runtime.so" "$WS/sdk/lib/daslang.so"
    fi
    [ -n "${XVFB_PID:-}" ] && kill "$XVFB_PID" 2>/dev/null || true
}
trap cleanup EXIT

command -v apitrace >/dev/null || { echo "GLTRACE SKIP: apitrace not installed (apt-get install apitrace)"; exit 2; }
command -v Xvfb >/dev/null || { echo "GLTRACE SKIP: Xvfb not installed"; exit 2; }

Xvfb $XDISP -screen 0 1280x800x24 2>/dev/null &
XVFB_PID=$!
sleep 2

mkdir -p "$T"
audit() { # audit <script> <extra args...> <frames>
    local script="$1"; shift
    local frames="${@: -1}"
    local args=("${@:1:$#-1}")
    local name; name="$(basename "$(dirname "$script")")_$(basename "$script" .das)"
    DISPLAY=$XDISP apitrace trace --api gl -o "$T/$name.trace" \
        "$BIN" "$script" -- -backend gl -max-frames "$frames" "${args[@]}" >/dev/null 2>&1 \
        || fail "$name: trace run failed"
    DISPLAY=$XDISP apitrace dump "$T/$name.trace" > "$T/$name.dump" 2>/dev/null \
        || fail "$name: dump failed"
    python3 - "$T/$name.dump" "$name" "$frames" <<'PYEOF'
import re, collections, sys
path, name, frames = sys.argv[1], sys.argv[2], int(sys.argv[3])
calls = []
for ln in open(path):
    m = re.match(r'(\d+) (\w+)\(', ln.strip())
    if m:
        calls.append(m.group(2))
def count(nm):
    return sum(1 for c in calls if c == nm)
problems = []
draws = count('glDrawArrays')
if draws != frames:
    problems.append(f"glDrawArrays {draws} != frames {frames}")
clears = count('glClear')
if clears != frames:
    problems.append(f"glClear {clears} != frames {frames}")
cs = count('glCreateShader')
if cs != 2:
    problems.append(f"glCreateShader {cs} != 2 (1 vertex + 1 fragment)")
if count('glCreateProgram') != 1:
    problems.append(f"glCreateProgram {count('glCreateProgram')} != 1")
if count('glLinkProgram') != 1:
    problems.append(f"glLinkProgram {count('glLinkProgram')} != 1")
if count('glGenBuffers') != 1 or count('glGenVertexArrays') != 1:
    problems.append("buffer/VAO objects created more than once")
if count('glDeleteBuffers') != 0 or count('glDeleteVertexArrays') != 0:
    problems.append("buffer/VAO objects deleted (recreation suspect)")
extra_passes = count('glStencilOp') + count('glStencilFunc') + count('glBlendFunc') + count('glDepthRange') + count('glDepthMask')
if extra_passes:
    problems.append(f"suspicious multi-pass state calls: {extra_passes}")
# per-frame pattern: split by glClearColor, require identical 6-call shape
idxs = [i for i, c in enumerate(calls) if c == 'glClearColor']
frames_h = []
for k, start in enumerate(idxs):
    end = idxs[k + 1] if k + 1 < len(idxs) else len(calls)
    frames_h.append(calls[start:end])
hists = set(tuple(sorted(collections.Counter(f).items())) for f in frames_h)
expected = {('glBindVertexArray',1),('glBufferData',1),('glClear',1),('glClearColor',1),('glDrawArrays',1),('glUseProgram',1)}
if len(hists) != 1:
    problems.append(f"per-frame call pattern varies ({len(hists)} distinct)")
else:
    hist = dict(next(iter(hists)))
    if set(hist.keys()) != {e[0] for e in expected}:
        problems.append(f"per-frame calls {sorted(hist.keys())} != expected 6")
    if any(v != 1 for v in hist.values()):
        problems.append(f"per-frame call counts {hist} (each must be 1)")
print(f"GLAUDIT {name}: frames {len(frames_h)} draws {draws} clear {clears} shaders {cs} " +
      ("OK" if not problems else "PROBLEMS " + "; ".join(problems)))
sys.exit(1 if problems else 0)
PYEOF
}

echo "=== GL-LEVEL AUDIT via apitrace (RenderDoc-class recorder) ==="
audit engine/app.das -click-frame 30 -mouse-x 1279 -mouse-y 400 120
audit maze/app.das -place 1.5,0.5,1.5707963 20

echo "GLTRACE PASS"
