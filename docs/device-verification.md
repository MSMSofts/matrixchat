<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors
SPDX-License-Identifier: AGPL-3.0-or-later -->

# Real-device and interoperability acceptance

Use only a test homeserver and disposable accounts. Record source SHA, build SHA-256, app version, platform/OS, peer client/version, date, tester, expected/observed outcome and redacted evidence reference. A missing, failed, cancelled or skipped result is not a pass.

| ID | Scenario | Acceptance |
| --- | --- | --- |
| MC-D01 | Install/launch Android, Windows, Linux, macOS, iOS and Web independently | No upstream profile overwritten, no unplanned data removal |
| MC-D02 | Login/password and SSO/OIDC on an HTTPS test server | Correct endpoint and account; credentials never forwarded to unrelated origins |
| MC-D03 | Encrypted DM and room across MatrixChat and a separate Matrix client | Both sides decrypt; strict mode rejects plaintext rather than downgrading |
| MC-D04 | Verify devices, reset identity, revoke a device, then send | Unverified/changed identity cannot silently receive protected material |
| MC-D05 | Media, files, offline draft, restart, wrong storage key, backup and recovery | Correct account restores data; wrong key preserves original data; inspect raw storage for plaintext |
| MC-D06 | Two accounts and devices; logout one; restart and switch | No cross-account draft, media, token, identity or notification leakage |
| MC-D07 | Audio/video 1:1 and group call, leave/rejoin and key rotation | Actual encrypted frames verified with independent client/instrumentation, no silent fallback |
| MC-D08 | Lock screen, PIN retry, biometric denial, reboot, notification and app switcher | Private content stays hidden; rate limits and data survive restart |
| MC-D09 | Install a signed preview upgrade with same certificate; incompatible cert | Legitimate upgrade retains data; different certificate fails; test rollback on copied profile |
| MC-D10 | Push with owner-configured independent gateway and disconnected client | Delivery and privacy tested; no traffic to inherited gateways; foreground sync works |
| MC-D11 | Browser origin isolation, CSP, cache and upgrade | No exposed sensitive data or unsafe policy downgrade |
| MC-D12 | Review published payload, signatures, SBOM, provenance and source tag | Every asset matches exact evidence; no debug/unsigned package labeled stable |

Independent reviewer must document threat model, crypto/trust boundaries, native storage, network/push, RTC, release supply chain, findings by severity and retests. A self-review or passing CI is not independent certification.

Signing: use the existing protected Android signed-preview workflow only after the owner creates an independent key, stores it offline and configures the environment. Apple publisher certificates/provisioning and notarization, Windows Authenticode certificate, and production signing pipelines remain separate gates. Never upload keys to source control or chat. The read-only readiness report cannot grant these permissions or certify devices.
