# Privacy and data flow

Voice Dictation has separate Android and macOS clients. Neither synchronizes history or credentials with the other.

## macOS

- **Local files.** Recordings, transcripts, edits, vocabulary and diagnostics live on this Mac. The app keeps the existing Application Support directory named `Klyaksa Prototype` for compatibility. History defaults to 100 entries. Saving a new recording prunes old entries over the limit. Temporary PCM files support crash recovery. The app does not separately encrypt these files. Backups and exported files may outlive deletion.
- **Credentials and requests.** The personal OpenAI key is stored in Keychain. With cloud recognition enabled, stopping a recording or requesting a retry can upload the audio and vocabulary. The optional editing check sends the transcript. Editing sends the original text, editing instructions and any explicit reasoning effort for the selected model. Model refresh contacts OpenAI. A request can incur charges even after cancellation or local fallback. Only on Mac disables OpenAI requests while preserving the key. Explicit downloads of Parakeet Ultra, its optional CTC vocabulary model and TinyASR contact Hugging Face. New files live under Application Support/Voice Dictation/Models. Existing shared FluidAudio files are read in place and cannot be removed in Settings.
- **Editor access.** Optional Accessibility access lets the app identify and recheck a supported focused field. With cloud recognition, a saved key and text context enabled (off by default), the visible pinned control checks nearby text locally while idle. Brackets mean context is available. An explicit cloud stop can send a fresh excerpt of up to 160 UTF-16 units before and 80 after the caret. History replay, local recognition, selections and the browser address bar omit context. Context is not saved.
- **Insertion.** The app can replace an unchanged selection if allowed. Direct insertion uses Accessibility. Automatic mode uses temporary paste in Chrome and ChatGPT. The app holds restorable clipboard data in memory and restores it unless another copy intervenes. Clipboard history and sync can retain the transcript. Verification may compare up to 4,096 UTF-16 units of inserted text locally. An uncertain result is never automatically pasted again. New Chrome composer compatibility cases are insertion-only: they do not expand editor context for cloud recognition. See [Mac behavior](macos/README.md).
- **Diagnostics.** Export is manual. Review any archive before sharing and keep screenshots, personal dictation and API keys out of public reports.

## Android

The remaining sections describe the Android app. This describes the shipped code, not a promise about a phone's OS, a document provider, another app or OpenAI's account-specific policies. No separate project account or developer-operated transcription server is required. You supply your own OpenAI API key.

## What stays on your device

| Data | Storage and lifetime |
| --- | --- |
| Audio and original/processed text | App-private, no-backup recording repository. Record starts locally. When a new recording is kept, the configurable count limit (100 by default) removes the oldest saved entries and their audio and text. Changing the limit alone does not remove existing entries. Audio and text are **not separately encrypted by the app**; Android app isolation/device storage protection still apply. |
| Dictation statistics | Computed on-device from up to 100 retained history entries. Optional recognition/editing duration and the last successful editing model are saved in the same private record and deleted with it. The statistics screen makes no network request. |
| API key | AES-GCM ciphertext plus a random IV in private preferences; encryption key in Android Keystore. Forget key removes the payload and Keystore alias, not your saved history. This does not protect against every rooted/compromised device or process inspection. |
| Vocabulary | App-private no-backup vocabulary repository. Terms persist until you change/delete them. |
| Text editing settings | Model, editing options and prompt in a private settings file. A prompt can contain personal data; it is not an API key and is not encrypted by this settings store. |
| Floating-control position and preferences | Private local preferences. |
| Diagnostics | A bounded app-private no-backup event store; details below. |

The manifest disables Android backup, and both backup rule files exclude cloud backup/device transfer domains. OS/vendor behavior, rooted backups and copies you export yourself are outside the app's control. Uninstalling/clearing app storage normally removes app-private data; there is no project cloud restore. Deletion is ordinary file deletion, not a secure-erasure guarantee.

## What leaves the device and when

Downloading Parakeet Ultra or TinyASR from Settings sends only requests for fixed, integrity-checked model files to Hugging Face. It does not send audio, vocabulary, history, or the API key. Installed model files live in app-private no-backup storage. Local inference reads the saved audio and, when enabled, vocabulary on-device and skips the optional online editing step. If the cloud request already started before fallback, audio may have reached OpenAI; fallback does not retract it. An explicit OpenAI replay sends the original audio as usual.

**Settings → Recognition → Offline** disables new OpenAI API requests, including recognition, manual history replay, text checks, text editing and model list refresh. Switching on cancels outstanding requests, but cannot recall bytes transmitted before the change. The saved key is not deleted. Explicitly downloading a model still connects to its host and is separate from speech processing.

Release composition uses HTTPS `api.openai.com` directly, with the saved key in the Authorization header. The network client disables redirects and automatic retries; history retries are explicit actions. Standard network metadata such as the source IP reaches the provider.

