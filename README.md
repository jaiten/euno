# Euno

A native iPhone voice journal for finding what you talked about and reflecting on how you felt. SwiftUI, iOS 17+, no server, accounts, API keys, or paid AI dependency. On iPhones with Apple Intelligence, a gentle on-device companion suggests moods and reflects with you.

## MVP

- Record voice notes in the app (keeps recording with the screen locked), or import from Voice Memos and Files.
- Streaming SHA-256 duplicate detection and local audio copies.
- Persistent processing queue, pause between chunks, restart recovery, per-note retries.
- On-device English (US) transcription, split into 45-second chunks with timestamped playback.
- Reuses the transcript Voice Memos embeds in shared recordings, or a pasted one, to skip recognition.
- Search across title, transcript, topics, reflection, and mood; filter by self-reported mood.
- Editable titles, dates, topics, mood, and reflections. Audio/transcript export and individual deletion.
- Apple Natural Language wording sentiment and frequent-noun topic suggestions.
- Actual audio measurements: speaking pace, average RMS level, quiet-audio fraction. These are not emotion predictions.
- All-time counts of mood labels and recurring topics; a History timeline with a 12-week mood chart.
- Euno's reflection (Apple's on-device Foundation Models, iOS 26+ with Apple Intelligence): a summary, a suggested mood you can accept with one tap, named feelings, a gentle observation, a reflective question, and a weekly look back. Without Apple Intelligence it falls back to a word-choice mood suggestion. It never overwrites your own mood, never diagnoses, and shows crisis resources (988) when a note mentions self-harm. It is not a therapist.

## Getting recordings out of Voice Memos

- **From Voice Memos:** share one recording (••• → Share) or select several (Edit → select → Share) and tap **Euno** (the Save to Euno extension). The sheet closes on its own; the recordings import as soon as Euno comes back to the foreground. If Euno does not appear, enable it under More in the share sheet.
- **From Files:** Open With → **Euno** launches Euno and imports the file immediately; the + button multi-selects audio files.

Either way a note keeps the recording's Voice Memos name and takes its date from the recording date stored in the audio file (falling back to the file date). Re-sharing a recording that is already imported is detected by its SHA-256 and skipped. Start with a small batch to validate the workflow on your phone, then use manageable batches for an 800-note library. Keep Euno foregrounded and plugged in while transcribing.

If a shared recording carries Voice Memos' own transcript (the undocumented `tsrp` metadata box written by iOS 18+), Euno imports it with its timings and skips speech recognition; the note is still analysed for topics, sentiment and audio measurements. This format is not a public API, so when it is absent or changes Euno falls back to on-device transcription, and you can always paste a transcript. Euno cannot browse the Voice Memos library itself. Recordings without an embedded date fall back to the file's creation date, which may be the export date; correct those manually.

## Build from Windows

SwiftUI cannot be compiled with Apple's iOS SDK on Windows. The included GitHub Actions workflow generates the project on a macOS runner and runs simulator builds and XCTest. Push this repository, open **Actions → iOS build and tests**, and inspect results. Download the generated project artifact if you use a hosted Mac later. CI builds are unsigned simulator builds, not installable iPhone apps.

TestFlight: the app icon, privacy manifests, export-compliance flag and versioning are set up. Add your team ID and own bundle ID / App Group to `Signing.local.xcconfig`, then run `scripts/testflight.sh`. Step by step: [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md). No signing credentials are stored in the repo.

On a Mac or hosted Mac:

```sh
brew install xcodegen
xcodegen generate
open Euno.xcodeproj
```

Select your signing team. Change the app/extension bundle identifiers and `group.com.euno.app` in `project.yml` and `Shared/SharedInbox.swift` to identifiers registered to your team. Enable the same App Group for both targets. Run the Euno scheme on your phone. The generated Config plist/entitlement files are build inputs and should be kept with the generated project.

## Privacy and interpretation

Audio and metadata are stored in Application Support. The share extension stages imports in an App Group container. Files may be included in system backups. No cloud fallback exists: the app checks `supportsOnDeviceRecognition` and sets `requiresOnDeviceRecognition`. If speech support is unavailable, paste a transcript or retry after installing support. Permissions are requested when you start processing, not on launch.

Wording sentiment is a lexical signal, not a diagnosis or a reliable mood reading. Voice emotion classification is not implemented. Mood is self-reported. Quiet audio uses a fixed −40 dBFS threshold and is affected by recording gain, background noise, and other speakers. Speaking rate includes silence. Topics are frequent noun suggestions rather than semantic summaries. No pitch extraction, speaker diarization, semantic vector search, background processing guarantee, automatic emotion inference, or clinical interpretation is claimed.

## Validation

XCTest (22 tests) covers search, metadata round trips, queue recovery, corrupt-index preservation, Voice Memos transfer and transcripts, History, the recorder, and the companion (the live on-device AI test skips where Apple Intelligence isn't available). See `docs/DEVICE_CHECKLIST.md` for the real-device release gate.

## Architecture

`LibraryStore` owns the observable library and foreground queue. `AudioWorker` serializes file hashing, audio decoding, chunk preparation, and acoustic measurements off the main actor. `SpeechService` owns one recognition task with a timeout and one-shot continuation completion. `TextAnalysis` provides local NLP. The extension copies provider files inside their callback lifetime, atomically publishes them to the inbox, and leaves processing to the app.

The JSON index uses atomic replacement. If decoding fails the app preserves the index and disables writes. The queue persists per recording; interrupted recordings restart from their first chunk. Search is a local all-term substring scan, appropriate for the initial hundreds-of-notes scope but not a semantic search engine.

## Next release

Validate on-device imports and speech throughput first. Then add chunk-level checkpoints, transcript import matching, a stronger local semantic topic model, date-range trends, full-library export, and an evaluated acoustic emotion model with explicit uncertainty and user correction. Keep personal audio off a backend by default.

