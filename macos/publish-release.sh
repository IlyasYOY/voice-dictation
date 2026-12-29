#!/bin/bash
# Publish only the already validated signed DMG. No signing or app execution.
set -euo pipefail
[[ $# -eq 1 ]] || { echo "Usage: publish-release.sh VERIFIED_PAYLOAD_DIR" >&2; exit 2; }
: "${GH_TOKEN:?}" "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}" "${GITHUB_REF:?}" "${VERSION:?}" "${DMG_SHA:?}" "${SOURCE_RUN_ID:?}"
[[ "$GITHUB_REPOSITORY" == IlyasYOY/voice-dictation && "$GITHUB_REF" == refs/heads/main &&
   "$GITHUB_SHA" =~ ^[0-9a-f]{40}$ && "$DMG_SHA" =~ ^[0-9a-f]{64}$ &&
   "$SOURCE_RUN_ID" =~ ^[1-9][0-9]*$ ]] || {
  echo "Invalid release context" >&2
  exit 2
}
controller="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
python3 "$controller/prepare-release.py" version "$controller/Info.plist" "$VERSION"
tag="macos-v$VERSION"
cd "$1"
dmg=Voice-Dictation-macOS-arm64.dmg
# Accept exactly our own two regular files, including the pinned DMG digest.
sums_sha="$(python3 "$controller/prepare-release.py" verify "$PWD" "$DMG_SHA")"
# Never reuse a tag or clobber a prior draft/release. The Android
# installer is still linked through releases/latest.
gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/$tag" |
  jq -e --arg ref "refs/tags/$tag" 'all(.[]; .ref != $ref)' >/dev/null
# The authenticated release list includes drafts. Refuse an old draft
# even when the tag has not been created yet.
existing="$(gh api "repos/$GITHUB_REPOSITORY/releases?per_page=100" --paginate \
  --jq ".[] | select(.tag_name == \"$tag\") | .id")"
test -z "$existing"
gh api "repos/$GITHUB_REPOSITORY/releases/latest" |
  jq -e '.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")' >/dev/null
require_current_main() {
  gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/main" |
    jq -e --arg sha "$GITHUB_SHA" '.object.type == "commit" and .object.sha == $sha' >/dev/null
}
require_current_main
gh release create "$tag" "$dmg" SHA256SUMS --repo "$GITHUB_REPOSITORY" \
  --draft --latest=false --target "$GITHUB_SHA" \
  --title "Voice Dictation macOS $VERSION" \
  --notes "Apple Silicon, macOS 14+. Locally signed (not Apple-notarized). Source: $GITHUB_SHA. Checked CI run: $SOURCE_RUN_ID."
release_id="$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json databaseId --jq '.databaseId')"
[[ "$release_id" =~ ^[1-9][0-9]*$ ]]
verify_release() {
  local draft="$1"
  gh api "repos/$GITHUB_REPOSITORY/releases/$release_id" |
    jq -e --arg tag "$tag" --arg sha "$GITHUB_SHA" --arg dmg "$dmg" --arg digest "sha256:$DMG_SHA" --arg sums "sha256:$sums_sha" --argjson draft "$draft" '
      .draft == $draft and .prerelease == false and .tag_name == $tag and .target_commitish == $sha and
      (.assets | length == 2) and
      any(.assets[]; .name == $dmg and .state == "uploaded" and .digest == $digest) and
      any(.assets[]; .name == "SHA256SUMS" and .state == "uploaded" and .digest == $sums)
    ' >/dev/null
}
verify_release true
require_current_main
gh release edit "$tag" --repo "$GITHUB_REPOSITORY" --draft=false --latest=false
verify_release false
gh api "repos/$GITHUB_REPOSITORY/git/ref/tags/$tag" |
  jq -e --arg sha "$GITHUB_SHA" '.object.type == "commit" and .object.sha == $sha' >/dev/null
gh api "repos/$GITHUB_REPOSITORY/releases/latest" |
  jq -e '.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")' >/dev/null
printf 'Published %s (DMG SHA-256: %s)\n' "$tag" "$DMG_SHA"
