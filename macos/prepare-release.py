#!/usr/bin/env python3
"""Validate a main CI DMG and prepare a pinned Homebrew Cask. Never publish."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import zipfile

REPOSITORY = "IlyasYOY/voice-dictation"
REPOSITORY_ID = 1438924211
BUNDLE_ID = "io.github.ilyasyoy.voicedictation.mac"
DMG = "Voice-Dictation-macOS-arm64.dmg"
SUMS = "SHA256SUMS"
ARTIFACT_PREFIX = "Voice-Dictation-macOS-arm64-local-signed-dmg-"
MAX_DMG_BYTES = 128 * 1024 * 1024
MAX_OUTER_BYTES = MAX_DMG_BYTES + 1024 * 1024
CHECK_JOBS = {"Plan macOS checks", "macOS native verification", "macOS build and tests",
              "Sign macOS archive", "Package and verify macOS disk image"}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def valid_version(version):
    require(isinstance(version, str) and re.fullmatch(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", version),
            "expected a stable macOS major.minor.patch version")
    return version


def read_version(info, expected):
    with info.open("rb") as source:
        plist = plistlib.load(source)
    require(plist.get("CFBundleIdentifier") == BUNDLE_ID, "unexpected bundle identifier")
    require(plist.get("CFBundleExecutable") == "VoiceDictation", "unexpected bundle executable")
    require(plist.get("CFBundleShortVersionString") == valid_version(expected), "bundle version does not match release")
    build = plist.get("CFBundleVersion")
    require(isinstance(build, str) and re.fullmatch(r"[1-9][0-9]*", build), "expected a positive integer build number")
    return build


def api(path, *options):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPOSITORY}/{path}", *options]))


def candidate(info, sha):
    """Called only on the canonical public main push, including retries."""
    require(re.fullmatch("[0-9a-f]{40}", sha) and
            subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip() == sha,
            "unexpected candidate checkout")
    with info.open("rb") as source:
        version = plistlib.load(source)["CFBundleShortVersionString"]
    read_version(info, version)
    target = tuple(map(int, version.split(".")))
    # Android shares this repository and owns releases/latest. Block reuse of
    # any Mac tag (even without a release) and conflicting visible drafts.
    for path, field in (("tags", "name"), ("releases", "tag_name")):
        pages = api(f"{path}?per_page=100", "--paginate", "--slurp")
        require(isinstance(pages, list) and pages, "missing tag or release listing")
        for page in pages:
            require(isinstance(page, list), "invalid tag or release listing")
            for item in page:
                tag = item[field]
                if tag.startswith("macos-v"):
                    previous = valid_version(tag.removeprefix("macos-v"))
                    if tuple(map(int, previous.split("."))) >= target:
                        return None
    main = api("git/ref/heads/main")["object"]
    require(main["type"] == "commit" and re.fullmatch("[0-9a-f]{40}", main["sha"]),
            "invalid main ref")
    return version if main["sha"] == sha else None


def select_artifact(run, jobs, artifacts, run_id, sha, attempt):
    require(re.fullmatch(r"[0-9a-f]{40}", sha), "invalid source SHA")
    require(type(attempt) is int and attempt > 0, "invalid run attempt")
    require(run.get("id") == run_id and run.get("run_attempt") == attempt
            and run.get("path") == ".github/workflows/macos.yml"
            and run.get("event") == "push" and run.get("head_branch") == "main"
            and run.get("head_sha") == sha and run.get("status") == "completed"
            and run.get("conclusion") == "success"
            and run.get("repository", {}).get("id") == REPOSITORY_ID
            and run.get("head_repository", {}).get("id") == REPOSITORY_ID,
            "source is not the exact successful main macOS push run")
    items = jobs.get("jobs", [])
    require(jobs.get("total_count") == len(items), "incomplete job listing")
    for name in CHECK_JOBS:
        matches = [job for job in items if job.get("name") == name]
        require(len(matches) == 1 and matches[0].get("run_id") == run_id
                and matches[0].get("run_attempt") == attempt
                and matches[0].get("head_sha") == sha
                and matches[0].get("status") == "completed" and matches[0].get("conclusion") == "success",
                f"missing successful {name} job")
    entries = artifacts.get("artifacts", [])
    require(artifacts.get("total_count") == len(entries), "incomplete artifact listing")
    # A full rerun can retain the previous attempt's artifacts, even after expiry.
    expected = f"{ARTIFACT_PREFIX}{sha}-attempt-{attempt}"
    matches = [item for item in entries if item.get("name") == expected]
    require(len(matches) == 1, "expected exactly one signed DMG for the current attempt")
    item = matches[0]
    provenance = item.get("workflow_run", {})
    require(item.get("expired") is False and provenance.get("id") == run_id
            and provenance.get("head_sha") == sha and provenance.get("head_branch") == "main"
            and provenance.get("repository_id") == REPOSITORY_ID
            and provenance.get("head_repository_id") == REPOSITORY_ID,
            "expired artifact or unexpected provenance")
    artifact_id, size, digest = item.get("id"), item.get("size_in_bytes"), item.get("digest")
    require(type(artifact_id) is int and artifact_id > 0 and type(size) is int and 0 < size <= MAX_OUTER_BYTES,
            "invalid artifact ID or size")
    require(isinstance(digest, str) and re.fullmatch(r"sha256:[0-9a-f]{64}", digest), "missing artifact digest")
    return artifact_id, digest.removeprefix("sha256:")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_checksum(path):
    require(0 < path.stat().st_size <= 256, "checksum file too large")
    raw = path.read_bytes()
    require(len(raw) <= 256, "checksum file too large")
    match = re.fullmatch(rb"([a-f0-9]{64})  " + re.escape(DMG.encode()) + rb"\n", raw)
    require(match is not None, "expected one canonical DMG checksum")
    return match.group(1).decode("ascii")


def extract(archive, dest, outer_sha):
    require(re.fullmatch(r"[0-9a-f]{64}", outer_sha), "invalid archive digest")
    require(0 < archive.stat().st_size <= MAX_OUTER_BYTES and sha256(archive) == outer_sha,
            "outer artifact size or digest mismatch")
    with zipfile.ZipFile(archive) as data:
        members = data.infolist()
        require(len(members) == 2 and {m.orig_filename for m in members} == {DMG, SUMS},
                "unexpected artifact layout")
        for member in members:
            limit = MAX_DMG_BYTES if member.orig_filename == DMG else 256
            require(member.filename == member.orig_filename and not member.is_dir()
                    and not member.flag_bits & 1
                    and stat.S_IFMT(member.external_attr >> 16) in (0, stat.S_IFREG)
                    and 0 < member.file_size <= limit, "unsafe artifact member")
        dest.mkdir(mode=0o700)
        try:
            for member in members:
                with data.open(member) as source, (dest / member.filename).open("xb") as target:
                    shutil.copyfileobj(source, target)
            digest = parse_checksum(dest / SUMS)
            require(sha256(dest / DMG) == digest, "DMG checksum mismatch")
        except Exception:
            # Only the just-created private directory is removed on failure.
            shutil.rmtree(dest)
            raise
    return digest


def verify_payload(directory, expected):
    require(re.fullmatch(r"[0-9a-f]{64}", expected), "invalid expected DMG digest")
    require({p.name for p in directory.iterdir()} == {DMG, SUMS}, "unexpected release payload layout")
    image, sums = directory / DMG, directory / SUMS
    require(all(p.is_file() and not p.is_symlink() for p in (image, sums)), "unsafe release payload")
    require(0 < image.stat().st_size <= MAX_DMG_BYTES and parse_checksum(sums) == expected
            and sha256(image) == expected, "release DMG checksum mismatch")
    return sha256(sums)


def render_cask(version, digest):
    valid_version(version)
    require(re.fullmatch(r"[0-9a-f]{64}", digest), "invalid DMG checksum")
    return f'''cask "voice-dictation" do
  version "{version}"
  sha256 "{digest}"

  url "https://github.com/{REPOSITORY}/releases/download/macos-v#{{version}}/{DMG}"
  name "Voice Dictation"
  desc "Local and cloud voice dictation for macOS"
  homepage "https://github.com/{REPOSITORY}"

  livecheck do
    url :homepage
    regex(/^macos-v(\\d+\\.\\d+\\.\\d+)$/i)
    strategy :git
  end

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Voice Dictation.app"

  uninstall quit: "{BUNDLE_ID}"
end
'''


def load(path):
    return json.loads(path.read_text())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="mode", required=True)
    pending = sub.add_parser("candidate")
    pending.add_argument("--require-version")
    select = sub.add_parser("select")
    select.add_argument("run", type=Path)
    select.add_argument("jobs", type=Path)
    select.add_argument("artifacts", type=Path)
    select.add_argument("run_id", type=int)
    select.add_argument("sha")
    select.add_argument("attempt", type=int)
    unwrap = sub.add_parser("extract")
    unwrap.add_argument("archive", type=Path)
    unwrap.add_argument("destination", type=Path)
    unwrap.add_argument("digest")
    verify = sub.add_parser("verify")
    verify.add_argument("payload", type=Path)
    verify.add_argument("digest")
    version = sub.add_parser("version")
    version.add_argument("info", type=Path)
    version.add_argument("version")
    cask = sub.add_parser("cask")
    cask.add_argument("version")
    cask.add_argument("dmg", type=Path)
    cask.add_argument("checksum", type=Path)
    args = parser.parse_args()
    try:
        if args.mode == "candidate":
            value = candidate(Path("macos/Info.plist"), os.environ["GITHUB_SHA"])
            if args.require_version is not None:
                require(value and value == args.require_version, "stale or unexpected macOS candidate")
            if value:
                print(value)
        elif args.mode == "select":
            artifact_id, digest = select_artifact(load(args.run), load(args.jobs), load(args.artifacts),
                                                  args.run_id, args.sha, args.attempt)
            print(f"{artifact_id} {digest}")
        elif args.mode == "extract":
            print(extract(args.archive, args.destination, args.digest))
        elif args.mode == "verify":
            print(verify_payload(args.payload, args.digest))
        elif args.mode == "version":
            print(read_version(args.info, args.version))
        elif args.mode == "cask":
            digest = parse_checksum(args.checksum)
            require(args.dmg.name == DMG and 0 < args.dmg.stat().st_size <= MAX_DMG_BYTES
                    and sha256(args.dmg) == digest, "DMG checksum mismatch")
            print(render_cask(args.version, digest), end="")
    except (OSError, ValueError, TypeError, zipfile.BadZipFile, RuntimeError) as error:
        parser.exit(1, f"Release rejected: {error}\n")


if __name__ == "__main__":
    main()
