# macOS: CI with a stable local signing certificate

The normal macOS checks build and validate an ad hoc development archive. Only runs on main upload that ZIP. The optional signing job produces a second archive whose application identity stays the same across builds. It does **not** notarize or publish a release; the separate [owner-only macOS release controller](RELEASE.md) can publish a verified main DMG without accessing signing credentials. A locally signed download is not trusted by Gatekeeper as an Apple Developer ID download. Install signed updates to the same application path; switching from an ad hoc build to the stable signer can require granting permissions once again. Microphone permission was smoke-tested on a disposable app across two different builds on macOS; that test did not establish Accessibility permission retention.

## Configure only after reviewing the signing controller

1. Prepare a dedicated code-signing certificate and private key, export a password-protected PKCS#12, and keep a recovery copy outside the repository. Do not reuse an Android key or store signing material in Git.
2. Create **macos-main-signing** under GitHub Settings → Environments. Restrict deployment branches to exactly **main** using the selected branches/tags rule. The old preview environment is unused; do not re-enable preview signing. Keep signing secrets at environment scope only. Do not substitute a repository-wide secret.
3. In that environment set **MACOS_SIGNING_P12** (base64 PKCS#12) and **MACOS_SIGNING_P12_PASSWORD** as secrets, and **MACOS_SIGNING_LEAF_SHA1** as a variable with the expected 40 hex digits of the certificate fingerprint. Fingerprint SHA-1 is an identifier for the certificate, not the executable's code-signing digest. Keep the existing certificate for updates; a different certificate means a different app identity.
4. Only after the protections and the backup have been verified, set the repository Actions variable **MACOS_SIGNING_ENABLED** to **true**. Without this opt-in, normal checks still run, but nothing is signed using the stable certificate.

On the public repository, a main push that requires Mac verification also checks for an unpublished version. Signing requires the current main SHA and a stable version newer than every existing Mac tag and visible release. The signer and disk-image job recheck eligibility after queueing. For an intervening push that skipped the Mac build, see [release recovery](RELEASE.md#recover-a-pending-version).

Pull requests and manual checks on non-main branches never upload installable archives or sign. Manual checks on main can upload the development ZIP; signing and DMG packaging require a main push. The retired signed-preview dispatch inputs are not supported.

The signing job downloads the immutable artifact from the check job, validates the ZIP paths, executable, architecture and bundle ID, then signs the bundle with the certificate pinned in the environment. It never executes the bundle or any scripts taken from the application artifact. The runner deletes its temporary keychain on exit. The signed ZIP and SHA-256 checksum appear under the Actions run as a separate short-lived artifact. Nothing is uploaded to GitHub Releases by this job.

For a different signer, plan a one-time permissions migration. Never disable Gatekeeper or add a broadly trusted root just to distribute this app. For normal external distribution, use an Apple Developer ID certificate with notarization instead.
