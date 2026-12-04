<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# MatrixChat Private — MCP1 / MCF1

## Current status

**Experimental Android-only Private Lab. Not production-approved and not publicly released.** The feature is isolated behind --dart-define=MATRIXCHAT_PRIVATE_LAB=true and a separate Android application ID, com.msmsofts.matrixchat.private.lab. Normal builds keep the flag off and continue using the existing Matrix SDK paths. The existing RC.2 release is unchanged.

This is an additional content-encryption layer over Matrix, not a direct socket-level P2P transport. Matrix homeservers still relay the encrypted events and media.

## Design intent and threat model

Both participants manually configure the same random 16-byte salt, epoch, mode, room ID and credential(s). The Private PSK, password, derived root and verification code are never sent through Matrix or any Private network key-exchange operation. There is no Private key exchange protocol. Users exchange the credentials out of band using a method they trust.

Standard Matrix TLS and Olm/Megolm E2EE remain mandatory. Matrix's normal device verification and session/key distribution still occur. These are Matrix's existing protections, not an exchange of the Private PSK.

The server can still observe room membership, device/session metadata, timing, routing, ciphertext and approximate media sizes. Receipts, presence, typing, room state and other Matrix metadata are not hidden by this content layer. The lab blocks ordinary timeline-message submission and generic media uploads, but does not claim that every Matrix state or metadata endpoint is disabled.

Use a 32-byte CSPRNG key. Password-only mode remains vulnerable to offline guessing if an attacker obtains ciphertext or the local database; Argon2id increases the cost but does not create password entropy. Prefer a separately shared high-entropy key, optionally combined with a strong passphrase. A fixed PSK has no independent forward secrecy or post-compromise recovery. Endpoint compromise defeats this layer. Dart memory erasure is best effort.

The format is a new MatrixChat format. It is not a compatible CryptoPro CRP/CRS reader, and the cascade of two AEAD algorithms is not a claim of doubled security.

## Cryptographic profile

- Password bytes are exact UTF-8; no implicit normalization. Argon2id uses 64 MiB memory, three iterations, parallelism four and a 32-byte output. KDF parameters are fixed in code, never controlled by a received record.
- Modes: password only, key only, key + password.
- Root key: HKDF-SHA256 using the local descriptor salt. Input key material is the PSK, Argon2id output, or fixed-length concatenation (PSK first). Context is domain-separated by MCP1/root, room ID, epoch and mode.
- Every text/file object has a fresh random 32-byte object ID. Each record derives independent AES and XChaCha keys through HKDF-SHA256, binding room, epoch, mode, Matrix sender, verified device, record type, object ID, index and layer into key derivation and AAD.
- Inner protection: AES-256-GCM with a random 12-byte nonce and 16-byte tag. Outer Private protection: XChaCha20-Poly1305 with a random 24-byte nonce and 16-byte tag. The 68-byte record overhead is nonce/tag material. No Private key is transmitted.
- Text wire format: MCP1.epoch.base64url(object ID || sealed record). Core plaintext limit is 64 KiB; the Matrix integration applies a smaller event budget.
- Attachment format: MCF1 + object ID, big-endian u32 record lengths, authenticated encrypted metadata, 1 MiB chunks and an authenticated final record containing chunk count and total length. Strict EOF and order checks reject truncation, reordering and trailing data.
- The initial Matrix media adapter has a 16 MiB ciphertext limit. The core file format and encrypted native spool can process larger streams, but the current Matrix transport does not.
- The Matrix media key/IV/hash and MXC reference are themselves inside the Private-encrypted file pointer. Matrix then applies its normal encrypted-media layer to the Private ciphertext.

## Implemented components

### Core and local vault

- Standalone cryptographic core with no network dependency.
- Local descriptor, lock generation checks, explicit epoch rotation and authenticated local unlock check.
- UI does not remember the PSK or derived root; the user re-enters credentials after lock. The vault API has an explicit opt-in remembered-root path, but it is not exposed by the lab UI.
- Local unlock check is stored in SQLCipher and is not sent to Matrix. A database compromise can permit offline guessing; high-entropy credentials are recommended.
- PrivateReplayLedger binds an authenticated object ID to one Matrix event ID using atomic compare-and-set. Same-event timeline rereads are idempotent; reuse in another event is rejected. Storage errors fail closed.

### Matrix SDK bridge

- Separate adapter against Matrix SDK 18.0.0.
- Requires exactly two joined Matrix users, exactly one locally verified/pinned device per user, a fresh membership/device-key check and m.megolm.v1.aes-sha2.
- Outbound Private content is first protected by the Private core and then submitted only as a standard Matrix encrypted event. The adapter checks the resulting Megolm envelope and does not fall back to plaintext.
- Inbound handling rechecks the original encrypted source, sender/device pin, inbound Megolm session and forwarding chain, then decrypts the original source again before passing content to the Private core.
- Private media is uploaded only after the inner Private ciphertext exists; the Matrix media encryption layer is applied as well. Downloads use the configured HTTPS homeserver endpoint, authenticated requests, no redirects and strict byte limits.

