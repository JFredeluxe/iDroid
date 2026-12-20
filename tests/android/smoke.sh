#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# The app on a stock emulator with Developer options off: a fresh install opens the setup guide,
# asks for nothing a user would need a computer for, and lives through its permissions being
# granted and taken away. adb only drives the test. iOS itself is not started.
#   tests/android/smoke.sh APK
set -eu
APK="$1"
P=dev.idroid.panel
fail() { echo "FAILED  $1"; adb logcat -d -b crash | tail -40; exit 1; }
ok() { echo "ok      $1"; }
opens() {
  adb shell am force-stop $P
  adb logcat -b crash -c
  adb shell am start -W -n $P/.MainActivity >/dev/null
  sleep 8
  adb shell pidof $P >/dev/null || fail "$1: the app is gone"
  [ -z "$(adb logcat -d -b crash | grep "$P" || true)" ] || fail "$1: it crashed"
  ok "$1"
}
adb shell settings put global development_settings_enabled 0
[ "$(adb shell settings get global development_settings_enabled | tr -d '\r')" = 0 ] || fail "Developer options are still on"
[ "$(adb shell settings get global settings_enable_monitor_phantom_procs | tr -d '\r')" = null ] || fail "the child process limit is not Android's default"
adb uninstall $P >/dev/null 2>&1 || true
adb install -r "$APK" >/dev/null || fail "install"
ok "installs"
adb shell dumpsys package $P | grep -q "DEBUGGABLE" && fail "a release APK is debuggable"
ok "is not debuggable"
opens "a fresh install opens"
adb shell dumpsys activity activities | grep -E "ResumedActivity" | grep -q SetupActivity || fail "the setup guide is not in front"
ok "the setup guide is in front"
# The emulator's processor is not a phone's: the guide stops at its device check, by design.
adb shell uiautomator dump /sdcard/ui.xml >/dev/null
adb shell cat /sdcard/ui.xml | grep -qiE "adb shell|usb debugging|shizuku" && fail "the guide asks for developer tools"
ok "nothing asks for developer tools"
for p in CAMERA RECORD_AUDIO ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS BLUETOOTH_SCAN BLUETOOTH_CONNECT; do
  adb shell pm grant $P android.permission.$p 2>/dev/null || true
done
opens "opens with every permission"
for p in CAMERA RECORD_AUDIO ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION POST_NOTIFICATIONS BLUETOOTH_SCAN BLUETOOTH_CONNECT; do
  adb shell pm revoke $P android.permission.$p 2>/dev/null || true
done
opens "opens with every permission taken away"
adb install -r "$APK" >/dev/null || fail "update"
opens "opens after an update"
echo done
