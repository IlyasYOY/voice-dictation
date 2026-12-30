"""Offline routing tests. Exercise the same planner and gate scripts as Actions."""

import itertools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest
from unittest.mock import patch

import ci

ROOT = Path(__file__).resolve().parent
BASE, HEAD, MERGE = (c * 40 for c in "abc")
PUSH = {"before": BASE, "after": HEAD}
PR = {"pull_request": {"base": {"sha": BASE}, "head": {"sha": HEAD}}}
CLIENTS = ("android", "macos")


class RoutingTest(unittest.TestCase):
    def setUp(self):
        quiet = patch("builtins.print")
        quiet.start()
        self.addCleanup(quiet.stop)

    def plans(self, files, event="push", payload=PUSH, sha=HEAD):
        with patch.object(ci, "git", return_value=HEAD.encode()), patch.object(ci, "diff", return_value=set(files)):
            return tuple(ci.plan(client, event, payload, sha) for client in CLIENTS)

    def test_dependencies(self):
        self.assertEqual(self.plans([b"macos/Info.plist"]), ("skip", "test"))
        self.assertEqual(self.plans([b"macos/Sources/X.swift", ci.CASK]), ("skip", "test"))
        self.assertEqual(self.plans([ci.CASK]), ("skip", "skip"))
        self.assertEqual(self.plans([b"android/app/ui.kt"]), ("test", "skip"))
        self.assertEqual(self.plans([b"android/app/ui.kt", ci.CASK]), ("test", "test"))
        self.assertEqual(self.plans([b"android/ui.kt", b"macos/Tool.swift"]), ("test", "test"))
        for path in [b".github/workflows/macos.yml", b".github/ci.py", b"LICENSE",
                     b"android/native/Sources/CTiny/CTiny.c", b"android/native/build.sh", b"android/app/src/main/assets/licenses/Silero-MIT.txt",
                     b"THIRD_PARTY_NOTICES.md", b"release/controller.py", b"unknown", *ci.REFERENCE]:
            with self.subTest(path=path):
                self.assertEqual(self.plans([path]), ("test", "test"))

    def test_uncertain_or_manual(self):
        for event, payload in [
            ("workflow_dispatch", {}), ("other", {}), ("push", {}),
            ("push", dict(PUSH, before="0" * 40)), ("push", dict(PUSH, before="--stat")),
            ("push", dict(PUSH, after=BASE)), ("merge_group", {"merge_group": {"head_sha": BASE, "base_sha": HEAD}}),
        ]:
            self.assertEqual(self.plans([b"android/file"], event, payload), ("test", "test"))
        self.assertEqual(self.plans([b"android/file"], sha=BASE), ("test", "test"))
        for raw in [b"", b"android/incomplete", subprocess.CalledProcessError(128, "git")]:
            with patch.object(ci, "git", side_effect=[HEAD.encode(), raw]):
                self.assertEqual(ci.plan("macos", "push", PUSH, HEAD), "test")

    def test_pr_includes_actual_merge_and_rejects_ambiguous_ancestry(self):
        parents = f"{BASE} {HEAD}".encode()
        for actual, expected in [(b"android/new", "skip"), (b"macos/new", "test")]:
            with patch.object(ci, "git", side_effect=[
                MERGE.encode(), parents, BASE.encode(), b"android/old\0", actual + b"\0",
            ]):
                self.assertEqual(ci.plan("macos", "pull_request", PR, MERGE), expected)
        for responses in [[MERGE.encode(), HEAD.encode()], [MERGE.encode(), parents, f"{BASE}\n{HEAD}".encode()]]:
            with patch.object(ci, "git", side_effect=responses):
                self.assertEqual(ci.plan("macos", "pull_request", PR, MERGE), "test")

    def test_cli_push_range_rename_deletion_and_merge_group(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)

            def git(*args):
                return subprocess.check_output([
                    "git", "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                    "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", *args,
                ], cwd=root, text=True).strip()

            def snapshot():
                git("add", "-A")
                git("commit", "-qm", "fixture")
                return git("rev-parse", "HEAD")

            def route(event, payload, expected):
                with tempfile.TemporaryDirectory() as files:
                    source, output = Path(files) / "event", Path(files) / "output"
                    source.write_text(json.dumps(payload))
                    for client in CLIENTS:
                        subprocess.run([sys.executable, ROOT / "ci.py", client], check=True, cwd=root,
                                       capture_output=True, env=dict(os.environ, GITHUB_EVENT_NAME=event,
                                       GITHUB_SHA=git("rev-parse", "HEAD"), GITHUB_EVENT_PATH=str(source),
                                       GITHUB_OUTPUT=str(output)))
                    self.assertEqual(output.read_text().splitlines(), ["plan=" + p for p in expected])

            git("init", "-q", "--object-format=sha1")
            (root / "android").mkdir()
            (root / "macos").mkdir()
            android, mac = root / "android/odd\nname", root / "macos/file"
            android.write_text("fixture")
            first = snapshot()
            android.rename(mac)
            second = snapshot()
            route("push", {"before": first, "after": second}, ("test", "test"))
            mac.unlink()
            third = snapshot()
            route("merge_group", {"merge_group": {"base_sha": second, "head_sha": third}}, ("skip", "test"))
            android.write_text("fixture2")
            last = snapshot()
            route("push", {"before": second, "after": last}, ("test", "test"))
            route("push", {"before": third, "after": last}, ("test", "skip"))
            route("workflow_dispatch", {}, ("test", "test"))
            git("checkout", "-qb", "base", third)
            (root / "README.md").write_text("base only")
            base = snapshot()
            git("merge", "--no-ff", "-qm", "fixture merge", last)
            route("pull_request", {"pull_request": {"base": {"sha": base}, "head": {"sha": last}}},
                  ("test", "skip"))


