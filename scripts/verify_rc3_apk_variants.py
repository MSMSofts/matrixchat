# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check ABI coverage and report actual size of standalone Android APKs."""
import json
from pathlib import Path
import sys
import zipfile


def inventory(path):
    with zipfile.ZipFile(path) as apk:
        names = apk.namelist()
        if len(names) != len(set(names)):
            raise ValueError(f"{path.name}: duplicate ZIP entries")
        if "AndroidManifest.xml" not in names:
            raise ValueError(f"{path.name}: no Android manifest")
        libraries = {}
        for name in names:
            parts = name.split("/")
            if len(parts) != 3 or parts[0] != "lib" or not name.endswith(".so"):
                continue
            libraries.setdefault(parts[1], set()).add(parts[2])
        for abi, files in libraries.items():
            if not {"libflutter.so", "libapp.so"} <= files:
                raise ValueError(f"{path.name}: incomplete Flutter runtime for {abi}")
        return libraries


def verify(universal, arm64):
    full = inventory(universal)
    slim = inventory(arm64)
    expected = {"armeabi-v7a", "arm64-v8a", "x86_64"}
    if not expected <= full.keys():
        raise ValueError("Universal APK is missing supported architectures")
    if set(full) != expected:
        raise ValueError("Universal APK contains unexpected architectures")
    if set(slim) != {"arm64-v8a"}:
        raise ValueError("ARM64 APK contains unexpected architectures")
    if full["arm64-v8a"] != slim["arm64-v8a"]:
        raise ValueError("ARM64 native library inventories differ")
    full_bytes = universal.stat().st_size
    slim_bytes = arm64.stat().st_size
    if not 0 < slim_bytes < full_bytes:
        raise ValueError("ARM64 APK is not smaller than universal APK")
    return {
        "universal": {"file": universal.name, "bytes": full_bytes,
                      "abis": sorted(full)},
        "arm64": {"file": arm64.name, "bytes": slim_bytes,
                  "abis": sorted(slim)},
        "bytes_saved": full_bytes - slim_bytes,
        "percent_saved": round(100 * (full_bytes - slim_bytes) / full_bytes, 2),
        "arm64_native_libraries": sorted(slim["arm64-v8a"]),
        "physical_arm64_install_verified": False,
    }


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: verify_rc3_apk_variants.py UNIVERSAL ARM64")
    print(json.dumps(verify(Path(sys.argv[1]), Path(sys.argv[2])), indent=2))
