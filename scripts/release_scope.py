# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Explicit scope for an RC with unassigned Apple runner cancellations."""
BUILD_JOBS = {
    "preflight", "android", "windows", "linux (x64, ubuntu-26.04)",
    "linux (arm64, ubuntu-26.04-arm)", "macos", "web", "ios",
}
PR_JOBS = {
    "code_tests", "flutter_tests", "build_debug_windows",
    "integration_test (34)", "build_debug_ios", "build_debug_linux (x64)",
    "build_debug_linux (arm64)", "build_debug_macos", "build_debug_web",
    "build_debug_apk",
}
DEFER_BUILD = {"ios"}
DEFER_PR = {"build_debug_ios", "build_debug_macos"}

def validate_jobs(payload, run, required, deferred):
    jobs = payload["jobs"]
    if payload["total_count"] != len(jobs) or len(jobs) != len(required):
        raise ValueError("Incomplete or unexpected job inventory")
    if {j["name"] for j in jobs} != required:
        raise ValueError("Unexpected job names")
    results = {}
    for j in jobs:
        name = j["name"]
        if (j["run_id"] != run["id"] or j["head_sha"] != run["head_sha"]
                or j["status"] != "completed"):
            raise ValueError("Job/source mismatch or incomplete job: " + name)
        outcome = j["conclusion"]
        if outcome != "success":
            if not (name in deferred and outcome == "cancelled"
                    and j.get("runner_id") == 0 and not j.get("runner_name")
                    and not j.get("steps")):
                raise ValueError("Required job did not pass: " + name)
        results[name] = {"conclusion": outcome, "url": j["html_url"]}
    return results

def scoped_results(build_jobs, pr_jobs, build_run, pr_run):
    for run in (build_run, pr_run):
        if run["conclusion"] not in ("success", "failure", "cancelled"):
            raise ValueError("Unexpected workflow conclusion")
    return {
        "build": validate_jobs(build_jobs, build_run, BUILD_JOBS, DEFER_BUILD),
        "pr": validate_jobs(pr_jobs, pr_run, PR_JOBS, DEFER_PR),
    }

def validate_record(record):
    for key, names, deferred in (("build", BUILD_JOBS, DEFER_BUILD),
                                 ("pr", PR_JOBS, DEFER_PR)):
        rows = record[key]
        if set(rows) != names:
            raise ValueError("Incomplete recorded job inventory")
        for name, row in rows.items():
            outcome = row["conclusion"]
            if outcome != "success" and not (name in deferred and outcome == "cancelled"):
                raise ValueError("Required recorded job failed: " + name)
