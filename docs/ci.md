# Voice Dictation CI

Both required GitHub Actions names stay present on every PR. The shared scope workflow compares the full PR diff and the merge result against the base, including deleted paths. It reads the classifier from the base commit. A missing classifier or ambiguous diff runs both suites. A failed classifier job fails the required checks.

| PR changes | Android checks | macOS checks |
|---|---|---|
| Only the top-level or client README files, or Markdown under docs/ | Portable | Portable |
| Android or APK controller | Full | Portable |
| macOS | Portable | Full |
| Shared Kotlin geometry, Cask, licenses, workflows, mixed native inputs or unknown paths | Full | Full |

The Android portable path checks the Gradle wrapper and runs Python release tests. The macOS portable path runs Python CI, archive and release tests on Ubuntu. Full checks include these tests and the native build. Android instrumentation APKs are compiled. Device tests are separate. A manual run always checks the selected client in full. Manual runs have a separate concurrency group.

## Main builds

Every main push runs both native suites. The debug APK and ad hoc development ZIP remain available on success. PRs and non-main dispatches cannot upload them. The signed APK worker, its ledger and its release policy are independent.

On a protected main push, an Ubuntu job compares Info.plist with the highest published macOS version, validates its tag and source and checks the first-parent history. An unchanged published version skips signing and DMG packaging, even if a Cask update is pending. A single owner-merged version and build increase stays pending across later owner merges. Ambiguous tags, visible drafts, a rollback, multiple bumps or missing release evidence block signing. The read-only token may not see private drafts. The publisher must still check for drafts with its own permissions before creating a release.

Only the isolated signer imports the temporary key. A separate Mac without signing secrets packages and verifies the DMG. [Publication](../macos/RELEASE.md) still requires its own authorization. If main advances, use the new main run. For a runner failure on main, inspect the job annotations and current SHA. The owner decides whether to rerun the full workflow. The release validator requires all three successful jobs from the latest attempt. Do not combine artifacts across attempts.

## PR runner failures

The default-branch retry workflow handles only the first failed macOS PR run. It reads its controller at the workflow commit and never checks out the PR. It requires a single cancelled Mac build with zero steps, runner ID zero, and GitHub's explicit hosted-runner acquisition failure annotation. It checks the open PR, exact head and base, repository, workflow and attempt before and after 90 seconds. Missing PR links, manual cancellations, an updated PR, test failures and unclear responses require manual inspection. Only the failed job and its dependencies downstream may rerun. There is no automatic retry on main.

## Measure before changing defaults

Use **Actions → Compare CI toolchains → Run workflow** on a single fixed revision after the workflow is available on the default branch. This manual workflow has read-only permissions and uploads no artifacts. Avoid release windows.

- Select **macos** for a pair of ARM machines running Xcode 26.3 on macOS 15 and 26. Start with one pair and collect eight pairs across at least two days. Compare with normal macOS 26 runs on the same revision. Keep the current image if tooling differs, failures increase or the result is inconclusive.
- Select **android-cold** or **android-warm** to compare two Gradle invocations with one using the same detached checkout contract. Warm runs allow read-only cache restoration. Check for actual cache hits. Compare six pairs, including both cache states, and verify identical test coverage and APK metadata. Keep the two invocations until median execution improves by at least 15% without more than 10% regression at p95.
- In Actions job metadata, separate wait (created to started) from execution (started to completed). Count jobs without a runner separately using annotations, even when started equals created. Compare median, nearest-rank p95, first-attempt success and time to result. On small samples p95 is often the maximum. For macOS, require fewer runner failures or, at equal reliability, at least 20% better median time to result, with at most 10% slower p95 execution.

Run the controller tests from the repository root with `python3 -m unittest discover -s .github/scripts/tests`. For full local validation follow the [client commands](../README.md#build-and-test). The combined Gradle experiment requires a disposable full Git clone with a detached HEAD and GITHUB_SHA set to that commit. Never run it in a linked worktree.

To roll back routing, run full native suites under the original check names. Disable the PR retry workflow independently. Coordinate changes to signing conditions and artifact validation with the release controller. Preserve published assets, certificates, tags, branch rules and the Android ledger.
