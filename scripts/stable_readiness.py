# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Read-only readiness evidence; never a production release approval."""
import argparse
import json
from pathlib import Path
import re
import subprocess

REPO = "MSMSofts/matrixchat"
WORKFLOWS = {
    "platform_candidates": "MatrixChat Platform Candidates",
    "dedicated_security": "MatrixChat Security Checks",
    "full_pr": "Pull Request Workflow",
}
MANUAL = {
    "production_signing": "Owner-provisioned Android, Apple and Windows signing; verified signed outputs",
    "native_migration": "Independent native identities, isolated storage and tested non-destructive migration",
    "device_interop": "Physical-device, cross-client encrypted messaging, attachment and RTC acceptance evidence",
    "independent_review": "Independent security audit, fixes and retest",
    "provenance": "Verified provenance of exact production binaries and independent build review",
    "service_privacy": "Independent service configuration, push delivery and privacy/terms review",
}

def gh(path):
    return json.loads(subprocess.check_output(
        ["gh", "api", "repos/" + REPO + "/" + path], text=True
    ))

def evaluate(commit, branch, runs, get_jobs):
    evidence = {}
    blockers = []
    for key, workflow in WORKFLOWS.items():
        matches = [
            run for run in runs
            if run.get("name") == workflow
            and run.get("head_sha") == commit
            and (run.get("head_repository") or {}).get("full_name") == REPO
        ]
        if not matches:
            evidence[key] = {"status": "missing"}
            blockers.append(key)
            continue
        run = max(matches, key=lambda x: (x["id"], x.get("run_attempt", 1)))
        result = {
            "id": run["id"], "attempt": run.get("run_attempt"),
            "status": run["status"], "conclusion": run.get("conclusion"),
            "url": run["html_url"],
        }
        passed = run["status"] == "completed" and run["conclusion"] == "success"
        if key == "full_pr":
            jobs = get_jobs(run["id"])
            integration = [j for j in jobs if j["name"].startswith("integration_test")]
            result["integration"] = [
                {"id": j["id"], "status": j["status"], "conclusion": j.get("conclusion")}
                for j in integration
            ]
            if not integration or not all(
                j["status"] == "completed" and j.get("conclusion") == "success"
                for j in integration
            ):
                blockers.append("android_integration")
                passed = False
        evidence[key] = result
        if not passed:
            blockers.append(key)
    if branch != "main":
        blockers.append("reviewed_main")
    # There is no production signing pipeline/independent evidence validator
    # yet. Never treat a candidate or a hand-edited boolean as certification.
    blockers.extend(MANUAL)
    return {
        "schema": 1, "source_commit": commit, "branch": branch,
        "ci_evidence": evidence, "manual_gates": MANUAL,
        "blockers": blockers, "production_approved": False,
        "scope": "Readiness evidence only; not an audit or signing attestation",
    }

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("commit")
    parser.add_argument("branch")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--report-only", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-f0-9]{40}", args.commit):
        raise SystemExit("Expected exact commit")
    runs = gh("actions/runs?head_sha=" + args.commit + "&per_page=100")
    if runs["total_count"] > len(runs["workflow_runs"]):
        raise SystemExit("Incomplete run listing; inspect pagination")
    def jobs(run_id):
        result = gh(f"actions/runs/{run_id}/jobs?per_page=100")
        if result["total_count"] > len(result["jobs"]):
            raise SystemExit("Incomplete job listing")
        return result["jobs"]
    report = evaluate(args.commit, args.branch, runs["workflow_runs"], jobs)
    args.out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report, indent=2))
    if not args.report_only:
        raise SystemExit("Stable release blocked: production evidence not established")

if __name__ == "__main__":
    main()
