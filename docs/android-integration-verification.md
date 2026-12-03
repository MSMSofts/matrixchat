<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors
SPDX-License-Identifier: AGPL-3.0-or-later -->

# Android integration verification

Run 46286722800 built and installed the debug APK successfully, then stopped without a test result after the integration job's 60-minute deadline. This is not a passed test. The test homeserver is HTTP at 10.0.2.2. The main manifest denies cleartext, so only the debug source set now has a host-specific network security config; production remains unchanged. The SDK's debug local-host guard remains in effect.

The CI job uses a fresh emulator with four cores, a bounded homeserver startup, a 35-minute explicit test deadline and a small diagnostic artifact. It avoids caching live emulator state. The original login, recovery, messaging, multi-account and logout tests are preserved. No failure is treated as success. Test helper input values are no longer printed. A real rerun is required to establish whether this resolves the stall.
