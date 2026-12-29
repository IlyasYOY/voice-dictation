"""Exercise the publication controller without network or GitHub credentials."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

MACOS = Path(__file__).parents[1]
DMG = "Voice-Dictation-macOS-arm64.dmg"
VERSION = plistlib.loads((MACOS / "Info.plist").read_bytes())["CFBundleShortVersionString"]
SHA = "e" * 40
STUB = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
root = Path(os.environ["STUB_ROOT"])
case = os.environ["STUB_CASE"]
tag = "macos-v" + os.environ["VERSION"]
sha = os.environ["GITHUB_SHA"]
with (root / "calls.jsonl").open("a") as log:
    log.write(json.dumps(args) + "\\n")
if args[0] == "api":
    path = args[1]
    if "/git/matching-refs/" in path:
        print(json.dumps([{"ref": "refs/tags/" + tag}] if case == "existing-tag" else []))
    elif "/releases?" in path:
        if case == "existing-draft":
            print("42")
    elif path.endswith("/releases/latest"):
        print(json.dumps({"tag_name": "v0.19.99"}))
    elif path.endswith("/releases/42"):
        drafted = not (root / "published").exists()
        digest = os.environ["DMG_SHA"] if case != "bad-asset" else "0" * 64
        print(json.dumps({"draft": drafted, "prerelease": False, "tag_name": tag,
                          "target_commitish": sha,
                          "assets": [
                              {"name": "Voice-Dictation-macOS-arm64.dmg", "state": "uploaded", "digest": "sha256:" + digest},
                              {"name": "SHA256SUMS", "state": "uploaded", "digest": "sha256:" + os.environ["STUB_SUMS_SHA"]},
                          ]}))
    elif path.endswith("/git/ref/heads/main"):
        advanced = case == "stale" or (case == "interleaved" and (root / "created").exists())
        print(json.dumps({"object": {"type": "commit", "sha": "a" * 40 if advanced else sha}}))
    elif "/git/ref/tags/" in path:
        print(json.dumps({"object": {"type": "commit", "sha": sha}}))
    else:
        raise SystemExit("unexpected API endpoint")
elif args[:2] == ["release", "create"]:
    assert args[2] == tag and "--draft" in args and "--latest=false" in args
    assert args[args.index("--target") + 1] == sha
    (root / "created").touch()
elif args[:2] == ["release", "view"]:
    assert (root / "created").exists()
    print("42")
elif args[:2] == ["release", "edit"]:
    assert args[2] == tag and "--draft=false" in args and "--latest=false" in args
    (root / "published").touch()
else:
    raise SystemExit("unexpected command")
'''


@unittest.skipUnless(shutil.which("jq"), "jq is required by the publication controller")
class PublishTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.payload = self.root / "payload"
        self.payload.mkdir()
        image = b"fake signed DMG bytes"
        digest = hashlib.sha256(image).hexdigest()
        sums = f"{digest}  {DMG}\n".encode()
        (self.payload / DMG).write_bytes(image)
        (self.payload / "SHA256SUMS").write_bytes(sums)
        stub = self.root / "gh"
        stub.write_text(STUB)
        stub.chmod(0o700)
        self.env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                        GH_TOKEN="fake-do-not-use-outside-fixture", GITHUB_REPOSITORY="IlyasYOY/voice-dictation",
                        GITHUB_REF="refs/heads/main", GITHUB_SHA=SHA, VERSION=VERSION, DMG_SHA=digest,
                        SOURCE_RUN_ID="123", STUB_ROOT=str(self.root),
                        STUB_SUMS_SHA=hashlib.sha256(sums).hexdigest())

    def invoke(self, case, **overrides):
        return subprocess.run(["bash", str(MACOS / "publish-release.sh"), str(self.payload)],
                              env=dict(self.env, STUB_CASE=case, **overrides),
                              capture_output=True, text=True, timeout=10)

    def test_verified_draft_is_published(self):
        proc = self.invoke("success")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertTrue((self.root / "published").exists())
        calls = [json.loads(line) for line in (self.root / "calls.jsonl").read_text().splitlines()]
        self.assertEqual(sum(c[:2] == ["release", "create"] for c in calls), 1)
        self.assertEqual(sum(c[:2] == ["release", "edit"] for c in calls), 1)

    def test_main_advanced_before_draft(self):
        self.assertNotEqual(self.invoke("stale").returncode, 0)
        self.assertFalse((self.root / "created").exists())

    def test_main_advanced_during_upload(self):
        self.assertNotEqual(self.invoke("interleaved").returncode, 0)
        self.assertTrue((self.root / "created").exists())
        self.assertFalse((self.root / "published").exists())

    def test_refuse_existing_tag(self):
        self.assertNotEqual(self.invoke("existing-tag").returncode, 0)
        self.assertFalse((self.root / "created").exists())

    def test_refuse_existing_draft(self):
        self.assertNotEqual(self.invoke("existing-draft").returncode, 0)
        self.assertFalse((self.root / "created").exists())

    def test_invalid_uploaded_digest_leaves_draft_unpublished(self):
        self.assertNotEqual(self.invoke("bad-asset").returncode, 0)
        self.assertTrue((self.root / "created").exists())
        self.assertFalse((self.root / "published").exists())

    def test_wrong_ref_and_wrong_digest_rejected_before_api(self):
        for overrides in [{"GITHUB_REF": "refs/heads/feature"}, {"DMG_SHA": "0" * 64}]:
            with self.subTest(overrides=overrides):
                self.assertNotEqual(self.invoke("success", **overrides).returncode, 0)
                self.assertFalse((self.root / "calls.jsonl").exists())


if __name__ == "__main__":
    unittest.main()
