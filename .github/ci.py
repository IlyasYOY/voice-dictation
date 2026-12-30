"""Plan native checks using immutable Git objects, without PR API credentials."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

# macos/check-geometry.sh builds its reference directly from these Android files.
AUDIO = b"android/app/src/main/java/io/github/ilyasyoy/voicedictation/audio/"
REFERENCE = {AUDIO + name for name in (b"CurrentGeometry.kt", b"VoiceLevels.kt")}
CASK = b"Casks/voice-dictation.rb"


def git(*args):
    return subprocess.check_output(["git", *args], stderr=subprocess.PIPE)


def commit(value):
    if not re.fullmatch("[0-9a-f]{40}", value) or value == "0" * 40:
        raise ValueError("Missing commit")
    return value


def diff(base, head):
    # NUL protects unusual names. Include both sides of every move, even across clients.
    raw = git("diff", "--name-only", "--no-renames", "--ignore-submodules=none",
              "-z", base, head, "--")
    if not raw.endswith(b"\0"):
        raise ValueError("Empty or incomplete diff")
    return set(raw[:-1].split(b"\0"))


def paths(event, payload, sha):
    if event == "pull_request":
        pr = payload["pull_request"]
        base, head = commit(pr["base"]["sha"]), commit(pr["head"]["sha"])
        # Check both the submitted change and the actual tested merge. Upstream
        # renames can move files between clients. Reject ambiguous merge bases.
        if git("show", "-s", "--format=%P", sha).decode().split() != [base, head]:
            raise ValueError("Unexpected merge parents")
        (ancestor,) = git("merge-base", "--all", base, head).decode().splitlines()
        return diff(commit(ancestor), head) | diff(base, sha)
    if event == "push":
        base, head = payload["before"], payload["after"]
    elif event == "merge_group":
        group = payload["merge_group"]
        base, head = group["base_sha"], group["head_sha"]
    else:
        raise ValueError("No comparable commits")
    if commit(head) != sha:
        raise ValueError("Unexpected event head")
    return diff(commit(base), head)


def plan(client, event, payload, sha):
    if event == "workflow_dispatch":
        return "test"
    try:
        if git("rev-parse", "HEAD").decode().strip() != commit(sha):
            raise ValueError("Unexpected checkout")
        changed = paths(event, payload, sha)
    except (KeyError, TypeError, ValueError, OSError, subprocess.CalledProcessError):
        print("Cannot establish exact changes. Running full verification.")
        return "test"

    # The Linux macOS planner always checks the generated Cask. Everything
    # outside the two client trees and this one file requires both builds.
    if changed == {CASK}:
        return "skip"
    if client == "android":
        independent = all(path.startswith(b"macos/") or path == CASK for path in changed)
    elif client == "macos":
        independent = changed.isdisjoint(REFERENCE) and not any(
            path.startswith((b"android/app/src/main/assets/licenses/", b"android/native/")) for path in changed
        ) and all(
            path.startswith(b"android/") for path in changed)
    else:
        raise ValueError("Unknown client")
    return "skip" if independent else "test"


if __name__ == "__main__":
    event = os.environ["GITHUB_EVENT_NAME"]
    sha = os.environ["GITHUB_SHA"]
    try:
        payload = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())
    except (KeyError, ValueError, OSError):
        payload = {}
    result = plan(sys.argv[1], event, payload, sha)
    print(f"{sys.argv[1]} plan for {event} at {sha}: {result}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"plan={result}", file=output)
