# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class FirebaseConfigTests(unittest.TestCase):
    def test_exact_package_only(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "google-services.json"
            data = {
                "project_info": {"project_id": "test", "project_number": "1"},
                "client": [{
                    "client_info": {
                        "android_client_info": {"package_name": "com.test.app"},
                        "mobilesdk_app_id": "1:1:android:abcdef"
                    },
                    "api_key": [{"current_key": "test"}]
                }]
            }
            path.write_text(json.dumps(data))
            tool = Path(__file__).with_name("validate_firebase_config.py")
            for package, expected in [("com.test.app", 0), ("com.other.app", 1)]:
                result = subprocess.run(
                    [sys.executable, str(tool), "--config", str(path),
                     "--application-id", package],
                    capture_output=True, text=True, check=False,
                )
                self.assertEqual(result.returncode, expected)
                self.assertNotIn("current_key", result.stdout + result.stderr)

            data["client"][0]["client_info"]["mobilesdk_app_id"] = (
                "1:2:android:abcdef"
            )
            path.write_text(json.dumps(data))
            result = subprocess.run(
                [sys.executable, str(tool), "--config", str(path),
                 "--application-id", "com.test.app"],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(result.returncode, 1)


if __name__ == "__main__":
    unittest.main()
