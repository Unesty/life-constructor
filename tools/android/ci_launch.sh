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
# Capture the composited screen too: reaching "ONETRI ready" proves the
# renderer initialized, not that pixels made it to the display.
sleep 3
adb exec-out screencap -p > "${GITHUB_WORKSPACE:-.}/android-screen.png" 2>/dev/null || true
adb logcat -d > "$LOG" 2>/dev/null || true
printf '%s\n' "$log" | grep -E 'onetri|AndroidRuntime|FATAL' | tail -120 || true
if [ "$ok" = 1 ]; then
  echo ANDROID_LAUNCH_OK
  exit 0
fi
echo ANDROID_LAUNCH_FAILED
exit 1
