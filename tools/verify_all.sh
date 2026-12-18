#!/bin/bash
# OneTri one-command regression.
#
# Stages:
#   1. restore the daslang runtime (tools/mksdk.sh, idempotent)
#   2. engine self-test - deterministic assertion lines, "SELFTEST RESULT OK"
#   3. nine scripted screenshot drivers (tools/mkverify.py) + QOI->WebP
#   4. four trail composites (tools/trail.py)
#   5. full game on the GL backend under Xvfb: POLYCHECK tris==frames
#   6. verify/ folder audit: WebP files only, expected names present
#   7. release package: MANIFEST.txt + release/onetri-desktop.zip,
#      unpacked and hash-checked (tools/mkrelease.py)
#
# Exits nonzero at the first failed stage. Usage: bash tools/verify_all.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export ROOT
cd "$ROOT"

die() { echo "VERIFY_ALL FAILED: $*"; exit 1; }
stage() { echo "== [$*]"; }

SHOTS="title catch win gameover theater theater2 shmup shmup2 shmup3"
TRAILS="title arc wire trails"

# 1. runtime ------------------------------------------------------------
stage "1/8 runtime restore (tools/mksdk.sh)"
bash tools/mksdk.sh > /var/tmp/mksdk.log 2>&1 \
    || die "mksdk.sh failed - see /var/tmp/mksdk.log"
"$ROOT/sdk/bin/daslang" -version > /dev/null 2>&1 \
    || die "sdk/bin/daslang is not executable"
echo "   daslang runtime ready"

# 2. self-test ----------------------------------------------------------
stage "2/8 engine + maze + chat self-tests"
OUT=$("$ROOT/sdk/bin/daslang" "$ROOT/engine/app.das" -- -selftest 2>&1)
printf '%s\n' "$OUT" | grep -q "SELFTEST RESULT OK" \
    || { printf '%s\n' "$OUT" | tail -20; die "self-test result is not OK"; }
N=$(printf '%s\n' "$OUT" | grep -c " (want ")
[ "$N" -ge 1 ] || die "no assertion lines"
echo "   engine: $N assertions, RESULT OK"
OUT=$("$ROOT/sdk/bin/daslang" "$ROOT/maze/app.das" -- -selftest 2>&1)
printf '%s\n' "$OUT" | grep -q "MZTEST RESULT OK" \
    || { printf '%s\n' "$OUT" | tail -20; die "maze self-test result is not OK"; }
echo "   maze: RESULT OK"
OUT=$("$ROOT/sdk/bin/daslang" "$ROOT/chat/app.das" -- -selftest 2>&1)
printf '%s\n' "$OUT" | grep -q "CHAT SELFTEST RESULT OK" \
    || { printf '%s\n' "$OUT" | tail -20; die "chat self-test result is not OK"; }
echo "   chat: RESULT OK"

# 3. screenshot drivers -------------------------------------------------
stage "3/8 screenshot drivers (tools/mkverify.py)"
python3 tools/mkverify.py > /var/tmp/mkverify.log 2>&1 \
    || { tail -20 /var/tmp/mkverify.log; die "mkverify.py reported errors"; }
grep -c POLYCHECK /var/tmp/mkverify.log | grep -q "^9$" \
    || die "expected 9 POLYCHECK lines in mkverify output"
for n in $SHOTS; do
    q="verify/__shot_${n}.qoi"
    [ -f "$q" ] || die "driver $n did not produce $q"
    python3 tools/qoi2webp.py "$q" "verify/shot_${n}.webp" \
        || die "QOI->WebP conversion failed for $n"
done
rm -f verify/__verify_*.das
echo "   9 drivers, 9 lossless WebP"

# 4. trail composites ---------------------------------------------------
stage "4/8 trail composites (tools/trail.py)"
python3 tools/trail.py > /var/tmp/trail.log 2>&1 \
    || { tail -20 /var/tmp/trail.log; die "trail.py reported errors"; }
for n in $TRAILS; do
    [ -f "verify/trail_${n}.webp" ] || die "missing verify/trail_${n}.webp"
done
echo "   4 composites written"

# 5. GL full game under Xvfb --------------------------------------------
stage "5/8 full game, GL backend under Xvfb"
GLLOG=/var/tmp/onetri_gl.log
xvfb-run -a -s "-screen 0 1280x800x24" \
    "$ROOT/sdk/bin/daslang" "$ROOT/engine/app.das" -- \
    -backend gl -max-frames 60 -click-frame 20,40 -mouse-x 300 -mouse-y 400 \
    > "$GLLOG" 2>&1
grep -q "POLYCHECK tris 60 frames 60" "$GLLOG" \
    || { tail -20 "$GLLOG"; die "GL run: POLYCHECK tris==frames violated"; }
