# Real-device release gate

The Windows workspace cannot execute iOS or extension targets. Do not label this release production-ready until the macOS build and these device checks pass.

- [ ] Generate with XcodeGen; build and run XCTest in CI.
- [ ] Register app, extension, and App Group IDs; sign both targets with one team.
- [ ] Import one m4a, mp3, wav, and a long recording from Files; verify audio duration/playback.
- [ ] Import the same bytes twice with different names; confirm one note survives.
- [ ] Share multiple recordings directly from Voice Memos; confirm all arrive after returning to Euno.
- [ ] Try iCloud files still downloading and an unsupported/corrupt file; successful imports must remain available.
- [ ] Deny speech permission; confirm manual transcript paste/save/search works.
- [ ] On supported English speech hardware, process in airplane mode to verify local-only operation.
- [ ] Transcribe a >2-minute recording; compare text around each 45-second boundary and timestamp playback. Boundaries may cut words; overlapping chunks and alignment are future work.
- [ ] Pause and background while processing; confirm queue recovery and retry after termination.
- [ ] Exercise 100-file imports before progressively testing the 800-note target on a charging phone. Measure memory, heat, storage, and battery rather than claiming verified throughput.
- [ ] Edit mood, title, date, topics, reflection, transcript; restart and verify persistence/search.
- [ ] Verify sentiment and topic suggestions with ambiguous and negative text; present them as suggestions.
- [ ] Verify failed queue items have readable errors and retries.
- [ ] Delete a recording and verify it leaves both the index and audio directory.
- [ ] Export audio and transcript; verify expected content in another app.
- [ ] Test VoiceOver, large text, dark mode, and iPad layouts.
- [ ] Configure signed hosted macOS archiving and TestFlight only after the checks above.

