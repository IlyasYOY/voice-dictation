#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash ../android/native/build.sh macos
output="${1:-$PWD/.build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
app="${VOICE_BUNDLE_DIR:-$output}/Voice Dictation.app"
export CLANG_MODULE_CACHE_PATH="$output/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$output/ModuleCache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
# Bash 3.2 treats empty arrays as unbound under set -u.
build_flags=(--scratch-path "$output/swiftpm" -c debug)
# Managed shells already have an outer sandbox and may prohibit nesting it.
if [[ "${VOICE_MANAGED_SHELL:-0}" == 1 ]]; then build_flags+=(--disable-sandbox); fi
swift build "${build_flags[@]}" --product VoiceDictation
bin="$(swift build "${build_flags[@]}" --show-bin-path)"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
icons="$output/AppIcon.iconset"
mkdir -p "$icons"
swiftc Sources/VoiceDictation/SoftCurrent.swift Tools/main.swift -o "$output/render-icon"
"$output/render-icon" "$icons" "$app/Contents/Resources/AppIcon.icns"
cp Info.plist "$app/Contents/Info.plist"
cp "$bin/VoiceDictation" "$app/Contents/MacOS/VoiceDictation"
ditto "$bin/FluidAudio_FluidAudio.bundle" "$app/Contents/Resources/FluidAudio_FluidAudio.bundle"
notices="$app/Contents/Resources/Licenses"
mkdir -p "$notices"
cp ../LICENSE ../THIRD_PARTY_NOTICES.md "$notices/"
cp ../android/app/src/main/assets/licenses/{Apache-2.0.txt,Silero-MIT.txt,Rust-*} "$notices/"
if [[ -n "${VOICE_LOCAL_FLUIDAUDIO:-}" ]]; then
    cp "$VOICE_LOCAL_FLUIDAUDIO/LICENSE" "$notices/FluidAudio-LICENSE"
    cp "$VOICE_LOCAL_FLUIDAUDIO"/ThirdPartyLicenses/*.md "$notices/"
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
