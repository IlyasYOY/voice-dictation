import contextlib
import io
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import ci_scope
import macos_release_needed as release
import retry_macos as retry

BASE, HEAD, MERGE = (x * 40 for x in "abc")


class ScopeTests(unittest.TestCase):
    def test_platforms(self):
        for path, expected in {
            b"docs/guide.md": (False, False),
            b"android/README.md": (False, False),
            b"android/app/A.kt": (True, False),
            b"release/controller.py": (True, False),
            b"macos/Info.plist": (False, True),
            b"macos/File.swift": (False, True),
            b"android/audio/VoiceLevels.kt": (True, True),
            b"android/audio/CurrentGeometry.kt": (True, True),
            b"THIRD_PARTY_NOTICES.md": (True, True),
            b"LICENSE": (True, True),
            b"Casks/voice-dictation.rb": (True, True),
            b".github/workflows/android.yml": (True, True),
            b"unknown": (True, True),
        }.items():
            with self.subTest(path=path):
                self.assertEqual(ci_scope.classify({path}), expected)
        self.assertEqual(ci_scope.classify(set()), (True, True))

    def test_full_nul_diff_including_removal_and_merge_result(self):
        names = b"".join(f"docs/{i}.md\0".encode() for i in range(310))
        with patch("ci_scope.subprocess.check_output", side_effect=[
                f"{BASE} {HEAD}\n".encode(), BASE.encode(),
                names + b"android/old\nname.kt\0", b"macos/new.swift\0"]) as git:
            paths = ci_scope.changed(BASE, HEAD, MERGE)
        self.assertEqual(len(paths), 312)
        self.assertEqual(ci_scope.classify(paths), (True, True))
        self.assertIn("--no-renames", git.call_args.args[0])

    def test_incomplete_history_and_ambiguous_merge(self):
        for replies in [[HEAD.encode()], [f"{BASE} {HEAD}".encode(), b"x y"],
                        [f"{BASE} {HEAD}".encode(), BASE.encode(), b"docs/partial.md"]]:
            with patch("ci_scope.subprocess.check_output", side_effect=replies):
                with self.assertRaises(ValueError):
                    ci_scope.changed(BASE, HEAD, MERGE)


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.anchor = dict(tag_name="macos-v0.1.3", target_commitish=BASE, draft=False, prerelease=False)
        self.changes = [HEAD]
        self.tip = MERGE
        self.tags = []
        self.revisions = {BASE: ((0, 1, 3), 4), HEAD + "^1": ((0, 1, 3), 4),
                          HEAD: ((0, 1, 4), 5), MERGE: ((0, 1, 4), 5)}
        for key, handler in (("api", self.api), ("git", self.git),
                             ("version_at", self.revisions.__getitem__)):
            p = patch.object(release, key, side_effect=handler)
            p.start()
            self.addCleanup(p.stop)
        p = patch.object(release, "owner_merge")
        self.approved = p.start()
        self.addCleanup(p.stop)

    def api(self, path, pages=False):
        if path.startswith("releases?"):
            self.assertTrue(pages)
            return [self.anchor, {"tag_name": "v0.20.0"}]
        if path.startswith("git/ref/tags/"):
            return {"object": {"type": "commit", "sha": BASE}}
        if path.startswith("git/matching-refs/"):
            return self.tags
        self.assertEqual(path, "git/ref/heads/main")
        return {"object": {"sha": self.tip}}

    def git(self, *args):
        if args[0] == "rev-parse":
            return MERGE.encode()
        self.assertEqual(args[:2], ("rev-list", "--first-parent"))
        return "\n".join(self.changes if "--" in args else [MERGE, HEAD, BASE]).encode()

    def test_unrelated_merge_catches_pending_bump(self):
        self.assertTrue(release.needed(MERGE))
        self.assertEqual([c.args[0] for c in self.approved.call_args_list], [HEAD, MERGE])

    def test_published_version_skips_even_if_cask_lags(self):
        self.changes = []
        self.revisions[MERGE] = self.revisions[BASE]
        self.assertFalse(release.needed(MERGE))
        self.approved.assert_not_called()

    def test_no_signing_for_ambiguous_history(self):
        for current in [((0, 1, 2), 5), ((0, 1, 4), 4), ((0, 1, 3), 5)]:
            self.revisions[MERGE] = current
            with self.assertRaises(ValueError):
                release.needed(MERGE)

    def test_draft_tag_or_stale_head(self):
        self.anchor["draft"] = True
        with self.assertRaises(ValueError):
            release.needed(MERGE)
        self.anchor["draft"] = False
        self.tags = [{"ref": "refs/tags/macos-v0.1.4"}]
        with self.assertRaises(ValueError):
            release.needed(MERGE)
        self.tags = []
        self.tip = HEAD
        with self.assertRaises(ValueError):
            release.needed(MERGE)

    def test_multiple_bumps_or_unapproved_merge(self):
        self.revisions[MERGE + "^1"] = self.revisions[HEAD]
        self.revisions[MERGE] = ((0, 1, 5), 6)
        self.changes.append(MERGE)
        with self.assertRaises(ValueError):
            release.needed(MERGE)
        self.changes = [HEAD]
        self.approved.side_effect = ValueError
        with self.assertRaises(ValueError):
            release.needed(MERGE)


