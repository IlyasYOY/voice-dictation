import copy
import hashlib
import importlib.util
from pathlib import Path
import plistlib
import re
import stat
import tempfile
import unittest
import warnings
import zipfile

spec = importlib.util.spec_from_file_location("release", Path(__file__).parents[1] / "prepare-release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

SHA = "a" * 40
RUN = 123
ATTEMPT = 2
ARTIFACT = 456
OUTER = "b" * 64


class ProvenanceTest(unittest.TestCase):
    def setUp(self):
        repo = {"id": release.REPOSITORY_ID}
        self.run = dict(id=RUN, run_attempt=ATTEMPT, path=".github/workflows/macos.yml",
                        event="push", head_branch="main", head_sha=SHA, status="completed",
                        conclusion="success", repository=repo.copy(), head_repository=repo.copy())
        self.jobs = {"jobs": [dict(name=name, run_id=RUN, head_sha=SHA, status="completed", conclusion="success")
                             for name in release.CHECK_JOBS], "total_count": len(release.CHECK_JOBS)}
        self.item = dict(id=ARTIFACT, name=release.ARTIFACT_PREFIX + SHA, expired=False, size_in_bytes=100,
                         digest="sha256:" + OUTER,
                         workflow_run=dict(id=RUN, head_sha=SHA, head_branch="main",
                                           repository_id=release.REPOSITORY_ID,
                                           head_repository_id=release.REPOSITORY_ID))
        self.artifacts = {"total_count": 1, "artifacts": [self.item]}

    def select(self):
        return release.select_artifact(self.run, self.jobs, self.artifacts, RUN, SHA, ATTEMPT)

    def test_exact_successful_main(self):
        self.assertEqual(self.select(), (ARTIFACT, OUTER))

    def test_refuse_wrong_run(self):
        for key, value in [("id", 999), ("run_attempt", 1), ("path", "other.yml"),
                           ("event", "workflow_dispatch"), ("head_branch", "feature"),
                           ("head_sha", "c" * 40), ("conclusion", "failure"),
                           ("status", "queued"), ("repository", {"id": 1}),
                           ("head_repository", {"id": 1})]:
            with self.subTest(key=key):
                old = self.run[key]
                self.run[key] = value
                with self.assertRaises(ValueError):
                    self.select()
                self.run[key] = old

    def test_refuse_missing_or_failed_signing(self):
        for job in self.jobs["jobs"]:
            with self.subTest(job=job["name"]):
                job["conclusion"] = "skipped"
                with self.assertRaises(ValueError):
                    self.select()
                job["conclusion"] = "success"
        self.jobs["jobs"].pop()
        with self.assertRaises(ValueError):
            self.select()

    def test_refuse_bad_artifact(self):
        for key, value in [("expired", True), ("digest", "missing"),
                           ("size_in_bytes", release.MAX_OUTER_BYTES + 1), ("id", 0),
                           ("name", "unsigned"), ("workflow_run", {"id": 999})]:
            with self.subTest(key=key):
                self.artifacts["artifacts"] = [dict(self.item, **{key: value})]
                with self.assertRaises(ValueError):
                    self.select()
        self.artifacts["artifacts"] = [self.item, copy.deepcopy(self.item)]
        self.artifacts["total_count"] = 2
        with self.assertRaises(ValueError):
            self.select()

    def test_incomplete_artifacts_fail_closed(self):
        self.artifacts["total_count"] = 101
        with self.assertRaises(ValueError):
            self.select()


class ReleaseFilesTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.archive = self.base / "outer.zip"
        self.dest = self.base / "payload"
        self.image = b"synthetic image bytes"
        self.digest = hashlib.sha256(self.image).hexdigest()
        self.sums = f"{self.digest}  {release.DMG}\n".encode()

    def zip(self, members):
        with zipfile.ZipFile(self.archive, "w") as out:
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                for name, content in members:
                    out.writestr(name, content)

    def unpack(self):
        return release.extract(self.archive, self.dest, release.sha256(self.archive))

    def test_extract_checksum_and_cask(self):
        self.zip([(release.DMG, self.image), (release.SUMS, self.sums)])
        self.assertEqual(self.unpack(), self.digest)
        self.assertEqual((self.dest / release.DMG).read_bytes(), self.image)
        self.assertEqual((self.dest / release.SUMS).read_bytes(), self.sums)
        cask = release.render_cask("0.1.1", self.digest)
        self.assertIn('version "0.1.1"', cask)
        self.assertIn(f'sha256 "{self.digest}"', cask)
        self.assertIn('macos-v#{version}', cask)
        self.assertIn('app "Voice Dictation.app"', cask)
        self.assertNotIn("zap", cask)
        self.assertNotIn("postflight", cask)
        self.assertNotIn("no_check", cask)

    def test_outer_digest_must_match(self):
        self.zip([(release.DMG, self.image), (release.SUMS, self.sums)])
        with self.assertRaises(ValueError):
            release.extract(self.archive, self.dest, OUTER)
        self.assertFalse(self.dest.exists())

    def test_bad_inner_digest_cleans_new_directory(self):
        self.zip([(release.DMG, b"wrong"), (release.SUMS, self.sums)])
        with self.assertRaises(ValueError):
            self.unpack()
        self.assertFalse(self.dest.exists())

    def test_unsafe_members_and_duplicates(self):
        link = zipfile.ZipInfo(release.DMG)
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for members in [
            [("../" + release.DMG, self.image), (release.SUMS, self.sums)],
            [(release.DMG, self.image), (release.SUMS, self.sums), ("extra", b"x")],
            [(release.DMG, self.image), (release.DMG, self.image)],
            [(link, b"target"), (release.SUMS, self.sums)],
            [(release.DMG, self.image), (release.SUMS, b"x" * 257)],
        ]:
            with self.subTest(members=members):
                self.zip(members)
                with self.assertRaises(ValueError):
                    self.unpack()
                self.assertFalse(self.dest.exists())

    def test_existing_destination_is_never_modified(self):
        self.zip([(release.DMG, self.image), (release.SUMS, self.sums)])
        self.dest.mkdir()
        item = self.dest / "existing"
        item.write_text("preserve")
        with self.assertRaises(FileExistsError):
            self.unpack()
        self.assertEqual(item.read_text(), "preserve")

    def test_invalid_version_or_checksum(self):
        for version in ["1", "1.0.0-rc.1", "01.0.0", "1.0.0\n"]:
            with self.subTest(version=version), self.assertRaises(ValueError):
                release.render_cask(version, self.digest)
        with self.assertRaises(ValueError):
            release.render_cask("0.1.1", "no_check")

    def test_exact_bundle_version(self):
        info = self.base / "Info.plist"
        plist = dict(CFBundleIdentifier=release.BUNDLE_ID, CFBundleExecutable="VoiceDictation",
                     CFBundleShortVersionString="0.1.1", CFBundleVersion="2")
        info.write_bytes(plistlib.dumps(plist))
        self.assertEqual(release.read_version(info, "0.1.1"), "2")
        with self.assertRaises(ValueError):
            release.read_version(info, "0.1.2")
        plist["CFBundleVersion"] = "0"
        info.write_bytes(plistlib.dumps(plist))
        with self.assertRaises(ValueError):
            release.read_version(info, "0.1.1")


class PublishedCaskTest(unittest.TestCase):
    def test_tracked_cask_matches_generator(self):
        cask = (Path(__file__).parents[2] / "Casks" / "voice-dictation.rb").read_text()
        version = re.search(r'^  version "(\d+\.\d+\.\d+)"$', cask, re.MULTILINE)
        digest = re.search(r'^  sha256 "([0-9a-f]{64})"$', cask, re.MULTILINE)
        self.assertIsNotNone(version)
        self.assertIsNotNone(digest)
        self.assertEqual(cask, release.render_cask(version.group(1), digest.group(1)))


if __name__ == "__main__":
    unittest.main()
