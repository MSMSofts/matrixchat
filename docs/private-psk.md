<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->

# MatrixChat Private — MCP1 / MCF1, experimental P1

Status: disabled / not linked into MatrixChat application. A reviewable cryptographic foundation, not a production protocol approval. No existing Matrix security settings, room state, releases or send paths changed. New format, not a compatible CryptoPro CRP/CRS reader.

## Threat model

Both endpoints manually configure the same random 16-byte salt, epoch, mode, room ID and independently shared credential(s). No PSK, password, derived key, verifier, key fingerprint, or recovery material may travel over MatrixChat or be backed up by Matrix. No network or storage dependencies in the core. Public salts and epoch labels are not secrets. Never send setup material in the Matrix conversation. Matrix Olm/Megolm encryption, verified device identity and TLS remain mandatory. Additional content encryption, not direct peer-to-peer transport.

Use a 32-byte CSPRNG key; password-only mode is vulnerable to offline guessing even with Argon2id. A length floor does not measure entropy. Prefer independently shared key plus strong passphrase. Fixed PSK has no independent forward secrecy or post-compromise recovery. A shared secret does not authenticate one holder against another; bind sender context to Matrix event and verified device identity. Server still sees timing, routing, and sizes. Endpoint compromise defeats this layer. Memory erasure is best effort in Dart.

## Fixed cryptographic profile

- Password bytes: exact UTF-8, no implicit normalization. Argon2id (RFC 9106 memory-constrained profile), 64 MiB, t=3, p=4, 32-byte output. KDF parameters fixed in code, never controlled by received record. Modes: password only, key only, key + password.
- Root: HKDF-SHA256 with local descriptor salt; IKM is PSK, Argon2id output, or fixed-length concatenation (PSK first); info UTF-8 JSON array ["MCP1/root", roomId, epoch, mode.name].
- Fresh random 32-byte object ID per text/file. Each record derives two independent 32-byte keys via HKDF-SHA256 with object ID as salt and UTF-8 JSON array ["MCP1", roomId, epoch, mode.name, Matrix sender, verified device ID, record type, padded base64url object ID, index, layer]. Same bytes as AAD. Inner AES-256-GCM (12-byte random nonce, 16-byte tag); outer XChaCha20-Poly1305 (24-byte random nonce, 16-byte tag). Outer plaintext is inner nonce + inner ciphertext + inner tag. Outer wire is nonce + ciphertext + tag; 68 bytes overhead. No private message or file key transmitted. Cascade is not a claim of doubled security; require external protocol review.
- Text: MCP1.epoch.base64url(object ID || sealed record), strict canonical encoding. 64 KiB plaintext core limit; Matrix event limits require smaller integration limit accounting for both layers.
- File: ASCII MCF1 + object ID, big-endian u32 ciphertext lengths and sealed records. Metadata index 0 contains encrypted UTF-8 JSON array [filename, media type]. Data records indexed 1..n, fixed 1 MiB chunks except last, max 4 GiB; final zero length marker followed by sealed 12-byte record (chunk count, total length high word, low word). Authenticated final record and strict EOF. Metadata/data/final separate key domains.
- No provisional plaintext to UI or disk. Stage must be exclusive and transactional: add provisional bytes, commit only after full authentication, abort on exception. P1 bounded memory stage (16 MiB default, 64 MiB maximum); large receive needs encrypted native staging, not unbounded allocation or plaintext spool.

## Required integration gates before feature is enabled

P2: Native encrypted staging with authenticated final verification, safe explicit export and cleanup; isolate and resource limits; local-only OS key vault (no Matrix backup/export/sync, device lock and account separation); persistent anti-replay ledger keyed by room, epoch, sender, object ID and Matrix event ID, allowing same-event timeline rereads. Manual rotation/revocation and key loss UX. Native app lifecycle lock, no secret log or clipboard telemetry.

P3: Separate encrypted two-person Private room/composer, default locked on every device. Verify actual Matrix algorithm, current membership and device trust just before all sends; block on membership/trust change. Standard Matrix send path must never receive plaintext, previews, names or keys; use fixed placeholder and versioned namespaced ciphertext. No slash commands, replies, edits, forward/share, voice, location, stickers, drag/drop, notification previews or raw retry paths until independently guarded. Attachment uploads contain only opaque encrypted data, generic name/type, no thumbnails; encrypt metadata and bind media descriptor to authenticated envelope. SDK outer encryption required, no fallback on failure. Incoming Matrix events validate verified sender/device before decrypt; no unsolicited KDF work. Persistent draft/cache/index/log/notification paths must not retain Private plaintext. Ensure no downgrade by room name or remote state changes. Standard clients show opaque data. Multi-device, groups and Web disabled until separately validated.

P4: Negative end-to-end network-capture tests (no secrets/plaintext), Matrix SDK hooks, offline/retry/crash, concurrency and replay tests, cross-device deterministic vectors, native key-store lifecycle, independent security audit and release approval. Core is experimental until gates pass. No migration of existing messages.

Sources: user-provided CryptoPro v5.2.12+5212 main.dart (_deriveStrongKeys, CRP3, CRS2), secure_vault_engine.dart, encrypted_temp_stage.dart. Architecture adapted, no claim of format compatibility or prior audit. Argon2id RFC 9106; cryptography 2.9.0 documented APIs.

## P2/P3 experimental implementation (local foundation)

- PrivateKeyVault uses a local authenticated store contract with atomic CAS, per-account and room namespace, lock generation checks, explicit rotation, optional remembered derived root only (never save password). No deactivation that silently enables standard messaging. Production persistence adapter and device-authenticated unlock still required.
- PrivateReplayLedger records authenticated object ID against a Matrix event ID using atomic CAS; same-event rereads permitted; storage failures propagate. Persistent production adapter still required; test-only memory store is not for deployment.
- NativePrivateStage is ciphertext-only ephemeral AES-GCM spool (fresh random key, authenticated record indices and final count/length), inspired by CryptoPro encrypted_temp_stage.dart. Full re-verification before explicit export, no replacement of existing destination. No implicit preview or plaintext cache. Requires an app-private directory, lifecycle disposal and crash scavenger; explicit plaintext exports can leave partial files on process crash. No promise of secure deletion.
- PrivateGateway implements a strict text-only transport boundary with two fixed verified device IDs, room algorithm/membership checks, no plaintext on the transport interface, fixed placeholder and replay ledger. It is not yet a real Matrix SDK adapter. File event binding, SDK verification provenance, global no-downgrade policy, production UI, native secure-storage persistence, device lifecycle and audit remain gating work. No changes to existing app or release.


## P4 attachment transport boundary

The lab gateway now handles an authenticated private file pointer (MCP1P), in a distinct cryptographic domain from text. It encrypts the MXC URI, standard Matrix media key/IV/hash, MCF1 object ID, ciphertext digest and byte length. It completes and bounds the inner stream before upload, checks the digest and identity before receive, and claims the replay ledger before stage publication. Only the standard Matrix media credential travels; no Private key does. The media interface requires the real SDK adapter to apply and verify its own encryption. A fake transport verifies the no-plaintext boundary in tests; it is not proof of actual network behavior. For the initial buffer-based adapter, cap ciphertext at 16 MiB. The native spool remains able to process larger MCF1 streams independently; large Matrix transport requires a separately reviewed streaming adapter.
