#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "${1:-}" == "--chrome" || "${1:-}" == "--textedit" || "${1:-}" == "--access" || "${1:-}" == "--shortcuts" || "${1:-}" == "--insertion-help" ]]; then
    set -- "$PWD/.build/voice/Voice Dictation.app" "$PWD/.build/fixtures" "$1"
fi
app="${1:-$PWD/.build/voice/Voice Dictation.app}"
fixtures="${2:-$PWD/.build/fixtures}"
out="$PWD/.build/preview-check"
mkdir -p "$out"
id="$(uuidgen)"
echo "$out/$id"
exe="$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")"
codesign --verify --strict "$app"
if [[ "${3:-}" == "--chrome" || "${3:-}" == "--access" || "${3:-}" == "--textedit" ]]; then
    # Ask the app launched by LaunchServices. The terminal may have its own access.
    log="$out/$id-access.log"
    open -n -g --stdout "$log" --stderr "$log.errors" "$app" --args --check-access
    for _ in {1..50}; do
        if [[ -s "$log" ]] && grep -q '^AX=' "$log"; then break; fi
        sleep 0.1
    done
    if [[ ! -s "$log" ]] || ! grep -q '^AX=' "$log"; then
        echo "No access report from $app" >&2
        exit 1
    fi
    cat "$log"
    if ! grep -q '^AX=true ' "$log"; then
        echo "Accessibility unavailable for $app. Skipping editor check." >&2
        exit 1
    fi
    if [[ "$3" == "--access" ]]; then exit 0; fi
    if [[ "$3" == "--chrome" ]] && ! grep -q '^AX=true post=true ' "$log"; then
        echo "Cannot send ⌘V from $app. Skipping Chrome check." >&2
        exit 1
    fi
fi
"$app/Contents/MacOS/$exe" --self-test
if otool -L "$app/Contents/MacOS/$exe" | grep -q Speech.framework; then exit 1; fi
phases=(start restart)
if [[ "${3:-}" == "--chrome" ]]; then phases=(chrome); fi
if [[ "${3:-}" == "--shortcuts" ]]; then phases=(shortcuts); fi
if [[ "${3:-}" == "--insertion-help" ]]; then phases=(insertion-help); fi
if [[ "${3:-}" == "--textedit" ]]; then
    phases=(textedit)
    # Install the status item at launch so it has a window before testing focus.
    # UICheck owns and removes this unique test suite on exit.
    defaults write "io.github.ilyasyoy.voicedictation.check.$id" showMenuIcon -bool true
fi
for phase in "${phases[@]}"; do
    log="$out/$id-$phase.log"
    open -n -W --stdout "$log" --stderr "$log.errors" "$app" --args --exercise-ui "$fixtures" "$out" "$id" "$phase"
    cat "$log"
    if [[ "$phase" == insertion-help ]]; then
        grep -qx "PASS insertion help UI" "$log"
    elif [[ "$phase" == shortcuts ]]; then
        grep -qx "PASS inline shortcuts" "$log"
    elif [[ "$phase" == chrome ]]; then
        grep -qx "PASS Chrome" "$log"
    elif [[ "$phase" == textedit ]]; then
        for scenario in cancel move insert; do
            grep -Fxq "PASS TextEdit case $scenario" "$log"
        done
        grep -qx 'PASS TextEdit selection replacement' "$log"
        grep -qx 'PASS TextEdit' "$log"
    else
        grep -q '^PASS \(UI\|restart\)' "$log"
    fi
done
