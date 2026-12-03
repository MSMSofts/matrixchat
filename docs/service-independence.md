<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors
SPDX-License-Identifier: AGPL-3.0-or-later -->

# Service independence and session preservation

New push registrations use the MatrixChat app-id namespace, require an
independent HTTPS Matrix push gateway, and refuse legacy shared default
gateways. UnifiedPush can use a distributor's own Matrix gateway or a
maintainer-configured gateway; there is no public relay fallback. If no
gateway is configured, background push is unavailable. Foreground Matrix
sync is unchanged. Existing homeserver-side registrations are not silently
deleted; inspect/remove obsolete pushers in notification settings. Do not
remove another device's registrations. Provision a Matrix gateway and
appropriate distributor/FCM credentials before expecting delivery.

The recommended homeserver catalog now uses the MatrixChat repository.
Matrix.org remains an optional public default homeserver, not a mandatory
service. Upstream documentation and terms links are not a MatrixChat privacy
policy. Publish independent notices before production.

Session backups retain the existing serialized format, key and native storage
namespace, use ProtectedStorage, await writes and redact string conversion.
Initialization errors no longer cause implicit token/Olm restoration. Existing
data and backup are preserved; an explicit reviewed recovery UX remains
required. Do not delete the database or keys to work around secure startup
errors. This change intentionally prioritizes preservation over automatic
session recovery.

The Android integration runner explicitly enables the existing debug-only
local HTTP flag; release builds continue to reject cleartext. Actual device
and cross-client interoperability tests remain required.
