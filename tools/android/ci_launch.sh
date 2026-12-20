#!/bin/bash
# Launch the APK on a CI emulator and wait for the first rendered-frame
# marker. Fails fast on daScript compile errors or an Android crash.
set -u
APK="${1:?usage: ci_launch.sh <apk>}"
LOG="${GITHUB_WORKSPACE:-.}/android-launch-log.txt"
adb wait-for-device
adb install -r "$APK"
adb logcat -c
adb shell am start -n io.daslang.onetri/android.app.NativeActivity
ok=0
for i in $(seq 1 90); do
  log=$(adb logcat -d 2>/dev/null || true)
  if printf '%s' "$log" | grep -q 'ONETRI ready'; then
    ok=1
    break
  fi
  if printf '%s' "$log" | grep -qE 'error\[[0-9]+\]:|FATAL EXCEPTION|simulate failed|EXCEPTION:'; then
    break
  fi
  sleep 2
done
# Reaching "ONETRI ready" only proves initialization. The x86_64 emulator
# build also reads its own back buffer (ONETRI_DEBUG_PROBE); wait for a frame
# that actually contains non-black game pixels. This is the check that turns
# the former black-screen regression into a CI failure.
probe_line=""
nonblack=0
for i in $(seq 1 45); do
  log=$(adb logcat -d 2>/dev/null || true)
  probe_line=$(printf '%s\n' "$log" | grep -o 'probe frame=[0-9]* viewport=[^ ]* nonblack=[0-9]*/[0-9]* max=[0-9]* err=[^ ]*' | tail -1 || true)
  if [ -n "$probe_line" ]; then
    nonblack=$(printf '%s\n' "$probe_line" | sed -n 's/.*nonblack=\([0-9][0-9]*\)\/[0-9][0-9]*.*$/\1/p')
    [ -n "$nonblack" ] || nonblack=0
    [ "$nonblack" -ge 100 ] && break
  fi
  sleep 1
done
# Capture the composited screen as an additional human-inspectable artifact.
adb exec-out screencap -p > "${GITHUB_WORKSPACE:-.}/android-screen.png" 2>/dev/null || true
adb logcat -d > "$LOG" 2>/dev/null || true
printf '%s\n' "$log" | grep -E 'onetri|AndroidRuntime|FATAL' | tail -160 || true
printf 'PROBE %s\n' "$probe_line"
printf 'NONBLACK=%s\n' "$nonblack"

# A phone backgrounds the activity whenever the user leaves it. The
# NativeActivity window (and its EGLSurface) is destroyed at that point,
# so verify that returning to the app still produces a non-black frame.
resume_nonblack=0
resume_exercised=0
if [ "$ok" = 1 ] && [ "$nonblack" -ge 100 ]; then
  adb shell input keyevent KEYCODE_HOME
  sleep 3
  adb logcat -c
  adb shell am start -n io.daslang.onetri/android.app.NativeActivity
  resume_probe=""
  rlog=""
  for i in $(seq 1 60); do
    rlog=$(adb logcat -d 2>/dev/null || true)
    if printf '%s' "$rlog" | grep -q 'lifecycle TERM_WINDOW'; then
      resume_exercised=1
    fi
    resume_probe=$(printf '%s\n' "$rlog" | grep -o 'probe frame=[0-9]* viewport=[^ ]* nonblack=[0-9]*/[0-9]* max=[0-9]* err=[^ ]*' | tail -1 || true)
    if [ -n "$resume_probe" ]; then
      resume_nonblack=$(printf '%s\n' "$resume_probe" | sed -n 's/.*nonblack=\([0-9][0-9]*\)\/[0-9][0-9]*.*$/\1/p')
      [ -n "$resume_nonblack" ] || resume_nonblack=0
      [ "$resume_nonblack" -ge 100 ] && break
    fi
    sleep 1
  done
  printf '%s\n' "$rlog" | grep -E 'onetri|AndroidRuntime|FATAL' | tail -120 || true
  printf 'RESUME_PROBE %s\n' "$resume_probe"
  printf 'RESUME_EXERCISED=%s RESUME_NONBLACK=%s\n' "$resume_exercised" "$resume_nonblack"
  adb exec-out screencap -p > "${GITHUB_WORKSPACE:-.}/android-screen-resumed.png" 2>/dev/null || true
  printf '\n--- after background/resume ---\n' >> "$LOG"
  printf '%s\n' "$rlog" >> "$LOG"
fi
if [ "$ok" = 1 ] && [ "$nonblack" -ge 100 ] \
   && { [ "$resume_exercised" = 0 ] || [ "$resume_nonblack" -ge 100 ]; }; then
  if [ "$resume_exercised" = 0 ]; then
    echo ANDROID_RESUME_NOT_EXERCISED
  fi
  echo ANDROID_RENDER_OK
  exit 0
fi
echo ANDROID_LAUNCH_FAILED
exit 1