class RetryTests(unittest.TestCase):
    def setUp(self):
        self.pr = dict(number=7, state="open", merged=False,
                       base=dict(sha=BASE, ref="main", repo=dict(id=retry.REPO_ID)),
                       head=dict(sha=HEAD, ref="update", repo=dict(id=123)))
        self.run = dict(repository=dict(id=retry.REPO_ID), workflow_id=retry.WORKFLOW,
                        path=retry.PATH, event="pull_request", status="completed", conclusion="failure",
                        run_attempt=1, pull_requests=[dict(number=7, head=dict(sha=HEAD), base=dict(sha=BASE))],
                        id=88, head_sha=HEAD, head_branch="update", head_repository=dict(id=123), run_number=9)
        self.job = dict(name=retry.BUILD, labels=["macos-26"], status="completed", conclusion="cancelled",
                        runner_id=0, steps=[], run_id=88, run_attempt=1, head_sha=HEAD, id=400)
        self.annotations = [dict(message=retry.NO_RUNNER)]
        self.runs = [self.run]
        self.latest = self.run
        for target, name in (("api", "get"), ("time.sleep", "delay"), ("subprocess.run", "post")):
            p = patch("retry_macos." + target)
            setattr(self, name, p.start())
            self.addCleanup(p.stop)
        self.get.side_effect = self.api
        output = contextlib.redirect_stdout(io.StringIO())
        output.__enter__()
        self.addCleanup(output.__exit__, None, None, None)

    def api(self, path):
        if path.startswith("actions/runs/88/attempts/1/jobs"):
            return dict(total_count=2, jobs=[self.job, dict(conclusion="skipped")])
        if path.startswith("check-runs/400/annotations"):
            return self.annotations
        if path == "pulls/7":
            return self.pr
        if path.startswith("actions/workflows/"):
            return dict(total_count=len(self.runs), workflow_runs=self.runs)
        self.assertEqual(path, "actions/runs/88")
        return self.latest

    def test_one_post_and_no_duplicate_after_attempt_advanced(self):
        retry.retry(self.run)
        self.delay.assert_called_once_with(90)
        self.latest = dict(self.run, run_attempt=2)
        retry.retry(self.run)
        self.post.assert_called_once()
        self.assertEqual(self.post.call_args.args[0][-1], f"repos/{retry.REPO}/actions/jobs/400/rerun")

    def test_ineligible_event_performs_no_requests(self):
        for override in [dict(event="push"), dict(event="workflow_dispatch"), dict(run_attempt=2),
                         dict(conclusion="cancelled"), dict(pull_requests=[]), dict(workflow_id=1),
                         dict(repository=dict(id=1)), dict(path="other")]:
            retry.retry(dict(self.run, **override))
        self.get.assert_not_called()
        self.post.assert_not_called()

    def test_uncertain_cancellation_never_retries(self):
        for key, value in [("runner_id", 10), ("steps", [{}]), ("conclusion", "failure"),
                           ("run_id", 99), ("head_sha", BASE), ("labels", ["ubuntu-24.04"])]:
            with patch.dict(self.job, {key: value}):
                retry.retry(self.run)
        self.annotations = [dict(message="Due to capacity constraints")]
        retry.retry(self.run)
        self.post.assert_not_called()

    def test_new_head_base_or_newer_run(self):
        for side in ("head", "base"):
            with patch.dict(self.pr[side], sha=MERGE):
                retry.retry(self.run)
        self.runs.append(dict(id=89, run_number=10))
        retry.retry(self.run)
        self.post.assert_not_called()

    def test_race_during_delay_and_ambiguous_post(self):
        self.delay.side_effect = lambda _: self.pr.update(state="closed")
        retry.retry(self.run)
        self.post.assert_not_called()
        self.pr.update(state="open")
        self.delay.side_effect = None
        self.post.side_effect = subprocess.TimeoutExpired("gh", 30)
        with self.assertRaises(subprocess.TimeoutExpired):
            retry.retry(self.run)
        self.post.assert_called_once()


class WorkflowTests(unittest.TestCase):
    def test_privileged_workflows_do_not_run_pr_code(self):
        workflows = SCRIPTS.parent / "workflows"
        watcher = (workflows / "retry-macos.yml").read_text()
        for forbidden in ["actions/checkout", "download-artifact", "secrets.", "pull_request_target"]:
            self.assertNotIn(forbidden, watcher)
        self.assertIn("github.workflow_sha", watcher)
        self.assertIn("github.event.workflow_run.event == 'pull_request'", watcher)
        probe = (workflows / "ci-comparison.yml").read_text()
        for forbidden in ["upload-artifact", "secrets.", "environment:", "actions: write"]:
            self.assertNotIn(forbidden, probe)

    def test_required_names_and_main_only_signing(self):
        workflows = SCRIPTS.parent / "workflows"
        for file, context in [("android", "Build, lint and unit tests"), ("macos", retry.BUILD)]:
            source = (workflows / f"{file}.yml").read_text()
            self.assertEqual(source.count(f"name: {context}\n"), 1)
            self.assertIn("if: always()", source)
            self.assertIn("needs: classify", source)
            self.assertNotIn("paths:", source)
            self.assertIn("github.event_name", source)
        self.assertIn("needs.release-needed.outputs.needed == 'true'", source)
        self.assertIn("environment:\n      name: macos-main-signing", source)
        self.assertIn("needs: [check, sign]", source)


if __name__ == "__main__":
    unittest.main()
