# Euno

A native iPhone voice journal for finding what you talked about and reflecting on how you felt. SwiftUI, iOS 17+, no server, accounts, or paid AI dependency by default (an optional hosted transcription API can be enabled in Settings).

## MVP

- Multi-select audio import from Files and a Voice Memos share extension.
- Streaming SHA-256 duplicate detection and local audio copies.
- Persistent processing queue, pause between chunks, restart recovery, per-note retries.
- Voice-note pipeline: silence trimmed, audio split at pauses, each segment transcribed by Apple Speech (on device), Whisper small.en via sherpa-onnx (on device), or an opt-in hosted Whisper API. Timestamped transcript JSON per note.
- Paste an existing Apple transcript to skip recognition.
- Search across title, transcript, topics, reflection, and mood; filter by self-reported mood.
- Editable titles, dates, topics, mood, and reflections. Audio/transcript export and individual deletion.
- Apple Natural Language wording sentiment and frequent-noun topic suggestions.
- Per-segment delivery measurements: words per minute, articulation rate, pauses, share of time speaking, loudness (LUFS, RMS, peak) and pitch (median, range), plus a pace-over-time summary and chart. These are not emotion predictions.
- All-time counts of mood labels and recurring topics.

## Importing a large library

Voice Memos → Edit → select recordings → Share → Save to Euno. Open Euno afterward to drain the shared inbox. If the extension does not appear, use More in the share sheet or save audio to Files, then use Euno's + button to multi-select it. Start with a small batch to validate the workflow on your phone, then use manageable batches for an 800-note library. Keep Euno foregrounded and plugged in while transcribing.

There is no public API used here to enumerate Apple's private Voice Memos database or automatically extract its native transcripts. To reuse one, copy it from Voice Memos, paste it into Euno's transcript editor, and Save. Import dates come from file creation metadata and may be export dates; correct them manually.

## Build from Windows

SwiftUI cannot be compiled with Apple's iOS SDK on Windows. The included GitHub Actions workflow generates the project on a macOS runner and runs simulator builds and XCTest. Push this repository, open **Actions → iOS build and tests**, and inspect results. Download the generated project artifact if you use a hosted Mac later. CI builds are unsigned simulator builds, not installable iPhone apps.

For TestFlight you still need an Apple Developer membership, signing certificates/profiles, an App Store Connect app, and a hosted macOS/Xcode build service. No signing credentials are included or requested by this project. Signed distribution is not configured yet.

On a Mac or hosted Mac:

```sh
brew install xcodegen
./scripts/fetch-sherpa-onnx.sh
xcodegen generate
open Euno.xcodeproj
```

Select your signing team. Change the app/extension bundle identifiers and `group.com.euno.app` in `project.yml` and `Shared/SharedInbox.swift` to identifiers registered to your team. Enable the same App Group for both targets. Run the Euno scheme on your phone. The generated Config plist/entitlement files are build inputs and should be kept with the generated project.

## Voice-note pipeline

Processing a note runs these steps (`Euno/Pipeline/`):

