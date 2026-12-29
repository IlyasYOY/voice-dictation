# macOS releases and Homebrew

The macOS client has its own release line. Do not use an Android tag or replace the Android download at `releases/latest`. The app bundle is `Voice Dictation.app`, identifier `io.github.ilyasyoy.voicedictation.mac`, Apple Silicon, macOS 14 or newer.

## Publish a reviewed build (owner only)

1. Update `CFBundleShortVersionString` in `macos/Info.plist` to the next stable three-part version, and increment `CFBundleVersion` (a positive integer). Review and merge the change through the usual protected main process.
2. Wait for **macOS checks** on that exact main push. The Linux plan and required check, native build, stable local signing and disk-image jobs must all pass. Determine the run ID from its Actions URL. The main-only disk-image job checks the packaged version and build number against the checked-out source plist as well as the bundle ID, code signature and architecture.
3. With the repository owner's account, dispatch **Publish macOS release** from main, specifying the version and successful main push run ID. This is the explicit approval to publish a public release. If main has advanced, wait for the checks on the new main SHA; the workflow refuses stale, PR, manually dispatched preview or unsigned runs.
4. The publisher verifies the run, signed artifact ID, outer ZIP digest and inner DMG SHA-256. It creates a draft with the DMG and SHA256SUMS, verifies the uploaded asset digests, then publishes `macos-v<version>` with `latest=false`. It refuses to reuse an existing tag. Do not replace published assets, move tags, or reuse a version; if an incomplete draft remains after failure, inspect it before further publication.
5. Verify the public release's tag points at the reviewed source and that both assets are accessible. The existing Android latest release must still be an Android `v*` tag.

This workflow consumes the existing signed DMG, not a second build or signing operation. It uses no signing credentials and does not change the signing environments. Only the publication job can write repository contents. See [CI signing](CI-SIGNING.md). Builds are locally signed, **not Apple-notarized**; a clean Mac may reject them. No security bypass is supported.

## Recover a pending version

For a runner failure, retry the failed jobs while the push still matches main. If main moved, use the **macOS checks** push run for the new main SHA. A Mac or shared change automatically checks for an unpublished version again. If an Android-only or Cask push skipped native verification, the repository owner can select **Re-run all jobs** on that exact push. This repeats the release decision and prepares fresh artifacts for the new SHA if the version is still eligible. A manual **Run workflow** only verifies the client and can supply a development ZIP on main.

The final Actions artifact name ends in `-<source SHA>-attempt-<run attempt>`. The publisher requires exactly one DMG artifact for the successful current attempt. Earlier attempts and legacy SHA-only artifacts cannot substitute for it. The intermediate ZIPs are still passed by immutable ID. The public DMG filename and Homebrew URL are unchanged.

For an unpublished build made before this naming change, use the latest main push containing the new workflow and re-run all its jobs if necessary. Re-running a historical workflow still uses its old naming scheme. Published releases need no migration.

Dispatch the publisher only with the successful push run ID for the current main SHA. If main advances during upload, the publisher stops before making the draft public. Inspect any draft before retrying. The publisher refuses existing tags and drafts.

## Homebrew Cask (after the first versioned release)

Homebrew uses this repository itself as a tap. The package description is `Casks/voice-dictation.rb`. Do not commit a placeholder Cask, a guessed digest, or a link to a short-lived Actions artifact.

Once a release exists, download exactly its two assets and generate the Cask from the verified DMG, for example:

```bash
version=0.1.1
stage="$(mktemp -d)"
gh release download "macos-v$version" --repo IlyasYOY/voice-dictation \
  --pattern Voice-Dictation-macOS-arm64.dmg --pattern SHA256SUMS --dir "$stage"
mkdir -p Casks
python3 macos/prepare-release.py cask "$version" \
  "$stage/Voice-Dictation-macOS-arm64.dmg" "$stage/SHA256SUMS" > "$stage/voice-dictation.rb"
ruby -c "$stage/voice-dictation.rb"
# Review the generated file and verify the download URL before updating the tracked Cask.
# cp "$stage/voice-dictation.rb" Casks/voice-dictation.rb
```

Use a separate reviewed PR for the initial Cask and future version/hash changes. The release is already published by this point, so there is no broken installation URL on main. Use `brew livecheck` to check the macOS-only tag regex, not GitHub's Android latest release.

The installation commands for the published Cask are:

```bash
brew tap ilyasyoy/voice-dictation https://github.com/IlyasYOY/voice-dictation.git
brew install --cask --require-sha ilyasyoy/voice-dictation/voice-dictation
# For subsequent versions:
brew update
brew upgrade --cask ilyasyoy/voice-dictation/voice-dictation
```

The first install uses the fully qualified Cask to trust that item only. The initial Cask pins the first versioned release, `macos-v0.1.1`. Homebrew support for the host macOS version is separate from the application's minimum supported version.

## Safely migrate a manually installed copy

Do **not** uninstall the old app or use `--zap`. Finish recording and quit the app first. The history, settings and credentials are not stored inside the application bundle, but keep a separate local backup before changing installation methods. The current history directory is `~/Library/Application Support/Klyaksa Prototype`; the preferences domain is `io.github.ilyasyoy.voicedictation.mac`. The API key lives in Keychain, so do not export it or change the keychain.

For an existing copy at `/Applications/Voice Dictation.app`, after the Cask and its signed DMG have been verified:

```bash
backup="$HOME/Voice-Dictation-backup-$(date +%Y%m%d-%H%M%S)"
mkdir -m 700 "$backup"
ditto "/Applications/Voice Dictation.app" "$backup/Voice Dictation.app"
if test -d "$HOME/Library/Application Support/Klyaksa Prototype"; then
  ditto "$HOME/Library/Application Support/Klyaksa Prototype" "$backup/history"
fi
defaults export io.github.ilyasyoy.voicedictation.mac "$backup/preferences.plist"
```

If the installed bundle is identical to the release, `brew install --cask --adopt ilyasyoy/voice-dictation/voice-dictation` can adopt it without replacing the files. Homebrew will refuse non-identical artifacts. Otherwise, move the existing app bundle out of `/Applications` to a separate backup folder; leave Application Support, Preferences, Keychain and model caches alone. Install the Cask into the original path and check that the history, vocabulary, shortcut settings, microphone and Accessibility permissions still work. A stable path, bundle ID and signing identity help preserve permissions but are not a guarantee of TCC retention. If the new build is rejected by Gatekeeper, stop and roll back rather than bypassing protections.

For rollback after a non-adopted installation, quit Voice Dictation, uninstall **only the Cask** (`brew uninstall --cask voice-dictation`, no `--zap`), then restore the saved .app to the original location. Keep the history and settings unless actually damaged; blindly restoring a snapshot can discard new entries. If an upgrade is rejected or a permission request appears, review the exact cause and use the previous working app until resolved.

## Verification before declaring Homebrew ready

- Unit tests: `python3 -m unittest discover -s macos/tests`; validates provenance, archive structure, digests, version and generated Cask in addition to existing archive validation.
- Existing signing fixture: synthetic temporary signing identity and DMG, no app launch. Verify the distinct source version/build and reject a mismatched version.
- After a real release: verify `brew fetch --cask`, `brew style`, `brew audit`, `brew livecheck`, fresh install and upgrade between two releases on a separate test account or VM with Apple Silicon. Confirm the ordinary uninstall preserves user data; no production app or user files are to be replaced by CI.
- A public official Homebrew Cask requires passing Gatekeeper checks; moving from the local signing certificate to Developer ID and notarization is a separate, explicitly approved distribution decision.
