#!/bin/bash
# OneTri runtime TTS e2e (PLAN ADDENDUM #5).
#
#   1) real piper synthesis of a FRESH line through the game's own path
#      (-say TEXT: tts_say_text -> piper -> cache wav -> ao_load ->
#      voice stack -> ticked to the end), headless, no device;
#   2) replay of the SAME line - the disk cache makes it instant, the
#      synthesizer must NOT run again, decoded frame count must match;
#   3) graceful degradation: with piper missing the game prints one
#      clean line, reports TTS STATE unavailable and exits 0;
#   4) no generated wav is left in the workspace.
#
# Piper/model are NOT shipped (they would balloon the zip): pass their
# paths via TTS_BIN/TTS_MODEL or defaults under ~/.cache/piper are used.
# Exits nonzero at the first failure. Usage: bash tools/tts_e2e.sh
set -u
WS="$(cd "$(dirname "$0")/.." && pwd)"
cd "$WS"
export LD_LIBRARY_PATH="$WS/sdk/lib"
BIN="$WS/sdk/bin/daslang"
TTS_BIN="${TTS_BIN:-$HOME/.cache/piper/piper}"
TTS_MODEL="${TTS_MODEL:-$HOME/.cache/piper/voices/en_US-ryan-high.onnx}"

fail() { echo "TTS_E2E FAILED: $*"; rm -rf sounds/tts_cache; exit 1; }

# the daslang runtime .so libraries are re-fetchable in seconds (tools/mksdk.sh)
[ -x "$BIN" ] || { bash tools/mksdk.sh >/dev/null 2>&1 || fail "sdk restore failed"; }
[ -x "$BIN" ] || fail "no $BIN (run bash tools/mksdk.sh)"
[ -x "$TTS_BIN" ] && [ -f "$TTS_MODEL" ] || fail "piper not found (set TTS_BIN/TTS_MODEL; see PLAN ADDENDUM #5)"

rm -rf sounds/tts_cache
TEXT="The runtime text to speech line for the end to end test."

echo "=== 1/3 real piper synthesis of a fresh line ==="
OUT=$("$BIN" engine/app.das -- -say "$TEXT" --tts-bin "$TTS_BIN" --tts-model "$TTS_MODEL" 2>&1) || fail "run1 crashed"
echo "$OUT" | grep -q "TTS synthesizing tts_" || fail "run1 did not synthesize"
echo "$OUT" | grep -q "AO loaded tts_" || fail "run1 did not decode the wav"
F1=$(echo "$OUT" | grep -o "TTS STATE done frames=[0-9]*" | grep -o "[0-9]*$")
[ -n "$F1" ] && [ "$F1" -gt 0 ] || fail "run1 voice stack did not play the line"
echo "synthesis OK ($F1 frames of speech through the voice stack)"

echo "=== 2/3 replay: instant from the disk cache ==="
OUT=$("$BIN" engine/app.das -- -say "$TEXT" --tts-bin "$TTS_BIN" --tts-model "$TTS_MODEL" 2>&1) || fail "run2 crashed"
echo "$OUT" | grep -q "TTS synthesizing" && fail "run2 re-synthesized a cached line"
echo "$OUT" | grep -q "TTS cached tts_" || fail "run2 did not report the cache hit"
F2=$(echo "$OUT" | grep -o "TTS STATE done frames=[0-9]*" | grep -o "[0-9]*$")
[ -n "$F2" ] && [ "$F1" = "$F2" ] || fail "run2 frame count mismatch ($F1 vs $F2)"
echo "cache OK (same line, $F2 frames, zero synthesis)"

echo "=== 3/3 graceful degradation without piper ==="
OUT=$("$BIN" engine/app.das -- -say "Nobody can hear this." --tts-bin /nonexistent/piper --tts-model "$TTS_MODEL" 2>&1) || fail "run3 crashed"
echo "$OUT" | grep -q "TTS runtime unavailable" || fail "run3 did not explain the missing piper"
echo "$OUT" | grep -q "TTS STATE unavailable" || fail "run3 did not report unavailable"
echo "degradation OK (clean line, exit 0, game keeps running)"

rm -rf sounds/tts_cache
echo "TTS_E2E PASS"