1. **Decode** to 16 kHz mono (`AudioWorker.decode`).
2. **Detect speech** with an adaptive energy threshold: noise floor = 10th percentile of 30 ms frame levels (digital silence ignored), speech threshold 6–15 dB above it with 3 dB hysteresis. Gaps under 0.12 s are bridged; bursts under 0.08 s dropped (`SpeechActivity`).
3. **Trim** leading and trailing silence.
4. **Split at pauses** of 0.7 s or more. Segments longer than 28 s (Whisper's window) are split at their longest internal pause. Each segment goes to the recognizer with up to 0.15 s padding.
5. **Transcribe** each segment with the backend chosen in Settings (`SegmentTranscriber`).
6. **Measure** each segment: words per minute over its span, articulation rate over speaking time only, speaking share, the pause before it and the pauses inside it, BS.1770 K-weighted gated loudness (LUFS) with RMS and peak dBFS, and YIN pitch (median, 10th–90th percentile, range in semitones, voiced share) (`Prosody`).
7. **Summarize** pace over time: overall and articulation rate, a duration-weighted trend slope (speeding up / slowing down / steady when the fitted change is at least 10%), first-third vs last-third pace, fastest and slowest segments, and 15/30/60 s timeline bins (`VoiceAnalyzer.summarize`).

The report is saved as `Reports/<note id>.json` in Application Support and can be exported from the note ("Export transcript JSON"). Keys are snake_case and times are seconds on the original recording's timeline. A value that cannot be measured is `null`:

```json
{
  "schema_version": 1,
  "source": { "filename": "…m4a", "duration_seconds": 31.765, "analysis_sample_rate": 16000 },
  "transcriber": "whisper-small.en (sherpa-onnx)",
  "trim": { "speech_start": 0.39, "speech_end": 31.41, "leading_silence": 0.39, "trailing_silence": 0.355 },
  "segments": [{
    "index": 1, "start": 8.75, "end": 24.73, "duration": 15.98,
    "text": "God, as a direct consequence of the sin…", "words": 48,
    "words_per_minute": 180.2, "articulation_words_per_minute": 198.0,
    "speaking_time": 14.51, "speaking_share": 0.91, "pause_before": 2.62,
    "pauses": { "count": 4, "total": 1.47, "mean": 0.367, "longest": 0.4 },
    "loudness": { "lufs": -28.8, "rms_dbfs": -30.3, "peak_dbfs": -7.5 },
    "pitch": { "median_hz": 190, "p10_hz": 171, "p90_hz": 210, "range_semitones": 3.6, "voiced_share": 0.49 }
  }],
  "summary": {
    "words_per_minute": 148.9, "articulation_words_per_minute": 195.2, "speaking_share": 0.76,
    "pace_trend": "slowing_down", "pace_trend_words_per_minute_per_minute": -52.4,
    "first_third_words_per_minute": 139.0, "last_third_words_per_minute": 127.6,
    "pauses_between_segments": { "count": 2, "mean": 2.64, "longest": 2.66, "total": 5.28 },
    "bin_seconds": 15,
    "timeline": [{ "start": 0.39, "end": 15.39, "words": 37.6, "words_per_minute": 150.5, "speaking_share": 0.77 }]
  },
  "settings": { "split_pause_seconds": 0.7, "maximum_segment_seconds": 28 }
}
```

(Shortened; the real file has every key in every object.)

### Transcription backends

- **Apple Speech** (default): on device, no download, requires iOS on-device English support.
- **Whisper small.en via sherpa-onnx**: on device. Download the int8 model (~375 MB) from Settings; it is fetched from a pinned Hugging Face revision, SHA-256 verified, and excluded from backups. In a Linux test, Whisper took about 2.6 minutes for 10.6 minutes of audio on 4 x86 threads, with about 1.3 GB peak memory, mostly the model. iPhone speed and memory have not been measured yet.
- **Hosted Whisper API**: any OpenAI-compatible `/audio/transcriptions` endpoint (default `https://api.openai.com/v1`, model `whisper-1`). Off unless selected *and* uploads are allowed in Settings. Only speech segments are uploaded; the analysis stays on the phone. The key is stored in the Keychain (this device only).

The sherpa-onnx xcframeworks (v1.12.20, with onnxruntime) are not committed. `scripts/fetch-sherpa-onnx.sh` downloads them into `Vendor/sherpa-onnx` and checks their checksum, and CI runs it before `xcodegen generate`. `Vendor/SherpaOnnxC/module.modulemap` exposes the C API to Swift as `SherpaOnnxC`.

## Privacy and interpretation

Audio and metadata are stored in Application Support. The share extension stages imports in an App Group container. Files may be included in system backups. No cloud fallback exists: the app checks `supportsOnDeviceRecognition` and sets `requiresOnDeviceRecognition`. If speech support is unavailable, paste a transcript or retry after installing support. Permissions are requested when you start processing, not on launch.

Wording sentiment is a lexical signal, not a diagnosis or a reliable mood reading. Voice emotion classification is not implemented. Mood is self-reported. Speech detection is energy-based: steady loud noise (fans, traffic) can count as speech, other speakers are not separated, and recording gain shifts loudness. Words per minute includes pauses within a segment; articulation rate excludes them. Pitch is a single-voice estimate that can jump an octave on creaky or breathy voice. Topics are frequent noun suggestions rather than semantic summaries. No speaker diarization, semantic vector search, background processing guarantee, automatic emotion inference, or clinical interpretation is claimed.

## Validation

XCTest covers multi-field search, metadata round trips, interrupted-queue recovery, corrupt-index preservation, and empty-text analysis. `VoiceAnalysisTests` uses synthetic audio to check silence trimming, pause splitting, the 28 s cap, pitch accuracy, BS.1770 loudness against a reference sine, the pace trend and timeline, and the JSON schema. A Whisper integration test runs when `EUNO_WHISPER_MODEL_DIR` points to a sherpa-onnx Whisper model; CI downloads tiny.en for it. The platform-independent pipeline code and its tests were also built and run on Linux with Swift 6.0.3 against sherpa-onnx, including Whisper small.en on real speech. Build/test requires Xcode and has not been run from the Windows authoring environment. See `docs/DEVICE_CHECKLIST.md` for the real-device release gate.

## Architecture

`LibraryStore` owns the observable library and foreground queue. `AudioWorker` serializes file hashing, audio decoding, and the acoustic pipeline off the main actor. Recognizers conform to `SegmentTranscriber`; `WhisperTranscriber` runs sherpa-onnx decoding on its own actor. `SpeechService` owns one recognition task with a timeout and one-shot continuation completion. `TextAnalysis` provides local NLP. The extension copies provider files inside their callback lifetime, atomically publishes them to the inbox, and leaves processing to the app.

The JSON index uses atomic replacement. If decoding fails the app preserves the index and disables writes. The queue persists per recording; interrupted recordings restart from their first segment. Search is a local all-term substring scan, appropriate for the initial hundreds-of-notes scope but not a semantic search engine.

## Next release

Validate on-device imports and speech throughput first. Then add chunk-level checkpoints, transcript import matching, a stronger local semantic topic model, date-range trends, full-library export, and an evaluated acoustic emotion model with explicit uncertainty and user correction. Keep personal audio off a backend by default.