### Isolated application integration

- A native lab build routes room screens to PrivateLabPage; it does not expose the ordinary composer, drafts, link previews, share/forward actions or plaintext notifications for those rooms.
- PrivateLabClient blocks ordinary timeline sends and generic media uploads before HTTP in lab builds. The dedicated adapter uses the explicitly validated encrypted send path. Standard Matrix to-device key distribution remains available for Matrix E2EE.
- The lab uses the account's existing keyed SQLCipher database for local descriptor, device-pin and replay state. The PSK and derived root are not persisted by the UI.
- App backgrounding/hidden state locks the Private session, clears credential controllers and drops opened file handles. Android screenshot protection and the manifest's standard backup prohibition are inherited from the security-hardening base. This does not prove that every OEM/device-to-device migration path is disabled.
- Receive staging writes only authenticated-encrypted spool records to the app cache using an ephemeral in-memory key; it does not stage plaintext on disk. A process crash can leave an orphaned encrypted cache file until the OS removes it. Secure deletion of flash storage or plugin/OS copies is not guaranteed.
- Selecting a file locks the session before opening the native picker. The selected file is not read or sent until the user unlocks again and confirms the peer code. Android export is explicit, bounded and uses the native save dialog; the destination is plaintext by user choice and OS/plugin copies cannot be guaranteed erased. iOS export is disabled.
- Manual epoch rotation is available. The previous epoch is no longer readable in this lab after rotation; both users must agree on the new epoch and credentials out of band.

### Out-of-band verification code

After every unlock, the app derives a 96-bit HMAC-SHA256 confirmation code from the Private root and room/epoch/mode context. It is displayed locally. Each participant enters the other participant's code, obtained through a trusted separate channel. The gateway compares it locally in constant time; no network request is made. Sending, receiving, attachment operations and export require confirmation for the exact currently-unlocked session. A wrong code clears confirmation. Locking or rotating invalidates it.

The code is a verifier, not a secret. Exposing it can enable offline guesses against weak passwords, so compare it privately. A mismatch means the PSK, password, salt, mode, room or epoch differs; do not send or decrypt. Rotate only after agreeing on new values out of band.

Both local and peer Matrix Ed25519 device keys are displayed for identity checking. Matrix's local verified-device state and the adapter's fresh key query must also agree.

## Verification completed

- Core package: 22 tests passed on the latest completed core run, including independent known-answer vectors for all three credential modes, Unicode text, binary attachments and tamper rejection.
- Matrix bridge: 3 tests passed.
- Private UI: default and lab-define test runs passed.
- HTTP boundary regression uses a recording mock client to verify that ordinary room sends, ordinary encrypted timeline events, stickers, call invites and generic file uploads are rejected before HTTP in lab mode; it also checks normal-build delegation.
- The isolated APK build and v2 signature/application-ID/SHA256 checks passed on an earlier lab snapshot. The current commit's APK and clean-emulator install/launch smoke are being re-run after the verification-code changes.
- A live two-client Matrix E2EE test is now wired into the Android integration workflow. It uses two disposable accounts, one device per user, a real encrypted DM, local pin setup, wrong-code rejection, encrypted text and attachment round-trips, and checks that raw encrypted events do not expose the plaintext, filename or PSK. Its first CI result is pending. The test marks test device keys locally as directly verified; it does not simulate the human Matrix SAS ceremony.
- The emulator smoke proves install and initial process startup only. Neither CI test is a physical two-phone test or a security audit.

## Remaining production gates

1. Complete the latest clean Android emulator build/install/launch and independent Python vector CI jobs.
2. Pass the new live two-client Matrix E2EE text/media integration test, then repeat on two physical Android devices with human Matrix SAS verification and a genuinely out-of-band Private code comparison.
3. Capture network traffic and inspect homeserver-visible event/media content to verify that no Private PSK, password, verification code, filename or plaintext crosses the Matrix boundary.
4. Review all app entry points and Matrix state/metadata APIs. The current lab guard is specifically for ordinary timeline sends and generic media uploads; it does not hide or disable Matrix metadata.
5. Obtain an independent cryptographic/protocol security audit and release approval.

Not yet supported: iOS, Web, desktop, groups, multiple devices per participant, files above the current Matrix transport cap, OS-biometric unlock, and recovery of lost PSKs. Do not use valuable accounts or sensitive production data. No public GitHub Release is created by this branch.

## Source and provenance

Architecture was adapted from the user-provided CryptoPro v5.2.12+5212 main.dart (_deriveStrongKeys, CRP3, CRS2), secure_vault_engine.dart and encrypted_temp_stage.dart. There is no claim of format compatibility or inherited audit status. Argon2id profile follows RFC 9106; implementation uses the documented cryptography 2.9.0 APIs.
