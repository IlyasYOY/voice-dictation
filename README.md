# Voice Dictation

[![Android checks](https://github.com/IlyasYOY/voice-dictation/actions/workflows/android.yml/badge.svg?branch=main)](https://github.com/IlyasYOY/voice-dictation/actions/workflows/android.yml)
[![macOS checks](https://github.com/IlyasYOY/voice-dictation/actions/workflows/macos.yml/badge.svg?branch=main)](https://github.com/IlyasYOY/voice-dictation/actions/workflows/macos.yml)

Dictate into a supported text field or keep a voice note for later. Both native apps record locally and offer on-device transcription with Parakeet Ultra or Telegram TinyASR. Add your own OpenAI API key for cloud transcription and optional editing. You can always return to the original recording and transcript.

<table>
<tr><th>Android</th><th>macOS</th></tr>
<tr>
<td><img src="docs/images/dictation-light.png" alt="Android dictation screen" width="172"></td>
<td><img src="docs/images/macos-history.png" alt="Mac dictation control beside the history and transcript editor" width="560"></td>
</tr>
</table>

[Capture details](docs/images/README.md) · The Mac history uses synthetic data and simulated cloud responses.

## Get started

**[Android](android/README.md)** · Download `voice-dictation.apk` from [Releases](https://github.com/IlyasYOY/voice-dictation/releases/latest). Check the SHA-256 and signing certificate against the release metadata. Install the APK, allow microphone access and tap the dictation control to start and stop. Back up anything you need before changing signing identities. Uninstalling deletes local data.

**[macOS](macos/README.md)** · On Apple Silicon, install with Homebrew or download the signed DMG from the [macOS release](https://github.com/IlyasYOY/voice-dictation/releases?q=macos-v). The macOS releases are locally signed, not Apple-notarized; macOS may reject them. If replacing a manual installation, [back it up and follow the migration guide](macos/RELEASE.md#safely-migrate-a-manually-installed-copy). Set a shortcut in Settings. For optional automatic insertion, open **Set up automatic insertion**. In System Settings → Privacy & Security, select **System & App Protection Override** on macOS 27.3 or later and **Accessibility** on earlier versions. If offered, use [Choose Apps](https://support.apple.com/en-us/149699) for just the editors you need. If macOS blocks field access or ⌘V, copy the result from History.

```bash
brew tap ilyasyoy/voice-dictation https://github.com/IlyasYOY/voice-dictation.git
brew install --cask --require-sha ilyasyoy/voice-dictation/voice-dictation
```

Build from source if a downloaded build cannot be run. For a development ZIP, run [macOS checks on main](https://github.com/IlyasYOY/voice-dictation/actions/workflows/macos.yml?query=branch%3Amain).

For offline use, expand the local model in **Settings → Recognition**. Download a model, select it and select **Offline** on Android or **Only on Mac** on macOS. A model download needs a connection. With cloud recognition enabled, audio and vocabulary can leave your device when you stop. Optional editing may incur additional API charges. See [Privacy](PRIVACY.md) before dictating sensitive material.

## Compare the clients

| | Android | macOS |
|---|---|---|
| Requirements | Android 8+, 64-bit for Parakeet | macOS 14+, Apple Silicon |
| Native UI | Kotlin, Jetpack Compose | Swift, AppKit and SwiftUI |
| Record anywhere | Floating control beside the keyboard | Hold or toggle shortcuts, pinnable floating control, optional menu bar panel |
| Insert text | Android 13+, eligible input connection and collapsed caret | Accessibility or temporary paste with clipboard restoration, optional replacement of unchanged selection |
| Local recognition | Parakeet Ultra via sherpa-onnx, TinyASR on ARM64 | Parakeet Ultra via FluidAudio and Core ML, TinyASR |
| Cloud | OpenAI transcription and optional editing | OpenAI transcription and optional editing |
| Library | Playback, history, vocabulary and statistics | Playback, history, vocabulary and statistics |
| Desktop or home screen | Three launcher widgets | Dock and optional menu bar controls |

History, credentials and preferences stay separate on each device. Insertion depends on the editor. If the target changes, find the result in History. Neither client presses Send.

## Build and test

Both clients build the pinned TinyASR Rust library. See [native prerequisites](docs/toolchain.md) and the [synthetic speech test](tools/asr/README.md). Run the check for your platform from the repository root.

| Client | Command | Prerequisites |
|---|---|---|
| [Android](android/README.md#build-and-contribute) | `bash android/scripts/check.sh` | JDK 17 or 21, Python 3, SDK 36, Build Tools 35.0.0 |
| [macOS](macos/README.md) | `bash macos/check.sh` | Swift 6.2+, macOS SDK, JDK 17 and Kotlin compiler |

Pull requests build the affected clients. Shared changes run both builds. To check both clients manually, dispatch both workflows. Android builds upload test and lint reports. Only main builds upload the Android debug APK and macOS development ZIP. Main pushes can produce signed releases. PR preview installers are not supported. No personal key, microphone or paid API request is needed. See [Contributing](CONTRIBUTING.md) for device tests and [APK releases](docs/signed-releases.md) for distribution.

[Architecture](docs/architecture.md) · [Client differences and Mac verification](macos/PARITY.md) · [Security](SECURITY.md) · [MIT license](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