| Action | Request/data |
| --- | --- |
| Stop a recording with a usable key, or explicitly retry saved audio | One multipart POST to `/v1/audio/transcriptions`: recorded M4A audio, model `gpt-transcribe`, output format and any saved vocabulary terms as `keywords[]`. Audio is not continuously streamed. An explicit floating Stop may also send the bounded cursor excerpt as `prompt` (see below). |
| **Only when needed** enabled for online automatic editing | An additional POST to `/v1/decisions` with the recognised transcript and a fixed disfluency check. No audio, history, vocabulary list, or user editing prompt is sent to Decisions. A confident skip avoids the text-editing request; uncertainty or a failed check falls back to normal editing. This check may incur API charges and is never used for manual history edits. |
| Enabled text post-processing after recognition, or explicitly reprocess a history item | A separate POST to `/v1/responses`: the original transcript, selected model, editing prompt and any explicit reasoning effort, with `store:false`. No audio, tools or conversation history is attached. This may incur additional API charges. |
| Refresh model list | Explicit authenticated GET `/v1/models`; no dictation or prompt is attached. Opening settings alone does not make this request. |
| Billing button | Opens the official OpenAI billing page in an external browser. The fixed URL contains no API key or dictation. Browser/account cookies are managed by that browser and OpenAI. |

Recording works without a key. If no usable key exists, or recognition fails, the app retains recoverable local data for an explicit retry. A transcription may already have reached the provider when you cancel or a connection fails; cancellation cannot retract a received request or guarantee no charge. The original transcript is saved before optional text editing; a failed second stage does not silently insert the original instead.

`store:false` is not a promise of zero provider retention. Provider data controls vary by endpoint and account; review [OpenAI's current data-controls documentation](https://developers.openai.com/api/docs/guides/your-data) and your account settings before sending sensitive material. API billing/credits and model access belong to the API account; a ChatGPT subscription by itself does not establish this key's available API quota.

The release app has no analytics/advertising/crash-upload SDK or automatic diagnostic upload in its declared runtime composition. Debug-only localhost transports and synthetic credentials are separate test fixtures and are not release entrypoints.

## Android home-screen widgets

Adding a widget deliberately displays selected local data to the Android launcher and anyone who can see that home screen. Statistics shows totals and pace; History displays saved recording dates, durations and a small waveform image derived from each visible recording. Transcripts and audio files are not shared with the launcher; Play opens the app and plays the selected local audio there. Custom words shows the terms you saved. Remove a widget to stop displaying its data on that home screen. Widget actions themselves do not send data over the network; adding and deleting terms use the same local vocabulary as the app.

## Other apps, clipboard and the floating control

Accessibility is optional, disclosed before enablement, and Android enforces its service permission. The service can inspect the focused editable node/window and input metadata needed for the control. Around final insertion it may read bounded surrounding text transiently to validate/confirm the write. It does not save a screen/field dump or log another app's package/field text. The Android permission is broad: enable it only if you trust this app and revoke it in Android Accessibility settings when not needed.

With the Android 13+ floating control, **Settings → OpenAI → Text near the cursor** defaults on. An inline notice offers **Use context** and **Without context** before any editor excerpt is sent; users can also choose via the disclosed setting. Brackets indicate an eligible readable excerpt, not a network request. The app briefly reads up to 160 UTF-16 units before and 80 after the collapsed caret through the focused editor's own input connection. It takes a fresh sample only for the original eligible field and selection when an explicit Stop is routed to the cloud. It does not send the excerpt for the main screen, history replay/retry, safety stops, local recognition, Decisions, or the editing model. The snippet is not stored, logged or shown as a preview. Unsupported or sensitive editors, missing cursor offsets, selections and active composition omit context; editors that fail to mark sensitive data are not reliably identifiable. Turn this setting off for sensitive work.

On Android 13+, the app may commit text once to the originally captured supported input connection, after revalidating focus, session, caret, composition, lock/keyboard and field policy. It never presses Send, replaces the whole field, retargets a saved history retry or automatically repeats an uncertain write. Unsupported versions/editors use explicit Copy. Password, numeric/payment and other excluded fields remain restricted; this policy cannot prove that every app labels sensitive fields correctly.

Copy writes the selected transcript version to Android's clipboard. Paste in key setup reads the clipboard only after your action. Clipboard text can be exposed to the OS, keyboard, other eligible apps, previews or clipboard managers; the app cannot recall copies from them. Screenshots are allowed, so screenshots and screen sharing may expose displayed content.

During floating recording and processing, the visible overlay requests that the screen stay on. It does not bypass manual power-off or the lock screen and does not guarantee capture/upload continuation while locked.

## Diagnostics and reports

Diagnostics accept only fixed area/action/code enums, a timestamp and an optional numeric HTTP status. They do not record audio, original/processed text, prompts, vocabulary, keys, headers, response bodies, URLs, exception messages, stack traces, clipboard contents, device identifiers or other-app editor data. The store is limited to 7 days / 1 MiB / 16 segments and is pruned while running and before export; an inactive app does not run a deletion task. Queued events can be lost on abrupt termination.

Settings → **Save logs ZIP** writes `events.jsonl`, `manifest.json` and `README.txt` to a location you choose with Android's document picker. The manifest includes numeric app version and Android API plus queue/storage counters. Saving does not upload/share it. The destination provider may sync it according to its own settings. Exported copies survive internal retention and are your responsibility; review them and the surrounding report before sharing. Do not attach personal audio, private document screenshots or API keys to a public issue.

See [diagnostic implementation details](docs/diagnostics.md) and [privacy evidence](docs/privacy-evidence.md). Questions can be raised without personal data in a repository issue. For a suspected vulnerability, follow the repository's security-reporting guidance.
