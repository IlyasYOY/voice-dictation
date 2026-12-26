#!/usr/bin/env bash
# Run only in a clean, detached checkout. Never used by the APK release worker.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck source=android/scripts/android-env.sh
source android/scripts/android-env.sh
test -d .git && test -f .git/HEAD || exit 1
test "$(cat .git/HEAD)" = "$GITHUB_SHA"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
if [[ -e android/.git || -L android/.git ]]; then
    echo "Unexpected android/.git" >&2
    exit 1
fi
case "$1" in
    separate)
        bash android/scripts/check.sh
        bash release/assemble-android.sh
        ;;
    combined)
        # AGP reads .git/HEAD relative to android/ for the release metadata.
        ln -s ../.git android/.git
        trap 'if [[ -L android/.git && "$(readlink android/.git)" == ../.git ]]; then unlink android/.git; fi' EXIT
        bash android/scripts/check.sh :app:assembleRelease
        ;;
    *) exit 2 ;;
esac
python3 - <<'PY'
import os
import runpy
verify = runpy.run_path("android/scripts/verify-release.py")
verify["metadata"]("android/app/build/outputs/apk/release/app-release-unsigned.apk", os.environ["GITHUB_SHA"])
PY
