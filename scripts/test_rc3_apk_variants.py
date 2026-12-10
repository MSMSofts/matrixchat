# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Unit tests for APK structure checks; synthetic ZIPs, not installable APKs."""
import tempfile
import unittest
import zipfile
from pathlib import Path

from verify_rc3_apk_variants import verify


class ApkVariantsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.full = self.root / "universal.apk"
        self.slim = self.root / "arm64.apk"
        self.abis = ("armeabi-v7a", "arm64-v8a", "x86_64")

    def make_apk(self, path, abis, omit=()):
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("AndroidManifest.xml", b"fixture")
            for abi in abis:
                for lib in ("libflutter.so", "libapp.so", "libcrypto.so"):
                    if (abi, lib) not in omit:
                        archive.writestr(f"lib/{abi}/{lib}", b"fixture")

    def test_correct_variants(self):
        self.make_apk(self.full, self.abis)
        self.make_apk(self.slim, ("arm64-v8a",))
        result = verify(self.full, self.slim)
        self.assertGreater(result["percent_saved"], 0)
        self.assertFalse(result["physical_arm64_install_verified"])

    def test_missing_universal_abi(self):
        self.make_apk(self.full, ("arm64-v8a", "x86_64"))
        self.make_apk(self.slim, ("arm64-v8a",))
        with self.assertRaisesRegex(ValueError, "missing supported"):
            verify(self.full, self.slim)

    def test_partial_x86_runtime(self):
        self.make_apk(self.full, self.abis + ("x86",),
                      omit=(("x86", "libapp.so"), ("x86", "libflutter.so")))
        self.make_apk(self.slim, ("arm64-v8a",))
        with self.assertRaisesRegex(ValueError, "incomplete Flutter runtime for x86"):
            verify(self.full, self.slim)

    def test_unexpected_universal_abi(self):
        self.make_apk(self.full, self.abis + ("x86",))
        self.make_apk(self.slim, ("arm64-v8a",))
        with self.assertRaisesRegex(ValueError, "unexpected architectures"):
            verify(self.full, self.slim)

    def test_wrong_arm64_abi(self):
        self.make_apk(self.full, self.abis)
        self.make_apk(self.slim, ("arm64-v8a", "x86_64"))
        with self.assertRaisesRegex(ValueError, "unexpected architectures"):
            verify(self.full, self.slim)

    def test_missing_runtime(self):
        self.make_apk(self.full, self.abis)
        self.make_apk(self.slim, ("arm64-v8a",),
                      omit=(("arm64-v8a", "libapp.so"),))
        with self.assertRaisesRegex(ValueError, "incomplete Flutter"):
            verify(self.full, self.slim)

    def test_library_parity(self):
        self.make_apk(self.full, self.abis)
        self.make_apk(self.slim, ("arm64-v8a",),
                      omit=(("arm64-v8a", "libcrypto.so"),))
        with self.assertRaisesRegex(ValueError, "inventories differ"):
            verify(self.full, self.slim)


if __name__ == "__main__":
    unittest.main()
