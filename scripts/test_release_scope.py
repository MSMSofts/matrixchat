# SPDX-FileCopyrightText: 2026 MatrixChat contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
import unittest
from release_scope import BUILD_JOBS, DEFER_BUILD, validate_jobs

class ReleaseScopeTests(unittest.TestCase):
    def setUp(self):
        self.run = {"id": 5, "head_sha": "a" * 40}
        self.payload = {"total_count": len(BUILD_JOBS), "jobs": [
            {"name": name, "run_id": 5, "head_sha": self.run["head_sha"],
             "status": "completed", "conclusion": "cancelled" if name == "ios" else "success",
             "runner_id": 0 if name == "ios" else 1, "runner_name": "",
             "steps": [], "html_url": "https://github.com/MSMSofts/matrixchat/actions/runs/5"}
            for name in BUILD_JOBS]}
    def validate(self):
        return validate_jobs(self.payload, self.run, BUILD_JOBS, DEFER_BUILD)
    def job(self, name):
        return next(j for j in self.payload["jobs"] if j["name"] == name)
    def test_only_unassigned_ios_cancelled(self):
        self.assertEqual(self.validate()["ios"]["conclusion"], "cancelled")
    def test_required_failure(self):
        self.job("android")["conclusion"] = "failure"
        with self.assertRaises(ValueError):
            self.validate()
    def test_ios_real_failure(self):
        self.job("ios")["conclusion"] = "failure"
        with self.assertRaises(ValueError):
            self.validate()
    def test_ios_assigned_cancelled(self):
        self.job("ios")["runner_id"] = 42
        with self.assertRaises(ValueError):
            self.validate()
    def test_missing_job(self):
        self.payload["jobs"].pop()
        with self.assertRaises(ValueError):
            self.validate()
    def test_wrong_commit(self):
        self.job("android")["head_sha"] = "b" * 40
        with self.assertRaises(ValueError):
            self.validate()