class WorkflowTest(unittest.TestCase):
    def test_stable_gates(self):
        results = ["success", "skipped", "failure", "cancelled", ""]
        for client, name in zip(CLIENTS, ("Build, lint and unit tests", "macOS build and tests")):
            workflow = (ROOT / "workflows" / (client + ".yml")).read_text()
            self.assertNotIn("paths:", workflow)
            self.assertIn("  merge_group:", workflow)
            gate = workflow.split("\n  verify:\n")[1].split("\n  sign:")[0]
            self.assertIn(f"name: {name}\n    needs: [route, check]\n    if: always()", gate)
            self.assertIn("- if: cancelled()\n        run: exit 1", gate)
            script = textwrap.dedent(gate.split("run: |\n")[1].split("      - if:")[0])
            for route, plan, check in itertools.product(results, ["skip", "test", "release", "?", ""], results):
                proc = subprocess.run(["bash", "-e", "-c", script], capture_output=True,
                                      env=dict(ROUTE=route, PLAN=plan, CHECK=check))
                expected = route == "success" and (
                    (plan == "skip" and check == "skipped") or
                    (check == "success" and (plan == "test" or (client == "macos" and plan == "release"))))
                self.assertEqual(proc.returncode == 0, expected, (client, route, plan, check))

    def test_signing_is_only_for_trusted_release_pushes(self):
        workflow = (ROOT / "workflows/macos.yml").read_text()
        candidate = workflow.split("      - id: candidate")[1].split("  check:")[0]
        sign = workflow.split("\n  sign:")[1].split("\n  disk-image:")[0]
        for job in (candidate, sign):
            for guard in ["github.event_name == 'push'", "github.ref == 'refs/heads/main'",
                          "github.event.after == github.sha", "github.repository_id == '1438924211'",
                          "github.repository_owner_id == '18665585'",
                          "github.repository == 'IlyasYOY/voice-dictation'", "github.event.repository.private == false",
                          "vars.MACOS_SIGNING_ENABLED == 'true'"]:
                self.assertIn(guard, job)
        self.assertIn("steps.paths.outputs.plan == 'test' ||", candidate)
        self.assertIn("github.run_attempt > 1 && github.triggering_actor == github.repository_owner", candidate)
        self.assertIn("needs: [route, check, verify]", sign)
        self.assertIn("needs.route.outputs.plan == 'release'", sign)
        self.assertEqual(workflow.count('candidate --require-version "$VERSION"'), 2)
