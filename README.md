# Afterword

A native iPhone voice journal for finding what you talked about and reflecting on how you felt. SwiftUI, iOS 17+, no server, accounts, or paid AI dependency. On iPhones with Apple Intelligence, a gentle on-device companion suggests moods and reflects with you; on older iPhones you can plug in a free AI model (Google Gemini, Groq, or Ollama on your own Mac).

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
- Afterword's reflection (Apple's on-device Foundation Models, iOS 26+ with Apple Intelligence): a summary, a suggested mood you can accept with one tap, named feelings, a gentle observation, a reflective question, and a weekly look back. Without Apple Intelligence it can use a free AI model you set up (below), and otherwise falls back to a word-choice mood suggestion. It never overwrites your own mood, never diagnoses, and shows crisis resources (988) when a note mentions self-harm. It is not a therapist.

## Getting recordings out of Voice Memos

- **From Voice Memos:** share one recording (••• → Share) or select several (Edit → select → Share) and tap **Afterword** (the Save to Afterword extension). The sheet closes on its own; the recordings import as soon as Afterword comes back to the foreground. If Afterword does not appear, enable it under More in the share sheet.
- **From Files:** Open With → **Afterword** launches Afterword and imports the file immediately; the + button multi-selects audio files.

Either way a note keeps the recording's Voice Memos name and takes its date from the recording date stored in the audio file (falling back to the file date). Re-sharing a recording that is already imported is detected by its SHA-256 and skipped. Start with a small batch to validate the workflow on your phone, then use manageable batches for an 800-note library. Keep Afterword foregrounded and plugged in while transcribing.

If a shared recording carries Voice Memos' own transcript (the undocumented `tsrp` metadata box written by iOS 18+), Afterword imports it with its timings and skips speech recognition; the note is still analysed for topics, sentiment and audio measurements. This format is not a public API, so when it is absent or changes Afterword falls back to on-device transcription, and you can always paste a transcript. Afterword cannot browse the Voice Memos library itself. Recordings without an embedded date fall back to the file's creation date, which may be the export date; correct those manually.

## Build from Windows

SwiftUI cannot be compiled with Apple's iOS SDK on Windows. The included GitHub Actions workflow generates the project on a macOS runner and runs simulator builds and XCTest. It only runs when you start it: open **Actions → iOS build and tests → Run workflow**, then inspect the results. Download the generated project artifact if you use a hosted Mac later. CI builds are unsigned simulator builds, not installable iPhone apps.

TestFlight: the app icon, privacy manifests, export-compliance flag and versioning are set up. Add your team ID and own bundle ID / App Group to `Signing.local.xcconfig`, then run `scripts/testflight.sh`. Step by step: [docs/TESTFLIGHT.md](docs/TESTFLIGHT.md). No signing credentials are stored in the repo.

On a Mac or hosted Mac:

```sh
brew install xcodegen
xcodegen generate
open Afterword.xcodeproj
```

Select your signing team. Change the app/extension bundle identifiers and `group.com.afterword.app` in `project.yml` and `Shared/SharedInbox.swift` to identifiers registered to your team. Enable the same App Group for both targets. Run the Afterword scheme on your phone. The generated Config plist/entitlement files are build inputs and should be kept with the generated project.

## Check-ins

A 30-second daily check-in with no recording: a mood plus energy, sleep, stress and connection rated 1–5, and an optional line of text. Home shows today's check-in, or a prompt with your streak. History charts the last 30 days, says when a measure has shifted by half a point or more over two weeks, and counts check-in moods in the mood chart. An optional daily reminder is a local notification. Reflections see the week of check-ins before a note, and the weekly reflection uses them too. Stored in `checkins.json` with file protection.

## AI model for older iPhones

**Afterword AI (built in).** `server/` is a small Vercel function that forwards reflection requests to Gemini with Afterword's own key, with usage limits and no logging of content. Builds with `AFTERWORD_AI_HOST` and `AFTERWORD_AI_TOKEN` set in `Signing.local.xcconfig` use it by default, so nobody enters a key. Setup: [server/README.md](server/README.md).

