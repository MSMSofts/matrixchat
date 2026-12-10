# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Assemble the exact verified RC3 Android lab artifact; optional owner-gated draft."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import zipfile

REPO = "MSMSofts/matrixchat"
TAG = "v2.11.6-rc.3"
SOURCE = "a8134afc1bd9b504c3510f681aa309496f462d57"
BUILD = 48507340439
PR = 48507351091
ARTIFACT = 16387255712
ARCHIVE_SHA = "279c027072223393a36bf20f51e3ada9b8afae44bf6a7af197336ce34bbb9e5e"
APKS = {"matrixchat-private-lab.apk", "matrixchat-private-lab-arm64.apk"}
ORIGINAL = APKS | {"README.txt", "WARNING.txt", "SOURCE.txt", "LICENSE", "APK-VARIANTS.json", "SHA256SUMS"}
PAYLOAD = ORIGINAL | {"RELEASE.json", "RELEASE_NOTES.md"}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def verify_sums(root, expected):
    found = {}
    for line in (root / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9._-]+)", line)
        require(match is not None, "Invalid checksum line")
        digest, name = match.groups()
        require(name not in found, "Duplicate checksum")
        found[name] = digest
    require(set(found) == expected, "Unexpected checksum inventory")
    for name, digest in found.items():
        require(sha(root / name) == digest, "Checksum mismatch: " + name)
    return found


def assemble(archive, evidence, out):
    build = read_json(evidence / "build.json")
    pr = read_json(evidence / "pr.json")
    artifact = read_json(evidence / "artifact.json")
    require(build["id"] == BUILD and build["head_sha"] == SOURCE and
            build["event"] == "push" and build["status"] == "completed" and
            build["conclusion"] == "success", "Wrong or failed build")
    require(pr["id"] == PR and pr["head_sha"] == SOURCE and
            pr["event"] == "pull_request", "Wrong PR evidence")
    require(artifact["id"] == ARTIFACT and not artifact["expired"] and
            artifact["name"] == "matrixchat-private-lab-android-" + SOURCE and
            artifact["workflow_run"]["id"] == BUILD and
            artifact["workflow_run"]["head_sha"] == SOURCE and
            artifact["digest"] == "sha256:" + ARCHIVE_SHA and
            sha(archive) == ARCHIVE_SHA, "Artifact provenance or digest mismatch")
    out.mkdir(exist_ok=False)
    with zipfile.ZipFile(archive) as z:
        infos = z.infolist()
        require(len(infos) == len(ORIGINAL) and
                {i.filename for i in infos} == ORIGINAL, "Unexpected ZIP contents")
        for i in infos:
            require(not i.is_dir() and ((i.external_attr >> 16) & 0o170000) != 0o120000,
                    "Unexpected ZIP file type")
            (out / i.filename).write_bytes(z.read(i))
    verify_sums(out, ORIGINAL - {"SHA256SUMS"})
    require((out / "SOURCE.txt").read_text().strip() == SOURCE, "Source mismatch")
    require((out / "LICENSE").read_bytes() == (evidence / "LICENSE").read_bytes(),
            "License differs from exact source")
    measured = json.loads(subprocess.check_output(
        ["python3", "scripts/verify_rc3_apk_variants.py",
         str(out / "matrixchat-private-lab.apk"),
         str(out / "matrixchat-private-lab-arm64.apk")], text=True))
    require(measured == read_json(out / "APK-VARIANTS.json"), "APK report mismatch")
    status = pr["conclusion"] if pr["status"] == "completed" else pr["status"]
    release = {
        "project": "MatrixChat", "tag": TAG, "source_commit": SOURCE,
        "channel": "experimental-android-lab", "production_approved": False,
        "build_run": BUILD, "build_artifact": ARTIFACT, "pr_run": PR,
        "pr_status_at_assembly": status, "firebase": False,
        "signing": "ephemeral debug", "physical_arm64_install_verified": False,
        "artifacts": [{"file": name, "bytes": (out / name).stat().st_size,
                       "sha256": sha(out / name)} for name in sorted(APKS)],
    }
    (out / "RELEASE.json").write_text(json.dumps(release, indent=2) + "\n")
    notes = f"""# MatrixChat {TAG} — experimental Android lab

**Not a stable release. Disposable accounts and synthetic data only.**

- Standalone ARM64 and Universal APKs, built from source `{SOURCE}`.
- Private PSK is experimental. No independent security certification.
- Both APKs passed package, certificate and ABI checks; Universal passed
  emulator smoke testing. Physical ARM64 install/upgrade is not verified.
- FCM is not included. Ephemeral debug signing and isolated package
  `com.msmsofts.matrixchat.mixed.lab` do not provide an upgrade path for RC.2.
  Never uninstall an existing app containing user data to install this lab.
- A previous Argon2 worker crash was observed; rerun and concurrent unlock
  tests passed, but the root cause has not been established.
- Android-only release assets; no new desktop or iOS distribution is included.

Build: https://github.com/{REPO}/actions/runs/{BUILD}
Full PR CI: https://github.com/{REPO}/actions/runs/{PR}
PR status at assembly: {status}
Source: https://github.com/{REPO}/tree/{SOURCE}

Verify SHA256SUMS before installing. See RELEASE.json and APK-VARIANTS.json.
License: AGPL-3.0-or-later.
"""
    (out / "RELEASE_NOTES.md").write_text(notes, encoding="utf-8")
    (out / "SHA256SUMS").write_text("".join(
        f"{sha(out / name)}  {name}\n" for name in sorted(PAYLOAD - {"SHA256SUMS"})))
    verify_payload(out)


