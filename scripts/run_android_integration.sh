#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail

source integration_test/data/integration_users.env
mkdir -p integration-diagnostics
# Diagnostics are limited to emulator state and process/crash summaries.
# Do not upload unrestricted logcat, homeserver logs or test credentials.
collect() {
  local result=$?
  trap - EXIT
  timeout 15s adb devices -l > integration-diagnostics/devices.txt 2>&1 || true
  timeout 15s adb shell getprop sys.boot_completed > integration-diagnostics/boot.txt 2>&1 || true
  timeout 15s adb shell pidof chat.fluffy.fluffychat > integration-diagnostics/process.txt 2>&1 || true
  timeout 15s adb shell pidof com.msmsofts.matrixchat.private.lab > integration-diagnostics/private-process.txt 2>&1 || true
  timeout 15s adb shell pidof com.msmsofts.matrixchat.mixed.lab > integration-diagnostics/mixed-process.txt 2>&1 || true
  printf '%s\n' "$result" > integration-diagnostics/exit-code.txt
  exit "$result"
}
trap collect EXIT
timeout 120s adb wait-for-device
test "$(timeout 10s adb shell getprop sys.boot_completed | tr -d '\r')" = 1
adb shell wm size 1080x1920
adb shell wm density 420
adb shell input keyevent 82
# No stale emulator snapshots or reuse of prior application data.
curl --fail --silent --show-error --max-time 10 http://127.0.0.1/_matrix/client/v3/login >/dev/null
# Retain the real Flutter exit status. A timeout is a failure, never a pass.
# First exercise the real Matrix transport with two disposable accounts and the
# mixed Private Lab build. This runs before the ordinary app journey so each
# account has exactly one device at the time device pins are verified.
MATRIXCHAT_CANDIDATE_BUILD=true MATRIXCHAT_PRIVATE_LAB_BUILD=true MATRIXCHAT_PRIVATE_MIXED_BUILD=true \
  timeout --signal=TERM --kill-after=30s 15m flutter test integration_test/private_matrix_e2e_test.dart -d emulator-5554 --reporter expanded --dart-define=MATRIXCHAT_ALLOW_LOCAL_TEST_HTTP=true --dart-define=MATRIXCHAT_PRIVATE_LAB=true --dart-define=MATRIXCHAT_PRIVATE_MIXED=true --dart-define=PRIVATE_USER1_NAME=$PRIVATE_USER1_NAME --dart-define=PRIVATE_USER1_PW=$PRIVATE_USER1_PW --dart-define=PRIVATE_USER2_NAME=$PRIVATE_USER2_NAME --dart-define=PRIVATE_USER2_PW=$PRIVATE_USER2_PW

# Do not let the private-only Gradle environment leak into the normal build.
(cd android && ./gradlew --stop) || true

# Then run the standard app integration journey without the Private Lab define.
timeout --signal=TERM --kill-after=30s 35m flutter test integration_test/mobile_test.dart -d emulator-5554 --reporter expanded --dart-define=MATRIXCHAT_ALLOW_LOCAL_TEST_HTTP=true
