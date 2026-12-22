#!/bin/bash
# Wrap an already signed app without changing its signature or launching it.
set -euo pipefail
umask 077
[[ $# -eq 2 || $# -eq 3 ]] || { echo "Usage: bash macos/package-dmg.sh SIGNED_ZIP OUTPUT_DMG [SOURCE_INFO_PLIST]" >&2; exit 2; }
archive="$1"
output="$2"
[[ "$output" == *.dmg && ! -e "$output" && ! -L "$output" ]] || {
  echo "Output must be a new .dmg path" >&2
  exit 2
}
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/voice-macos-dmg.XXXXXX")"
mount="$tmp/mount"
attached=false
cleanup() {
  if "$attached"; then
    /usr/bin/hdiutil detach "$mount" || /usr/bin/hdiutil detach -force "$mount" || return 1
  fi
  /bin/rm -rf -- "$tmp"
}
trap cleanup EXIT

python3 "$script_dir/unpack-signing-artifact.py" "$archive" "$tmp/payload"
bundle="Voice Dictation.app"
app="$tmp/payload/$bundle"
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" = \
  io.github.ilyasyoy.voicedictation.mac
/usr/bin/codesign --verify --strict "$app"
/usr/bin/lipo "$app/Contents/MacOS/VoiceDictation" -verify_arch arm64
# For main releases, check the signed bundle's version against the exact
# source checkout. Preview builds may come from a different PR revision.
if [[ $# -eq 3 ]]; then
  version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$3")"
  build="$(python3 "$script_dir/prepare-release.py" version "$3" "$version")"
  test "$(python3 "$script_dir/prepare-release.py" version "$app/Contents/Info.plist" "$version")" = "$build"
fi
# The temporary parent stays private. The mounted app directories should be
# traversable even when the downloader is not the runner's user.
chmod 755 "$tmp/payload"
find "$app" -type d -exec chmod 755 {} +
ln -s /Applications "$tmp/payload/Applications"

/usr/bin/hdiutil create -srcfolder "$tmp/payload" -volname "Voice Dictation" \
  -fs HFS+ -format UDZO "$tmp/result.dmg"
/usr/bin/hdiutil verify "$tmp/result.dmg"
mkdir "$mount"
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$tmp/result.dmg"
attached=true
test -L "$mount/Applications"
test "$(/usr/bin/readlink "$mount/Applications")" = /Applications
test -d "$mount/$bundle" && test ! -L "$mount/$bundle"
/usr/bin/codesign --verify --strict "$mount/$bundle"
/usr/bin/diff -qr "$app" "$mount/$bundle"
/usr/bin/hdiutil detach "$mount"
attached=false
/bin/mv -n "$tmp/result.dmg" "$output"
test ! -e "$tmp/result.dmg" && test -s "$output"
echo "PASS read-only DMG, signed app bytes unchanged, and Applications link verified"
