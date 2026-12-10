#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

APK="$1"
PACKAGE="${2:-com.msmsofts.matrixchat.private.lab}"
case "$PACKAGE" in
  com.msmsofts.matrixchat.private.lab|com.msmsofts.matrixchat.mixed.lab|com.msmsofts.matrixchat.mixed.preview) ;;
  *) echo "Unexpected package ID"; exit 1 ;;
esac
DIAG="integration-diagnostics"
mkdir -p "$DIAG"

RUNNER_TEMP_DIR="$(printenv RUNNER_TEMP || printf /tmp)"
ANDROID_USER_HOME="$RUNNER_TEMP_DIR/matrixchat-private-android"
export ANDROID_USER_HOME
export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
mkdir -p "$ANDROID_AVD_HOME"
AVD="matrixchat-private-lab-ci"
AVD_PATH="$ANDROID_AVD_HOME/$AVD.avd"
EMULATOR_PID=""
cleanup() {
  result=$?
  trap - EXIT
  set +e
  printf '%s\n' "$result" > "$DIAG/private-android-smoke-exit-code.txt"
  timeout 15s adb devices -l > "$DIAG/private-android-smoke-devices.txt" 2>&1
  timeout 15s adb -s emulator-5554 logcat -d > "$DIAG/private-android-smoke-logcat.txt" 2>&1
  if [[ -n "$EMULATOR_PID" ]]; then
    timeout 15s adb -s emulator-5554 emu kill >/dev/null 2>&1
    kill "$EMULATOR_PID" 2>/dev/null
    wait "$EMULATOR_PID" 2>/dev/null
  fi
  exit "$result"
}
trap cleanup EXIT

if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  echo "::error::KVM is not accessible"
  exit 1
fi

SDK_ROOT="$(printenv ANDROID_SDK_ROOT || true)"
if [[ -z "$SDK_ROOT" ]]; then SDK_ROOT="$(printenv ANDROID_HOME || true)"; fi
if [[ -z "$SDK_ROOT" ]]; then SDK_ROOT="/usr/local/lib/android/sdk"; fi
test -d "$SDK_ROOT"
export ANDROID_HOME="$SDK_ROOT" ANDROID_SDK_ROOT="$SDK_ROOT"
TOOLS="$SDK_ROOT/cmdline-tools/latest/bin"
if [[ ! -x "$TOOLS/sdkmanager" || ! -x "$TOOLS/avdmanager" ]]; then
  SDKMANAGER="$(find "$SDK_ROOT/cmdline-tools" -maxdepth 3 -type f -name sdkmanager -print | sort -V | tail -n 1)"
  test -n "$SDKMANAGER"
  TOOLS="$(dirname "$SDKMANAGER")"
fi
test -x "$TOOLS/sdkmanager" && test -x "$TOOLS/avdmanager"
JAVA_HOME_VALUE="$(printenv JAVA_HOME || true)"
if [[ -z "$JAVA_HOME_VALUE" || ! -x "$JAVA_HOME_VALUE/bin/java" ]]; then
  JAVA_BIN="$(command -v java || true)"
  test -n "$JAVA_BIN"
  JAVA_HOME_VALUE="$(dirname "$(dirname "$(readlink -f "$JAVA_BIN")")")"
fi
export JAVA_HOME="$JAVA_HOME_VALUE"
export PATH="$JAVA_HOME/bin:$TOOLS:$SDK_ROOT/platform-tools:$SDK_ROOT/emulator:$PATH"
echo "Android SDK: $SDK_ROOT; Java: $JAVA_HOME" | tee "$DIAG/private-android-smoke-environment.txt"
java -version 2>> "$DIAG/private-android-smoke-environment.txt"
timeout 30s bash "$TOOLS/sdkmanager" --sdk_root="$SDK_ROOT" --version
if [[ ! -w "$SDK_ROOT" ]]; then sudo chown -R "$(id -u):$(id -g)" "$SDK_ROOT"; fi

IMAGE="system-images;android-34;google_apis;x86_64"
timeout 600s bash "$TOOLS/sdkmanager" --sdk_root="$SDK_ROOT" --install platform-tools emulator "$IMAGE"
printf 'no\n' | timeout 120s bash "$TOOLS/avdmanager" create avd --force --name "$AVD" --package "$IMAGE" --abi google_apis/x86_64 --path "$AVD_PATH"
printf 'hw.cpu.ncore=4\nhw.ramSize=4096\ndisk.dataPartition.size=4096M\n' >> "$AVD_PATH/config.ini"

emulator -avd "$AVD" -port 5554 -no-snapshot -no-window -wipe-data -accel on -gpu swiftshader_indirect -noaudio -no-boot-anim -camera-back none > "$DIAG/private-android-emulator.txt" 2>&1 &
EMULATOR_PID=$!
export ANDROID_SERIAL=emulator-5554
if ! timeout 600s bash -c 'until [[ "$(timeout 10s adb shell getprop sys.boot_completed 2>/dev/null | tr -d "\r")" == 1 ]]; do sleep 5; done'; then
  echo "::error::Private Lab Android emulator failed to boot"
  tail -n 100 "$DIAG/private-android-emulator.txt"
  exit 1
fi
adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0

adb install -r "$APK" | tee "$DIAG/private-android-install.txt"
adb logcat -c
adb shell am start -n "$PACKAGE/chat.fluffy.fluffychat.MainActivity" | tee "$DIAG/private-android-launch.txt"
sleep 25
PID="$(adb shell pidof "$PACKAGE" | tr -d '\r' || true)"
if [[ -z "$PID" ]]; then
  adb logcat -d -s AndroidRuntime:E flutter:E > "$DIAG/private-android-startup-errors.txt" 2>&1
  echo "::error::Private Lab process did not remain alive after launch"
  exit 1
fi
adb shell dumpsys activity activities > "$DIAG/private-android-activities.txt"
if ! grep -F "$PACKAGE" "$DIAG/private-android-activities.txt" >/dev/null; then
  echo "::error::Private Lab activity is not present in the Android activity manager"
  exit 1
fi
adb logcat -d -s AndroidRuntime:E flutter:E > "$DIAG/private-android-startup-errors.txt" 2>&1
if grep -F 'FATAL EXCEPTION' "$DIAG/private-android-startup-errors.txt" || grep -F "Process: $PACKAGE" "$DIAG/private-android-startup-errors.txt"; then
  echo "::error::Private Lab startup produced an Android fatal exception"
  exit 1
fi
printf 'APK installed and activity process remained alive: %s\n' "$PID" | tee "$DIAG/private-android-smoke-result.txt"
