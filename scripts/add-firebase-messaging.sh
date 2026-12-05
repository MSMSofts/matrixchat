#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

# Match the application ID selected by android/app/build.gradle.kts.
application_id="chat.fluffy.fluffychat"
if [[ "${MATRIXCHAT_PRIVATE_MIXED_BUILD:-false}" == "true" ]]; then
  if [[ "${MATRIXCHAT_SIGNED_PREVIEW:-false}" == "true" ]]; then
    application_id="com.msmsofts.matrixchat.mixed.preview"
  else
    application_id="com.msmsofts.matrixchat.mixed.lab"
  fi
elif [[ "${MATRIXCHAT_PRIVATE_LAB_BUILD:-false}" == "true" ]]; then
  application_id="com.msmsofts.matrixchat.private.lab"
elif [[ "${MATRIXCHAT_SIGNED_PREVIEW:-false}" == "true" ]]; then
  application_id="com.msmsofts.matrixchat.preview"
elif [[ "${MATRIXCHAT_CANDIDATE_BUILD:-false}" == "true" ]]; then
  application_id="com.msmsofts.matrixchat.candidate"
fi
# Source analysis may exercise the optional dependency without a real project.
# This flag is NOT permission to ship an FCM-enabled APK.
if [[ "${1:-}" == "--analysis-only" ]]; then
  [[ "${CI:-}" == "true" ]] || { echo "Analysis-only mode is CI-only"; exit 1; }
  [[ ! -e android/app/google-services.json ]] || { echo "Unexpected Firebase configuration"; exit 1; }
else
  [[ $# -eq 0 ]] || { echo "Unexpected argument"; exit 1; }
  python3 scripts/validate_firebase_config.py \
    --config android/app/google-services.json --application-id "$application_id"
fi

flutter pub add fcm_shared_isolate:4.0.0
flutter pub get

if [[ "${1:-}" == "--analysis-only" ]]; then
  # Only enable Dart analysis, never the Android receiver or its manifest.
  if [[ "$OSTYPE" == "darwin"* ]]; then
    sed -i '' 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  else
    sed -i 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  fi
  exit 0
fi

if [[ "$OSTYPE" == "darwin"* ]]; then
  sed -i '' 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  sed -i '' -e 's,^/\*,,' -e 's,\*/$,,' android/app/src/main/kotlin/chat/fluffy/fluffychat/FcmPushService.kt
else
  sed -i 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  sed -i -e 's,^/\*,,' -e 's,\*/$,,' android/app/src/main/kotlin/chat/fluffy/fluffychat/FcmPushService.kt
fi
