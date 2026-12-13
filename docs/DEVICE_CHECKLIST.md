# Real-device release gate

The Windows workspace cannot execute iOS or extension targets. Do not label this release production-ready until the macOS build and these device checks pass.

- [ ] Fetch sherpa-onnx, generate with XcodeGen; build and run XCTest (including the Whisper tiny.en integration test) in CI.
- [ ] Register app, extension, and App Group IDs; sign both targets with one team.
- [ ] Import one m4a, mp3, wav, and a long recording from Files; verify audio duration/playback.
- [ ] Import the same bytes twice with different names; confirm one note survives.
- [ ] Share multiple recordings directly from Voice Memos; confirm all arrive after returning to Euno.
- [ ] Try iCloud files still downloading and an unsupported/corrupt file; successful imports must remain available.
- [ ] Deny speech permission; confirm manual transcript paste/save/search works.
- [ ] On supported English speech hardware, process in airplane mode to verify local-only operation.
- [ ] Transcribe a >2-minute recording with each backend; check that segment boundaries fall in pauses and that tapping a segment plays from its start.
- [ ] Download the Whisper model on Wi-Fi, cancel and resume once, then process a 10-minute note in airplane mode. Measure time, peak memory (Xcode memory gauge), heat and battery on the oldest supported phone.
- [ ] Hosted API: confirm nothing is uploaded until both the backend is selected and uploads are allowed; check errors for a wrong key and for no network.
- [ ] Compare the pace, pause and pitch numbers against a hand-timed recording, in a quiet room and with background noise. Export the JSON and validate it in another app.
- [ ] Pause and background while processing; confirm queue recovery and retry after termination.
- [ ] Exercise 100-file imports before progressively testing the 800-note target on a charging phone. Measure memory, heat, storage, and battery rather than claiming verified throughput.
- [ ] Edit mood, title, date, topics, reflection, transcript; restart and verify persistence/search.
- [ ] Verify sentiment and topic suggestions with ambiguous and negative text; present them as suggestions.
- [ ] Verify failed queue items have readable errors and retries.
- [ ] Delete a recording and verify it leaves both the index and audio directory.
- [ ] Export audio and transcript; verify expected content in another app.
- [ ] Test VoiceOver, large text, dark mode, and iPad layouts.
- [ ] Configure signed hosted macOS archiving and TestFlight only after the checks above.

