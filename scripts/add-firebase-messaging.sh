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
python3 scripts/validate_firebase_config.py \
  --config android/app/google-services.json --application-id "$application_id"

flutter pub add fcm_shared_isolate:4.0.0
flutter pub get

if [[ "$OSTYPE" == "darwin"* ]]; then
  sed -i '' 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  sed -i '' -e 's,^/\*,,' -e 's,\*/$,,' android/app/src/main/kotlin/chat/fluffy/fluffychat/FcmPushService.kt
else
  sed -i 's,//<GOOGLE_SERVICES>,,g' lib/utils/background_push.dart
  sed -i -e 's,^/\*,,' -e 's,\*/$,,' android/app/src/main/kotlin/chat/fluffy/fluffychat/FcmPushService.kt
fi
