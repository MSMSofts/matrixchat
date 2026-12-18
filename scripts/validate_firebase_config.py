#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Validate the public Android Firebase client configuration without printing it."""
import argparse
import json
from pathlib import Path
import re


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", type=Path, required=True)
    parser.add_argument("--application-id", required=True)
    args = parser.parse_args()
    try:
        data = json.loads(args.config.read_text(encoding="utf-8"))
        project = data["project_info"]
        if not project.get("project_id") or not project.get("project_number"):
            raise ValueError("project metadata missing")
        clients = [
            client for client in data["client"]
            if client["client_info"]["android_client_info"]["package_name"]
            == args.application_id
        ]
        if len(clients) != 1:
            raise ValueError("expected exactly one matching Android Firebase client")
        client = clients[0]
        app_id = client["client_info"].get("mobilesdk_app_id")
        match = re.fullmatch(r"1:([0-9]+):android:[0-9a-fA-F]+", app_id or "")
        if match is None or match.group(1) != str(project["project_number"]):
            raise ValueError("Firebase Android app belongs to another project")
        if not any(key.get("current_key") for key in client.get("api_key", [])):
            raise ValueError("Firebase Android API key missing")
    except (OSError, KeyError, TypeError, ValueError, AttributeError):
        parser.exit(1, "Firebase configuration missing, invalid or mismatched; build refused.\n")
    print("Firebase Android configuration matches the selected application ID.")


if __name__ == "__main__":
    main()