def verify_payload(root):
    require({p.name for p in root.iterdir()} == PAYLOAD and
            all(p.is_file() and not p.is_symlink() for p in root.iterdir()),
            "Unexpected release payload")
    hashes = verify_sums(root, PAYLOAD - {"SHA256SUMS"})
    manifest = read_json(root / "RELEASE.json")
    require(manifest["tag"] == TAG and manifest["source_commit"] == SOURCE and
            manifest["production_approved"] is False and
            manifest["channel"] == "experimental-android-lab" and
            manifest["build_run"] == BUILD and manifest["build_artifact"] == ARTIFACT,
            "Release manifest mismatch")
    require(len(manifest["artifacts"]) == 2 and
            {a["file"] for a in manifest["artifacts"]} == APKS,
            "Invalid APK inventory")
    for a in manifest["artifacts"]:
        require(a["bytes"] == (root / a["file"]).stat().st_size and
                a["sha256"] == hashes[a["file"]], "APK manifest mismatch")
    return manifest


def gh(*args):
    return subprocess.check_output(["gh", *args], text=True).strip()


def register(root):
    manifest = verify_payload(root)
    require(manifest["pr_status_at_assembly"] == "success", "Full PR CI not green")
    live = json.loads(gh("api", f"repos/{REPO}/actions/runs/{PR}"))
    require(live["head_sha"] == SOURCE and live["status"] == "completed" and
            live["conclusion"] == "success", "Current PR CI not green")
    require(gh("api", f"repos/{REPO}/commits/{SOURCE}", "--jq", ".sha") == SOURCE,
            "Remote source mismatch")
    require(TAG not in gh("api", f"repos/{REPO}/releases", "--paginate",
                          "--jq", ".[].tag_name").splitlines(), "Release already exists")
    require(TAG not in gh("api", f"repos/{REPO}/tags", "--paginate",
                          "--jq", ".[].name").splitlines(), "Tag already exists")
    subprocess.run(["gh", "release", "create", TAG,
                    *[str(p.resolve()) for p in sorted(root.iterdir())],
                    "--repo", REPO, "--target", SOURCE,
                    "--title", "MatrixChat " + TAG + " — experimental Android lab",
                    "--notes-file", str((root / "RELEASE_NOTES.md").resolve()),
                    "--draft", "--prerelease", "--latest=false"], check=True)
    pages = json.loads(gh("api", f"repos/{REPO}/releases", "--paginate", "--slurp"))
    matches = [r for page in pages for r in page if r["tag_name"] == TAG]
    require(len(matches) == 1, "Cannot identify draft")
    release = matches[0]
    require(release["draft"] and release["prerelease"] and
            release["target_commitish"] == SOURCE, "Draft metadata mismatch")
    expected = {p.name: (p.stat().st_size, "sha256:" + sha(p)) for p in root.iterdir()}
    actual = {a["name"]: (a["size"], a["digest"]) for a in release["assets"]
              if a["state"] == "uploaded"}
    require(actual == expected and len(release["assets"]) == len(expected),
            "Uploaded draft assets differ")
    print("Verified draft registered; owner publication is required.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("payload", type=Path)
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--create-draft", action="store_true")
    args = parser.parse_args()
    if args.create_draft:
        register(args.payload)
    elif args.archive and args.evidence:
        assemble(args.archive, args.evidence, args.payload)
    else:
        verify_payload(args.payload)
