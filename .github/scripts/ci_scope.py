"""Determine which native toolchains a pull request needs. Unknown means both."""
import os
import re
import subprocess
import sys


def classify(paths):
    android = mac = False
    if not paths:
        return True, True
    for path in paths:
        if path in (b"README.md", b"android/README.md", b"macos/README.md"):
            continue
        if path.startswith(b"docs/") and path.endswith(b".md"):
            continue
        if path.startswith((b"android/", b"release/")):
            android = True
            if path.endswith((b"/CurrentGeometry.kt", b"/VoiceLevels.kt")):
                mac = True
        elif path.startswith(b"macos/"):
            mac = True
        else:
            return True, True
    return android, mac


def changed(base, head, merge):
    def git(*args):
        return subprocess.check_output(["git", *args], timeout=30)

    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, head, merge)):
        raise ValueError("missing revision")
    if git("show", "-s", "--format=%P", merge).decode().split() != [base, head]:
        raise ValueError("unexpected merge parents")
    ancestors = git("merge-base", "--all", base, head).decode().split()
    if len(ancestors) != 1:
        raise ValueError("ambiguous merge base")
    paths = set()
    for left, right in ((ancestors[0], head), (base, merge)):
        names = git("diff", "--name-only", "--no-renames", "-z", left, right, "--")
        if not names.endswith(b"\0"):
            raise ValueError("empty or incomplete diff")
        paths.update(names[:-1].split(b"\0"))
    return paths


if __name__ == "__main__":
    try:
        result = classify(changed(os.environ["BASE"], os.environ["HEAD_SHA"], os.environ["GITHUB_SHA"]))
    except (ValueError, OSError, subprocess.SubprocessError):
        print("::warning::Cannot prove PR scope, running both native suites", file=sys.stderr)
        result = (True, True)
    for name, full in zip(("android", "macos"), result):
        print(f"{name}={'full' if full else 'portable'}")
