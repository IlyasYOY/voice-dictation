# Voice Dictation for Android

Record speech on Android, transcribe it with your own OpenAI API key, and optionally edit the recognised text with a second model and your prompt. Use the same organic dictation control in the app and beside the keyboard in other apps.

Android **8.0+ (API 26)** for recording, history and in-app transcription. Automatic insertion from the optional floating control requires **Android 13+ (API 33)** and a supported focused text editor. Kotlin, Jetpack Compose and Material 3; English and Russian interface; adaptive phone/foldable history layout.

## What it does

- A tap starts local recording immediately. Stop ends the microphone capture and makes one file-transcription request when a usable key is available.
- Audio, recognised text and optional processed text stay in a shared history. Play and seek through saved audio, copy either text version, or explicitly retry/reprocess. Retrying history never inserts into an old field.
- Open **Statistics** from the top left to review counts, word totals and recognition/editing times for up to 100 saved dictations. Dictation speed compares recognized and final word counts over the same saved audio duration; unedited results use the original text. Older results count toward word totals and speed when audio duration is known; recognition and editing timings appear as new results are measured.
- Optional text post-processing uses a model dropdown and editable prompt in settings. It is a separate request and can incur additional API charges. The original text is saved first; a second-stage failure keeps it recoverable.
- Choose **Reasoning effort** under the text model and save. Each model remembers its own level. **Model default** keeps the current request unchanged. [Supported levels](../docs/text-postprocessing.md#reasoning-effort).
- The floating control uses the same tap/hold interaction. It inserts at most once into the original eligible editor, otherwise text remains available for Copy. It does not press Send or replace an entire field.
- Vocabulary terms accompany explicit transcription requests. The Android 13+ floating control can use a short excerpt around the original cursor as an optional cloud recognition hint. Brackets mean context is available, not that it has been sent. Manually exported diagnostic ZIPs contain fixed event codes, not dictated text or credentials.

There is no live audio streaming mode, automatic network retry, developer-operated transcription server or bundled API key. For offline recognition, expand the local model under Settings → Recognition. Choose Parakeet Ultra (default, 64-bit Android) or Telegram TinyASR (ARM64, Russian, English or Ukrainian). TinyASR detects one language per segment. Use Parakeet for Spanish. The size reflects download bytes before installation and model files on disk afterwards. Open the three-dot menu for details or removal. **Use custom words** controls on-device hints only. The app uses the selected model when there is no network, OpenAI transcription is unavailable, or there is no configured key. The history phone icon marks on-device results. Choose **Transcribe with OpenAI** on a local result to explicitly send that same audio; failure keeps the local result.

Choose **Settings → Recognition → Offline** to use only the on-device model. In Offline mode, the app never requests OpenAI for transcription, editing, history replay or model refresh. It keeps the key and cloud settings so switching back is reversible. If no local model is installed, recording still works and the audio stays in history until you retry; the model download is explicit.

## Screenshots

Real 0.19.2 app captures. Main dictation was captured on API 28 from the accepted signed build; history and settings were recaptured on API 28 with synthetic local test data/responses on 2026-11-10. They do not demonstrate a paid API request or universal cross-app compatibility.

| Dictation | History |
| --- | --- |
| ![Idle dictation control in the light theme](../docs/images/dictation-light.png) | ![History with separate recognised and processed text versions](../docs/images/history-light.png) |
| ![History in the dark theme](../docs/images/history-dark.png) | ![Text post-processing model dropdown using predefined test choices](../docs/images/text-models.png) |

## Install and start

Download [the latest signed APK](https://github.com/IlyasYOY/voice-dictation/releases/latest) and check the accompanying verification metadata and checksums. The debug APK from CI and the cross-app test fixture are development artifacts. See [APK release automation](../docs/signed-releases.md) and [manual verification](../docs/manual-release.md).

The release identity differs from early sideloaded debug builds. Read the [reinstall and data-loss precautions](../docs/signing-key.md) before uninstalling anything.

1. Check its source/version, SHA-256 and signing certificate against the maintainer's verification information. Install only the app APK, not the test fixture. Android may require you to allow installation from the browser/file manager you chose.
2. For an update, install over the existing app with the same signing identity; do not uninstall first if you want to retain app-private data. A build signed with another developer's key cannot update your current installation. The existing sideload identity has a legacy Android Debug subject; a Play Store signing/migration plan is not configured.
3. On first launch, save your own OpenAI API key, or choose **Not now** to record offline. Grant microphone access when recording. The key is encrypted locally; it is not supplied by this repository.
4. Tap the blob to record; tap again to stop. Hold it for the existing contextual actions, including cancellation. Open history to play/copy/retry; use settings for vocabulary, text processing, billing and diagnostic export.
5. To use the floating control, complete its disclosure/setup and explicitly enable Accessibility plus the required recording/notification permissions. It appears beside the visible keyboard for eligible fields. Revoke its Accessibility access in Android settings when no longer wanted.

## OpenAI API and local data

File transcription uses [`gpt-transcribe`](https://developers.openai.com/api/docs/models/gpt-transcribe) at `/v1/audio/transcriptions`, sending the M4A file and saved vocabulary terms. Optional post-processing uses `/v1/responses`, the original transcript and editing prompt, with `store:false`; its default text model is [`gpt-6-luna`](https://developers.openai.com/api/docs/models/gpt-6-luna). Model refresh is an explicit `/v1/models` request, filtered to the app's known text choices. Model access and quota depend on your API account; a selection is not silently substituted if unavailable.

API usage follows your account's API billing/credits. A ChatGPT subscription alone does not establish this key's available API quota. The Billing button opens the official site externally and does not pass the key in the URL. Review current provider pricing/data controls before sending sensitive material; `store:false` does not guarantee zero provider retention.

Read [PRIVACY.md](../PRIVACY.md) for local storage, upload triggers, provider boundaries, Accessibility, clipboard, screenshots, backups and diagnostics. Recordings/text are app-private but are **not separately encrypted by the app**. History keeps the newest recordings (100 by default). When a new recording is saved at the limit, the oldest entries are removed from local history, including their audio and text. The API key, history and exported diagnostics have different lifetimes.

## Android and compatibility limits

- Floating insertion is supported only on API 33+ and editors that provide a usable input connection and caret metadata. Older versions and unsupported fields use Copy. Rich editors and OEM keyboards vary; the app's fixtures do not certify every app/device.
- Changing focus/caret, hiding the keyboard, cancellation or locking prevents a later insertion into a new target. Selected text, active keyboard composition, password/numeric/payment and other excluded fields are deliberately restricted.
- The floating overlay requests an awake screen while recording/processing. Manual power-off still works; continued recording/transcription while locked is not guaranteed. OEM service/battery restrictions can still matter.
- Application capture limits are 30 minutes and a guarded 20 MB local file cap; upload validation allows at most 24 MB. These are app limits, not promises about provider quotas or account entitlement.
- Failed/interrupted operations remain recoverable for explicit retry. A request may already have reached the provider when cancelled or timed out; cancellation cannot retract it or guarantee no charge.
- No background clipboard watcher, Send automation or automatic replay of uncertain text insertion is used. Copy still exposes the selected text to Android's clipboard and eligible clipboard consumers.

See [editor compatibility](../docs/editor-insertion.md), [floating contract](../docs/floating-contract.md), [post-processing](../docs/text-postprocessing.md), [history/storage](../docs/durable-recordings.md) and [diagnostics](../docs/diagnostics.md).

## Build and contribute

Install the [Rust target and Android NDK](../docs/toolchain.md) for JNI. Use JDK **17 or 21**, Python **3**, Android API **36**, Build Tools **35.0.0**, and the committed Gradle **8.13** wrapper. Set up an SDK explicitly; do not accept its licenses implicitly. [Pinned versions/checksums](../docs/toolchain.md), [SDK/cloud setup](../docs/cloud-environment.md) and [CONTRIBUTING.md](../CONTRIBUTING.md) describe the prerequisites.

```sh
cd android
export ANDROID_HOME=/absolute/path/to/android-sdk
bash scripts/check.sh
```

This builds the app/fixture, runs lint and JVM tests, and compiles Android test APKs. It does not execute instrumentation. From the same directory, with an available test device/emulator, run `./gradlew :app:connectedDebugAndroidTest` and report the actual device/API and results. Automated tests use synthetic transports/data; do not add a personal key or paid provider request to the test setup.

Architecture and safety contracts are in [docs/architecture.md](../docs/architecture.md) and [AGENTS.md](../AGENTS.md). For vulnerabilities follow [SECURITY.md](../SECURITY.md); ordinary issues/PRs must contain no secrets or private dictation. Project code is [MIT licensed](../LICENSE); third-party components retain [their own terms and notices](../THIRD_PARTY_NOTICES.md).

## Android home-screen widgets

Add **Statistics**, **History** or **Custom words** separately from your launcher's widgets picker. Statistics opens the full report. History scrolls through saved recordings with local waveform previews, dates and durations without displaying their text. Tap a row to reveal its card in the app. The card is briefly highlighted and its transcript opens when available. Tap Play to start that recording in the app. Custom words lets you add a term and confirm deletion of an existing one. Home-screen widgets display their information to anyone who can see your launcher.