echo "   POLYCHECK tris 60 frames 60, one triangle per frame"

# 6. verify/ audit ------------------------------------------------------
stage "6/8 verify/ folder audit"
for n in $SHOTS; do
    [ -f "verify/shot_${n}.webp" ] || die "missing verify/shot_${n}.webp"
done
LEFT=$(ls verify | grep -v '\.webp$' || true)
[ -z "$LEFT" ] || { echo "$LEFT"; die "verify/ contains non-WebP leftovers"; }
COUNT=$(ls verify/*.webp | wc -l)
echo "   verify/ holds $COUNT WebP files, no leftovers"

# 7. release package ----------------------------------------------------
stage "7/8 release package (tools/mkrelease.py)"
python3 tools/mkrelease.py > /var/tmp/mkrelease.log 2>&1 \
    || { tail -20 /var/tmp/mkrelease.log; die "mkrelease.py failed"; }
grep -q "RELEASE OK" /var/tmp/mkrelease.log \
    || { tail -20 /var/tmp/mkrelease.log; die "release hash-check failed"; }
echo "   release/onetri-desktop.zip packed and hash-checked"

# 8. web - the same sources inside the daslang wasm runtime --------------
stage "8/8 web runtime (tools/mkweb.py + tools/webverify.js)"
python3 tools/mkweb.py > /var/tmp/mkweb.log 2>&1 \
    || { tail -20 /var/tmp/mkweb.log; die "mkweb.py failed"; }
NODE=/var/tmp/node-v24.10.0-linux-x64/bin/node
[ -x "$NODE" ] || die "node 24 missing - mksdk.sh should have installed it"
"$NODE" tools/webverify.js selftest || die "web selftest failed"
"$NODE" tools/webverify.js smoke || die "web smoke failed"
WEB_QOI_OUT=verify/__web_title.qoi "$NODE" tools/webverify.js shot_title \
    || die "web title shot failed"
python3 tools/qoi2webp.py verify/__web_title.qoi verify/web_shot_title.webp \
    || die "web QOI->WebP failed"
rm -f verify/__web_title.qoi
python3 - <<'EOF' || die "web/desktop screenshot parity broken"
from PIL import Image, ImageChops
a = Image.open("verify/shot_title.webp").convert("RGBA")
b = Image.open("verify/web_shot_title.webp").convert("RGBA")
assert a.size == b.size, ("size differs", a.size, b.size)
assert ImageChops.difference(a, b).getbbox() is None, "pixels differ"
print("   web title shot is pixel-identical to the desktop shot")
EOF
echo "   web: wasm selftest + smoke PASS; title shot rendered on llvmpipe GL"

# 8b. real browser (headless chromium) when available
if command -v chromium > /dev/null 2>&1; then
    python3 tools/webrun_chrome.py selftest || die "browser selftest failed"
    python3 tools/webrun_chrome.py playshot || die "browser playshot failed"
else
    echo "   chromium not installed - browser E2E skipped (apt install chromium)"
fi

echo "VERIFY_ALL OK (9/9 stages)"

# ---- stage 9: single-file document ----
echo "== stage 9: single-file document =="
python3 "$ROOT/tools/mksingle.py" || { echo "VERIFY_ALL FAIL (stage 9 mksingle)"; exit 1; }
python3 - <<'PY' || { echo "VERIFY_ALL FAIL (stage 9 static)"; exit 1; }
import os, sys, re
p = os.path.join(os.environ["ROOT"], "release", "onetri.html")
s = open(p, encoding="utf-8").read()
size = len(s.encode("utf-8"))
ok = True
def check(name, cond):
    global ok
    print(("  OK  " if cond else "  FAIL") + " " + name)
    ok = ok and cond
check("size in range (15..25 MB)", 15e6 < size < 25e6)
check("wasm embedded (gzip base64 payload)", "H4sI" in s)
check("sources embedded (engine entry)", '"engine/app.das"' in s)
check("sounds embedded", '"sounds/voice_theater.mp3"' in s)
check("module cache embedded", "module_cache" in s)
check("audio worklet served from blob", 'p === "daslang_static.js" ? glueBlob : p' in s)
check("no service worker registration", "serviceWorker" not in s)
check("no coi companion", "coi-serviceworker" not in s)
check("jspi suspend at swapBuffers", "WebAssembly.Suspending" in s and "WebAssembly.promising(wasmExports" in s)
check("web audio bridge", '"BUFEND"' in s and "aoHandle" in s)
check("no pthread worker pool", "pthreadPoolSize=0;" in s)
check("non-shared wasm memory", "shared:false" in s and "shared:true" not in s)
check("no SharedArrayBuffer threading probe",
      "_emscripten_has_threading_support=()=>false" in s)
check("async error hook", "unhandledrejection" in s)
check("buttons enabled after prewarm", "bTest.disabled = false" in s)
check("phase telemetry", "__phase" in s)
check("no external subresource", not re.search(r'(?:src|href)="https?://', s))
import re as _re, subprocess as _sp, tempfile as _tf
import os as _os
_n = os.environ.get("NODE", "/var/tmp/node-v24.10.0-linux-x64/bin/node")
if _os.path.exists(_n):
    for _i, _b in enumerate(_re.findall(r"<script>(.*?)</script>", s, _re.S)):
        _f = _tf.NamedTemporaryFile("w", suffix=".js", delete=False); _f.write(_b); _f.close()
        _r = _sp.run([_n, "--check", _f.name], capture_output=True, text=True)
        _os.unlink(_f.name)
        check("script block %d parses" % _i, _r.returncode == 0)
else:
    print("  skip script syntax (no node)")
sys.exit(0 if ok else 1)
PY
if command -v chromium >/dev/null 2>&1; then
  # 9a. isolated origin (the E2E harness asserts the zero-request property)
  E2E_SERVE_DIR="$ROOT/release" E2E_DOC=onetri.html E2E_PATH=/onetri.html \
    python3 "$ROOT/tools/webrun_chrome.py" selftest > /tmp/single_e2e.out 2>&1 \
    && grep -q "WEB E2E selftest: OK" /tmp/single_e2e.out \
    && echo "single-file plain-host selftest OK (zero requests)" \
    || { echo "VERIFY_ALL FAIL (stage 9 single-file plain-host selftest)"; tail -4 /tmp/single_e2e.out; exit 1; }

  # 9b. plain file://, no query string: the real user path - open, wait
  # for the prewarm to enable the buttons, click self-test, assert 366
  rm -f /tmp/file_chrome.err /tmp/file_ws.txt
  chromium --headless=new --no-sandbox --disable-dev-shm-usage \
    --allow-file-access-from-files --remote-debugging-port=9227 \
    "file://$ROOT/release/onetri.html" 2>/tmp/file_chrome.err &
  FPID=$!
  sleep 4
  WS=$(grep -o "ws://[^ ]*" /tmp/file_chrome.err | head -1)
  if [ -n "$WS" ] && "$NODE" "$ROOT/tools/filemode.mjs" "$WS" | tee /tmp/filemode.out | grep -q "FILEMODE selftest OK: true"; then
    grep -q "FILEMODE asserts: 366" /tmp/filemode.out && echo "single-file file:// selftest OK (366 assertions)"
  else
    echo "VERIFY_ALL FAIL (stage 9 file:// selftest)"; kill $FPID 2>/dev/null; exit 1
  fi
  kill $FPID 2>/dev/null

  # 9c. plain file:// with SharedArrayBuffer disabled: the FULL game runs
  # (JSPI paces the loop; audio goes over the web bridge)
  rm -f /tmp/file_play_chrome.err /var/tmp/onetri_file_play.png
  chromium --headless=new --no-sandbox --disable-dev-shm-usage \
    --enable-unsafe-swiftshader --use-gl=angle --use-angle=swiftshader \
    --disable-features=SharedArrayBuffer --allow-file-access-from-files \
    --remote-debugging-port=9228 \
    "file://$ROOT/release/onetri.html?auto=play" 2>/tmp/file_play_chrome.err &
  FPID=$!
  sleep 4
  WS=$(grep -o "ws://[^ ]*" /tmp/file_play_chrome.err | head -1)
  if [ -n "$WS" ] && "$NODE" "$ROOT/tools/fileplay.mjs" "$WS" | tee /tmp/fileplay.out | grep -q "FILEPLAY OK"; then
    grep -q "FILEPLAY poly=true audio=13 banner=none" /tmp/fileplay.out || { echo "VERIFY_ALL FAIL (stage 9 file:// play asserts)"; exit 1; }
    python3 - <<'PY' || { echo "VERIFY_ALL FAIL (stage 9 file:// play webp)"; exit 1; }
import os
from PIL import Image
im = Image.open("/var/tmp/onetri_file_play.png").convert("RGB")
assert im.size == (1280, 800)
dst = os.path.join(os.environ["ROOT"], "verify", "single_file_play.webp")
im.save(dst, format="WEBP", lossless=True)
os.remove("/var/tmp/onetri_file_play.png")
print("   file:// play shot: verify/single_file_play.webp (%d bytes)" % os.path.getsize(dst))
PY
  else
    echo "VERIFY_ALL FAIL (stage 9 file:// full play)"; kill $FPID 2>/dev/null; exit 1
  fi
  kill $FPID 2>/dev/null
else
  echo "chromium not present - single-file browser checks skipped"
fi
