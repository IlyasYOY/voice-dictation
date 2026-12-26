#!/bin/bash
# This controller runs only on a fresh macOS signer, not on a contributor's branch.
set -euo pipefail
umask 077
[[ $# -eq 2 ]] || { echo "Usage: bash macos/sign-ci.sh BUILD_ZIP OUT_ZIP" >&2; exit 2; }
: "${RUNNER_TEMP:?}" "${MACOS_SIGNING_P12:?}" "${MACOS_SIGNING_P12_PASSWORD:?}" "${MACOS_SIGNING_LEAF_SHA1:?}"
# Limit secret inheritance to the trusted importer. Never pass passwords in argv.
export -n MACOS_SIGNING_P12 MACOS_SIGNING_P12_PASSWORD
archive="$1"
output="$2"
[[ "$MACOS_SIGNING_LEAF_SHA1" =~ ^[[:xdigit:]]{40}$ ]] || { echo "Invalid signer fingerprint" >&2; exit 2; }
identity=$(printf '%s' "$MACOS_SIGNING_LEAF_SHA1" | tr '[:lower:]' '[:upper:]')
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d "$RUNNER_TEMP/voice-macos-sign.XXXXXX")
keychain="$tmp/signer.keychain-db"
search_state="$tmp/search-list.json"
search_tool="$script_dir/temporary-signing-search-list.py"
cleanup() {
  local result=$?
  trap - EXIT
  if [[ -f "$search_state" ]] && ! python3 "$search_tool" restore "$search_state"; then
    echo "Could not restore runner keychain search list" >&2
    result=1
  fi
  if [[ -e "$keychain" ]] && ! /usr/bin/security delete-keychain "$keychain" >/dev/null 2>&1; then
    echo "Could not delete temporary signing keychain" >&2
    result=1
  fi
  /bin/rm -rf -- "$tmp"
  [[ ! -e "$tmp" ]] || exit 1
  exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
python3 "$script_dir/unpack-signing-artifact.py" "$archive" "$tmp/unpacked"
app="$tmp/unpacked/Voice Dictation.app"
bundle='io.github.ilyasyoy.voicedictation.mac'
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" = "$bundle"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/lipo "$app/Contents/MacOS/VoiceDictation" -verify_arch arm64
# Nothing from the artifact is executed or sourced. Keep the keychain local to
# this runner and leave the system/user trust and keychain search lists unchanged.
MACOS_SIGNING_P12="$MACOS_SIGNING_P12" MACOS_SIGNING_P12_PASSWORD="$MACOS_SIGNING_P12_PASSWORD" \
  python3 "$script_dir/import-signing-identity.py" "$keychain" "$tmp"
unset MACOS_SIGNING_P12 MACOS_SIGNING_P12_PASSWORD
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
  python3 "$search_tool" register "$search_state" "$keychain"
fi
python3 "$search_tool" verify "$identity" "$keychain"
requirement="identifier = \"$bundle\" and certificate leaf = H\"$identity\""
/usr/bin/codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none -r "=designated => $requirement" "$app"
/usr/bin/codesign --verify --strict -R "=$requirement" "$app"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$output"
