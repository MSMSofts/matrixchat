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
