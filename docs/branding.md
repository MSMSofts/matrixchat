<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors
SPDX-License-Identifier: AGPL-3.0-or-later -->

# MatrixChat visual identity

The new cyan/blue chat bubble, shield, lock and connected-node artwork is the approved design direction. The RGB raster master is `assets/branding/matrixchat-512.png`. The simplified vector variant is reserved for monochrome notification and themed icon surfaces; upstream illustrations and attribution remain unchanged.

Generate assets with `node scripts/generate_matrixchat_icons.mjs <output-directory>` and verify committed assets with `python3 scripts/verify_matrixchat_icons.py`. The generator is offline and dependency-free. The 1024px Apple app icon is resampled from the 512px master; separate maskable web icons preserve padding for OS masks.

Android legacy/adaptive launcher and splash, iOS and macOS app icons, iOS launch image, Windows ICO, Linux window and Snap desktop icons, web/PWA, introduction and About share the same brand. Notification artwork is deliberately monochrome. No security or trademark certification is implied by the new design. Release binaries require new build and verification.
