"""Read-only decision for a protected main push. Never publish or sign here."""
import json
import os
import plistlib
import re
import subprocess
import sys

REPO = "IlyasYOY/voice-dictation"
REPO_ID = 1438924211
OWNER = 18665585
INFO = "macos/Info.plist"
PREFIX = "macos-v"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def api(path, pages=False):
    args = ["gh", "api", f"repos/{REPO}/{path}"]
    if pages:
        args += ["--paginate", "--slurp"]
    result = json.loads(subprocess.check_output(args, timeout=90))
    return [row for page in result for row in page] if pages else result


def git(*args):
    return subprocess.check_output(["git", *args], timeout=30)


def number(version):
    require(re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", version, re.ASCII),
            "invalid release version")
    return tuple(map(int, version.split(".")))


def version_at(sha):
    info = plistlib.loads(git("show", f"{sha}:{INFO}"))
    require(info["CFBundleIdentifier"] == "io.github.ilyasyoy.voicedictation.mac"
            and re.fullmatch("[1-9][0-9]*", info["CFBundleVersion"]), "unexpected app or build")
    return number(info["CFBundleShortVersionString"]), int(info["CFBundleVersion"])


def owner_merge(sha):
    pulls = api(f"commits/{sha}/pulls?per_page=100", pages=True)
    matches = [p for p in pulls if p["merged_at"] and p["merge_commit_sha"] == sha
               and p["base"]["repo"]["id"] == REPO_ID and p["base"]["ref"] == "main"]
    require(len(matches) == 1, "expected one merged main PR")
    pr = api(f"pulls/{int(matches[0]['number'])}")
    require(pr["merged"] and pr["merge_commit_sha"] == sha and pr["merged_by"]["id"] == OWNER,
            "expected owner merge")


def needed(sha):
    require(re.fullmatch("[a-f0-9]{40}", sha) and git("rev-parse", "HEAD").decode().strip() == sha,
            "unexpected checkout")
    releases = {}
    for release in api("releases?per_page=100", pages=True):
        tag = release["tag_name"]
        if tag.startswith(PREFIX):
            version = number(tag[len(PREFIX):])
            require(version not in releases and not release["draft"] and not release["prerelease"],
                    "ambiguous macOS release, inspect drafts and tags")
            releases[version] = release
    require(releases, "no published macOS release")
    previous = max(releases)
    last = releases[previous]
    source = last["target_commitish"]
    require(re.fullmatch("[a-f0-9]{40}", source)
            and source in git("rev-list", "--first-parent", sha).decode().split(), "invalid release anchor")
    ref = api(f"git/ref/tags/{last['tag_name']}")["object"]
    require(ref["type"] == "commit" and ref["sha"] == source, "release tag moved")
    old, old_build = version_at(source)
    current, build = version_at(sha)
    require(previous == old and current >= previous, "release version mismatch or rollback")
    # Compare every first-parent transition, including a bump followed by unrelated merges.
    bumps = []
    for rev in git("rev-list", "--first-parent", f"{source}..{sha}", "--", INFO).decode().split():
        if version_at(rev) != version_at(rev + "^1"):
            bumps.append(rev)
    if current == previous:
        require(build == old_build and not bumps, "changed build or reverted bump without new version")
        return False
    require(len(bumps) == 1 and build > old_build, "expected one increasing version and build")
    tag = PREFIX + ".".join(map(str, current))
    require(not any(r["ref"] == f"refs/tags/{tag}" for r in api(f"git/matching-refs/tags/{tag}")),
            "unpublished tag already exists")
    owner_merge(bumps[0])
    if sha != bumps[0]:
        owner_merge(sha)
    require(api("git/ref/heads/main")["object"]["sha"] == sha, "main advanced")
    return True


if __name__ == "__main__":
    result = needed(os.environ["GITHUB_SHA"])
    if result:
        require(os.environ.get("OWNER") == "true", "pending release needs a protected owner push")
        require(os.environ.get("SIGNING_ENABLED") == "true", "pending release but signing disabled")
    print("macOS release pending" if result else "macOS version already published", file=sys.stderr)
    print("needed=" + str(result).lower())
