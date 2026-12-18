#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Create a deliberately unusable Firebase client for CI compile checks only."""

import json
import os
from pathlib import Path


def main() -> None:
    if os.environ.get("CI") != "true" or os.environ.get("GITHUB_ACTIONS") != "true":
        raise SystemExit("Synthetic Firebase config is restricted to GitHub CI")
    destination = Path("android/app/google-services.json")
    if destination.exists():
        raise SystemExit("Refusing to replace an existing Firebase config")
    config = {
        "project_info": {
            "project_number": "1234567890",
            "project_id": "matrixchat-ci-not-a-real-project",
        },
        "client": [
            {
                "client_info": {
                    "mobilesdk_app_id": "1:1234567890:android:0123456789abcdef",
                    "android_client_info": {
                        "package_name": "com.msmsofts.matrixchat.mixed.lab",
                    },
                },
                "api_key": [{"current_key": "NOT_A_REAL_FIREBASE_API_KEY"}],
            },
        ],
        "configuration_version": "1",
    }
    destination.write_text(json.dumps(config), encoding="utf-8")


if __name__ == "__main__":
    main()
