<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# RC.3 Android push and signing provisioning

This is an experimental preview, not production release authorization.

## Firebase Android client

In the owner's Firebase project register Android package
`com.msmsofts.matrixchat.mixed.preview`. Download its google-services.json
and store its base64 representation in the protected GitHub environment secret
`MATRIXCHAT_RC3_GOOGLE_SERVICES_JSON_B64`. Do not commit the file or send
server credentials to the app. A separate debug build without FCM uses
`com.msmsofts.matrixchat.mixed.lab`.

## Independent gateway

Provision Matrix Sygnal or another compatible gateway under owner control.
Use FCM HTTP v1 and a least-privilege service account for the same Firebase
project. Keep its credentials on the gateway server only. A matching
sample Sygnal application configuration is provided in deploy/push.
Use a reviewed, pinned Sygnal version, TLS reverse proxy, request size/rate
limits, and access restricted to trusted Matrix homeservers where feasible.
The public URL must end in /_matrix/push/v1/notify.

Reference: https://github.com/matrix-org/sygnal/blob/main/sygnal.yaml.sample
and https://github.com/matrix-org/sygnal/blob/main/docs/applications.md

Set protected variable MATRIXCHAT_RC3_PUSH_GATEWAY to this URL.
The Android client also permits configuring an independent gateway from
Settings > Notifications and retrying registration. Pusher acknowledgment
does not establish that the gateway can deliver to FCM.

## Client registration and troubleshooting

The optional FCM build resolves `fcm_shared_isolate` 4.0.1. On Android, an
installed UnifiedPush distributor no longer suppresses FCM when the user has
not registered a UnifiedPush endpoint. If an endpoint was selected, the app
retries its Matrix pusher for every logged-in account. If the distributor is
removed or the selected endpoint could not register, FCM can be used when
configured. A refreshed FCM token is registered for every logged-in account;
registration errors do not delete the previous pusher.

The status shown in Settings > Notifications means that the homeserver
accepted a pusher. It does not prove that the configured Matrix gateway can
reach Firebase or that Android displayed the notification. Verify the full
chain on a physical device: selected package ID in `google-services.json`,
the build's Firebase dependency and receiver, token registration, homeserver
`/_matrix/client/v3/pushers`, gateway delivery logs, FCM receipt, and a
generic local alert after the app retrieves the event. Test both a foreground
and a killed/background process, token rotation, two accounts, and an
installed but unregistered UnifiedPush distributor. Never paste a token,
keystore or Firebase server credential into issue logs.

Push payloads with unknown or conflicting account names and malformed event
IDs are ignored. A missing account name is accepted only when exactly one
local account exists. Private notifications remain generic; an `event_id_only`
pusher cannot itself guarantee the gateway will omit sensitive fields, so
review the gateway's FCM HTTP v1 payload and transport logs as well.

## Stable preview signing

Use the existing matrixchat-signing-preview protected GitHub environment.
Set secrets MATRIXCHAT_PREVIEW_KEYSTORE_B64,
MATRIXCHAT_PREVIEW_STORE_PASSWORD, MATRIXCHAT_PREVIEW_KEY_ALIAS,
MATRIXCHAT_PREVIEW_KEY_PASSWORD and the pinned certificate fingerprint
variable MATRIXCHAT_PREVIEW_CERT_SHA256. Never send these secrets through
chat or put them in the source tree. Enable MATRIXCHAT_ENABLE_RC3_SIGNED_FCM
only after reviewing the workflow and all source changes. The workflow
refuses missing/mismatched Firebase configuration or signing certificate.

The first signed mixed preview has a new package ID. It installs alongside
RC.2 and the old Lab and does not migrate their Android sandboxes. Recover
Matrix identity and old messages only via the normal verified Matrix backup
mechanism; never delete the old app to work around an installation error.
Subsequent signed preview builds can upgrade if package/certificate match
and build number is newer. Debug artifacts use ephemeral signing.

## Verification required before publishing

- Clean install and update on physical Android ARM64.
- Normal direct and group messages, files, voice, old history and multi-account routing.
- Private opt-in, restart and locked state, ordinary-send denial, two-device
  text/media integration, no plaintext fallback and verified local credentials.
- Foreground/background/process-death notification delivery with owner
  gateway and FCM, push-token refresh, no Private plaintext or filename in
  payload and no unsolicited notification action.
- Full CI/security review, migration test and owner approval.

This workflow only uploads verified build artifacts; it never creates
a public Release or bypasses protected environment approvals.

## Enable and verify the protected build

Use repository-level Actions variable MATRIXCHAT_ENABLE_RC3_SIGNED_FCM=true,
not an environment-only enable variable, because the job condition is evaluated
before its environment is attached. Keep the Firebase configuration, keystore,
passwords and key alias in the existing protected environment. Keep the gateway
URL and pinned public certificate fingerprint in its variables. Never commit
secrets. Review environment protection and branch restrictions before enabling.

The repository owner can use GitHub Settings > Secrets and variables > Actions
and Settings > Environments > matrixchat-signing-preview. The workflow can then
be launched for the RC3 branch, subject to normal GitHub approval requirements.
A green build is not evidence that real Firebase notifications were delivered.
The credential-free FCM compile job uses a deliberately unusable project and
API key to compile the Android receiver and merged manifest. It uploads no APK
and cannot test token issuance or delivery. The synthetic configuration is
deleted at the end of the CI step.

## Standalone APK options

The protected build emits a universal APK and a smaller standalone ARM64 APK
for compatible devices. Both must have the same package ID, version code and
pinned signing certificate. Use one APK, not both. The build compares ARM64
native library inventories and records measured sizes in APK-VARIANTS.json.
Only the universal APK is smoke-tested on the x86_64 emulator; installation
and upgrade of the ARM64 APK on physical ARM64 hardware remain required.
No APK is publicly released by this workflow.

The credential-free mixed lab workflow also builds both APK variants and checks
certificate equality, package identity, version code and native ABI coverage.
Its debug signing and package differ from the protected preview; it is not an
upgrade path for real user data. The lab artifact does not include Firebase.

## Argon2 test stability checkpoint

On 2026-12-10 a parallel PR run hit two default 30-second known-answer
timeouts followed by a Dart VM crash in an Argon2 worker isolate. The same
source passed the branch workflow and a subsequent PR rerun. Root cause is
not proven. Core CI now schedules test files serially, gives known-answer
vectors the same bounded five-minute limit as the existing password profile
test, and exercises two concurrent password unlocks explicitly. Neither KDF
parameters nor authentication assertions have changed. A repeated timeout,
crash or assertion failure remains a failed check. Physical-device stress
and independent review remain mandatory; this is not a production fix claim.