**Your own model.** In **… → AI Model & Memory** you can instead pick a provider. Any OpenAI-compatible endpoint works:

| Provider | Cost | Privacy | Setup |
| --- | --- | --- | --- |
| Google Gemini (default `gemini-flash-latest`) | Free tier | Free-tier prompts may be used by Google to improve products and read by reviewers | Get a key at aistudio.google.com/apikey and paste it in |
| Groq (`openai/gpt-oss-120b`) | Free tier | May retain requests up to 30 days | Key from console.groq.com/keys |
| Ollama on your Mac | Free | Nothing leaves your Wi-Fi | `OLLAMA_HOST=0.0.0.0 ollama serve`, then enter `http://<mac>.local:11434/v1` |
| Custom | Varies | Varies | Base URL + model (+ optional key) |

Keys are kept in the Keychain (this device only), never in the repo. Requests are paced for free-tier limits, retried on 429/5xx, and fall back to the basic suggestion with a visible reason if the model fails. Crisis detection runs locally and always shows support, whatever the model says. **Test with a Sample Note** checks the connection; **Reflect on N Earlier Notes** upgrades old basic reflections, oldest first.

### Memory

After each reflection the model may note up to three lasting facts ("Has a close friend, Sam"). These are stored on the device in `memories.json` with file protection, deduplicated, consolidated by the model past 60, and capped at 80 (your own entries are kept first). Each reflection gets these memories plus your five most recent earlier notes and three earlier notes on the same topics. You can add, edit or delete memories, turn learning off, or forget everything; deleting a note forgets what was learned from it.

## Privacy and interpretation

Audio and metadata are stored in Application Support. The share extension stages imports in an App Group container. Files may be included in system backups. Speech has no cloud fallback: the app checks `supportsOnDeviceRecognition` and sets `requiresOnDeviceRecognition`. If speech support is unavailable, paste a transcript or retry after installing support. Permissions are requested when you start processing, not on launch.

Wording sentiment is a lexical signal, not a diagnosis or a reliable mood reading. Voice emotion classification is not implemented. Mood is self-reported. Quiet audio uses a fixed −40 dBFS threshold and is affected by recording gain, background noise, and other speakers. Speaking rate includes silence. Topics are frequent noun suggestions rather than semantic summaries. No pitch extraction, speaker diarization, semantic vector search, background processing guarantee, automatic emotion inference, or clinical interpretation is claimed.

## Validation

XCTest (90 tests) plus `server/` Node tests (10) covers search, metadata round trips, queue recovery, corrupt-index preservation, Voice Memos transfer and transcripts, History, the recorder, the companion, the cloud AI client (mocked network: retries, rate limits, unsupported options, bad replies) and memory. The live Apple Intelligence test skips where it isn't available; the live Gemini test runs only with `TEST_RUNNER_GEMINI_API_KEY` set. See `docs/DEVICE_CHECKLIST.md` for the real-device release gate.

## Architecture

`LibraryStore` owns the observable library and foreground queue. `AudioWorker` serializes file hashing, audio decoding, chunk preparation, and acoustic measurements off the main actor. `SpeechService` owns one recognition task with a timeout and one-shot continuation completion. `TextAnalysis` provides local NLP. The extension copies provider files inside their callback lifetime, atomically publishes them to the inbox, and leaves processing to the app.

The JSON index uses atomic replacement. If decoding fails the app preserves the index and disables writes. The queue persists per recording; interrupted recordings restart from their first chunk. Search is a local all-term substring scan, appropriate for the initial hundreds-of-notes scope but not a semantic search engine.

## Next release

Validate on-device imports and speech throughput first. Then add chunk-level checkpoints, transcript import matching, a stronger local semantic topic model, date-range trends, full-library export, and an evaluated acoustic emotion model with explicit uncertainty and user correction. Keep personal audio off a backend by default. If you add a cloud AI model, transcripts, memories and related-note summaries go to that provider; audio never does.

