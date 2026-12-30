# Local speech smoke test v1

Freeze the twelve clips and reference text before running any recognizer. Synthetic macOS Milena and Samantha speech, including Russian TTS reading Latin terms. Each app decodes the exact same AAC files. No text editing or network requests during offline inference. Run twice, with hints disabled and with the five unique terms from column four plus «Сосновка» (near сосна) and «Dockyard» (near dock). Score case-folded Unicode letter/number runs with ё mapped to е, preserving Latin/Cyrillic differences. WER = summed token edit distance divided by reference token count per group and pooled. Recall = exact expected term hits / six positive clips. FPR = negative clips with any dictionary word / six negative clips. RTF = summed recognition time / summed media duration. Measure process peak RSS in separate runs per engine. No claim of population accuracy, device throughput or equivalence to public WER.

## Running the opt-in checks

The original recordings, TTS inputs and transcripts stay outside Git.
Use a local build/corpus directory containing 12 mono 24 kHz AAC files
named ru1.m4a through ru4.m4a, en1 through en4 and mixed1 through mixed4.
Add fixtures.tsv in that directory. Each line contains the clip ID without
extension, voice name, reference text and optional single positive term,
separated by tabs. Use six positives in ru2, en2, en3 and mixed1–3, the
dictionary from the runtime tests and only synthetic speech. Keep controls
free of dictionary words. Preserve the SHA-256 list. Compare clients only
on identical bytes. Different fixtures are a new benchmark revision.

On Apple Silicon, build with `bash macos/build-local.sh`. Create a fresh
output directory and run the executable inside the test app with
`--exercise-ui "$PWD/build/corpus" "$PWD/build/mac-ui" "$(uuidgen)" asr`.
Use `asr-tiny` and `asr-parakeet` in separate processes under `/usr/bin/time -l`
for peak resident memory. Each run has its own preferences, model files and
history. It downloads public model files, exercises Settings and runs the
history retry path. Check for the explicit PASS line. The test never uses a
microphone or real key.

On a disposable ARM64 Android emulator install the debug APK and test APK
from `bash android/scripts/check.sh`. Place the same twelve m4a files inside
the debug app's `files/asr/` with `adb -s SERIAL shell -T run-as` and `tee`.
Verify hashes, then run the test with the AndroidJUnitRunner and explicit
serial. Replace SERIAL with the test emulator's serial and run once per
model, first TINY and then PARAKEET. Allow space for both downloads.

```sh
pkg=io.github.ilyasyoy.voicedictation
adb -s SERIAL shell am instrument -w -e asr TINY -e class "$pkg.LocalSpeechRuntimeTest" "$pkg.test/androidx.test.runner.AndroidJUnitRunner"
adb -s SERIAL exec-out run-as "$pkg" cat files/TINY.tsv >build/TINY.tsv
```

Use `-e night yes` for the app's dark theme. The extra mode `-e asr delete`
tests removal with both models present. The test writes only synthetic test
results and UI captures inside that emulator's app data. Keep these files out of Git.
Pass the TSV files and Mac process logs to
`uv run --no-project python tools/asr/score.py build/corpus LOG...`.
The v1 measurements in the Settings captions are fixed reference results.
Re-run on runtime, weights or normalizer changes before updating them.

## Reference run on 2026-12-30

These are debug builds on an ARM64 API 37 emulator and Apple M6.
The 12 files contain 32.607 seconds of speech and padding. Both hint
settings for each of the four client/engine combinations produced
the same WER breakdown. Russian had 0/18 word errors, English 2/25,
and mixed speech 2/23. Pooled WER was 4/66 or 6.1%. Neither punctuation
nor capitalization counts. Differences in spelling across scripts do
count. The errors varied between engines. For instance the mixed Docker
clip produced Cyrillic spellings instead of the exact Latin term.

| Client and engine | Term hits off → on | False positives off → on | Median ms off → on | RTF off → on | Peak process RSS MiB |
| --- | --- | --- | --- | --- | --- |
| Android TinyASR | 2/6 → 2/6 | 0/6 → 0/6 | 177 → 175.5 | 0.066 → 0.065 | 345.6 |
| Android Ultra | 4/6 → 4/6 | 0/6 → 0/6 | 989 → 1151.5 | 0.366 → 0.418 | 1027.8 |
| Mac TinyASR | 2/6 → 2/6 | 0/6 → 0/6 | 122 → 123 | 0.046 → 0.046 | 332.3 |
| Mac Ultra | 4/6 → 4/6 | 0/6 → 0/6 | 248 → 1390.5 | 1.050 → 1.758 | 1345.8 |

Run order was off, then on. Each row measures a whole app process including
the UI and libraries, using VmHWM on Android and time -l on Mac. Memory
attributable to a single model is not isolated. The first Mac Ultra decode
took 31.844 s. Its first CTC pass with Ultra already loaded took 42.160 s.
Dropping the first clip of each pass gives RTF 0.081 and 0.510 respectively.
There was no repeatable accuracy gain on v1. The Mac CTC matching policy
was tightened after a false insertion on these controls. Treat v1 as a
regression check. Evaluate generalization on fresh natural speech.

| Files | Download bytes | Installed bytes |
| --- | ---: | ---: |
| TinyASR including TinyLID and Silero VAD | 39,215,792 | 44,904,906 |
| Android Ultra | 670,694,294 | 670,694,294 |
| Mac Ultra | 632,162,964 | 632,162,964 |
| Mac CTC 110M | 103,860,498 | 103,860,498 |

These sizes sum the logical lengths of the installed files. The TinyASR
archive alone accounts for 33,400,935 download bytes. Settings measures
files on disk after installation. The sizes exclude temporary staging,
filesystem allocation overhead and generated Core ML caches.

TinyASR receives the dictionary via tinyasr_file_set_context. This pinned
runtime extracts up to 32 phrases and can discard common tokens. TinyLID
picks one language per audio segment. Transitions within a segment remain
a limitation. Android Ultra uses sherpa-onnx beam search and stream
hotwords. Mac Ultra checks ASCII terms against audio with the optional
CTC module and conservative matching. Unsupported terms remain in the
user's vocabulary. A correct term may have come from the base model.

A separate diagnostic with 19 synthetic English clips exercised the
shared TinyASR C adapter. Context
changed Fast API to FastAPI, Olima to Ollama and Versal to Vercel.
Those clips do not enter v1 or the in-app numbers. No published WER or
measurements from alternative exports enter these tables.
