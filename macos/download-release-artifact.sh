#!/bin/bash
# Fetch an already pinned artifact from the canonical GitHub repository.
set -euo pipefail
umask 077
[[ $# -eq 3 ]] || { echo "Usage: download-release-artifact.sh ARTIFACT_ID SHA256 NEW_DESTINATION" >&2; exit 2; }
: "${GH_TOKEN:?}" "${GITHUB_REPOSITORY:?}"
[[ "$GITHUB_REPOSITORY" == IlyasYOY/voice-dictation && "$1" =~ ^[1-9][0-9]*$ && "$2" =~ ^[a-f0-9]{64}$ ]] || {
  echo "Invalid artifact context" >&2
  exit 2
}
controller="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/voice-macos-release.XXXXXX")"
trap '/bin/rm -rf -- "$tmp"' EXIT
/usr/bin/curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --max-filesize 135266304 --max-time 120 \
  -H "Authorization: Bearer $GH_TOKEN" -H 'Accept: application/vnd.github+json' \
  "https://api.github.com/repos/$GITHUB_REPOSITORY/actions/artifacts/$1/zip" \
  -o "$tmp/outer.zip"
python3 "$controller/prepare-release.py" extract "$tmp/outer.zip" "$3" "$2"
