<!-- SPDX-FileCopyrightText: 2026 MatrixChat contributors
SPDX-License-Identifier: AGPL-3.0-or-later -->

# MatrixChat visual identity

Original geometric chat bubble and M mark. Navy #10243A, teal #42E4CE, ice white #F2F9FF. Canonical editable SVG: assets/branding/matrixchat.svg. Generate RGB PNG and multi-resolution ICO locally with node scripts/generate_matrixchat_icons.mjs. No remote assets or fonts.

Android launcher uses separate vector/adaptive/monochrome assets; web PWA and favicon, Windows executable/installer and macOS asset catalog point to new files. Upstream artwork and its attribution are retained. The iOS catalog also uses the new RGB icon in every required resolution. The intro screen and Android legacy launch background now use the MatrixChat mark. Android notification glyphs and the iOS launch screen now reference the same MatrixChat mark. Other upstream illustrations remain separate migration work. Do not overwrite or relicense upstream assets. The release tag RC.2 points to the earlier pre-branding source; new branding requires a new candidate build and version.

Visual choice is provisional until maintainer review. No claims of trademark clearance.

Linux portable builds now include the brand PNG in their bundle data directory and use it as the GTK window icon. The installed desktop integration and native storage identifiers are not automatically migrated.
