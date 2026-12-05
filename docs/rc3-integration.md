<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# RC.3 room and push integration — phase 1

Development only. Do not publish this branch as a stable release.

- Persist explicit local Private intent before pin/credential installation. Legacy
  pins or descriptors also classify a room as protected. Read errors block.
- The existing Lab remains account-wide until every room send and upload path
  is scoped. Do not interpret the new classifier as authorization for ordinary
  sends: the resolver is not yet a transaction guard. Unknown state must deny.
- Register UnifiedPush only when all logged-in accounts acknowledge the pusher.
  Retain existing registrations on failed replacement; continue past logged-out accounts.
- Validate the Firebase Android config against the build's actual package ID
  before enabling the inherited FCM dependency. Never print configuration.
- Firebase delivery is still unconfigured. A project Android client for each
  selected package, authorized HTTPS Matrix gateway, gateway FCM credentials
  (server-side only), compatible dependency lock and delivery tests are required.

Next implementation gates:
1. Introduce a single per-account send/activation coordinator, synchronize
   classification with in-flight operations, and migrate protected rooms.
2. Scope Matrix SDK send, share, forward, retry, media, drafts, notification,
   RTC and metadata boundaries. Generic media uploads carry no room ID today.
   Do not allow them solely on the basis of the currently displayed room.
3. Add explicit normal/private routing and enrollment UI after those guards.
   No automatic fallback, reset or downgrade. Device replacement requires review.
4. Configure and test FCM and UnifiedPush on physical Android, including locked
   screen, process death, background delivery and event-ID-only Private payloads.
5. Stable signing, upgrade/data migration, full integration suite and release approval.

## Phase 2 experimental mixed mode

Compile both MATRIXCHAT_PRIVATE_LAB=true and MATRIXCHAT_PRIVATE_MIXED=true for mixed mode. The normal and original Lab builds keep their previous behavior. The mixed mode restores ordinary room routing, opt-in on encrypted direct chats, local sticky activation, room-scoped send/metadata gates and explicit attachment/voice upload leases. Notification content and notification actions remain globally restricted in Lab builds. In-flight activation coordination is process-local; other isolates, SDK queues, account switching, stale draft data, profile uploads and every RTC path still require review. Do not publish as stable until CI, physical devices, migration and external review pass.

## Current mixed preview implementation

The mixed preview now opts in per encrypted direct room, routes existing ordinary rooms to the ordinary UI, scopes ordinary sends and explicit file/voice operations, and hides push content and action replies in Lab builds. The original Lab mode and RC.2 are unchanged. The mixed package is distinct; previous Android sandbox data is not automatically migrated. The boundary test with both Dart flags passed in the first mixed CI run, but this is not physical-device evidence. See rc3-push-provisioning.md for owner-gated FCM and persistent signing. Full CI, retry and SDK queue paths, RTC, unscoped profile media and cross-isolate behavior remain release blockers.

## Mixed end-to-end regression

The existing disposable Synapse/Android integration journey now compiles the mixed flags and exercises an ordinary encrypted room before and after a separate room's local Private activation. It also exercises ordinary attachment sending in addition to the existing Private text/media round trips and denial checks. These are test definitions, not proof of a passing run. Production credentials and real Firebase delivery are excluded.

## Enrollment and ordinary content entry points

Before sticky activation the chat UI now requires fresh two-member, one-verified-device-per-user evidence. Ordinary text/draft/share operations hold the per-room action lease across SDK calls; mixed-mode slash commands cannot bypass it. Forwarding a Private envelope into ordinary rooms and forwarding to a protected room are refused. Previous drafts are retained, not silently deleted. Account recovery and separate Android package migration remain explicit release gates.

## Push registration recovery

Credential-free PR checks now analyze optional Firebase source without provisioning or compiling its Android receiver. Debug builds intentionally omit FCM; signed FCM builds still require exact Android config. Push account selection rejects unknown or ambiguous account metadata rather than choosing an arbitrary first account. UnifiedPush keeps a valid distributor endpoint even when gateway registration is incomplete and remembers the discovered HTTPS gateway for retries. FCM explicitly refreshes its token on registration attempts. Delivery against owner infrastructure remains unverified.

## Ordinary calls and Private separation

Mixed-mode call initialization now acquires an ordinary-room reservation before native camera/RTC initialization. Room activation is denied during ordinary call operations and active Matrix RTC membership; call-key and join helpers check room policy, and ordinary incoming-call notifications are restored only for known ordinary rooms. Private calls are deliberately unsupported; no PSK is sent through RTC. Cleanup failure retains a reservation rather than authorizing activation. Unit tests cover reservation denial and idempotent release. Physical-device and cross-isolate RTC lifecycle testing remains required; no claim of audited Private calling support.

Call cleanup now waits for initialization and connection tasks before releasing ordinary-room reservations, serializes cleanup, and blocks further key rotation while closing. The RTC key share and join operations also hold individual ordinary-room action reservations. Unconfirmed cleanup still fails closed. These changes require real call lifecycle regression testing before release.
