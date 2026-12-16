# Real-device release gate

The Windows workspace cannot execute iOS or extension targets. Do not label this release production-ready until the macOS build and these device checks pass.

- [ ] Generate with XcodeGen; build and run XCTest in CI.
- [ ] Register app, extension, and App Group IDs; sign both targets with one team.
- [ ] Import one m4a, mp3, wav, and a long recording from Files; verify audio duration/playback.
- [ ] Import the same bytes twice with different names; confirm one note survives.
- [ ] Share multiple recordings directly from Voice Memos with Save to Afterword; confirm all arrive after returning to Afterword with their Voice Memos titles and recording dates.
- [ ] Share a Voice Memos recording that shows a transcript in Voice Memos; confirm Afterword's note has that transcript immediately and no speech prompt appears.
- [ ] In Files, Open With → Afterword on an m4a; confirm Afterword opens and imports it immediately.
- [ ] Try iCloud files still downloading and an unsupported/corrupt file; successful imports must remain available.
- [ ] Record a note, lock the screen mid-recording, unlock and save; confirm the full length is kept and it transcribes. Take a phone call while recording and confirm it pauses cleanly.
- [ ] Deny speech permission; confirm manual transcript paste/save/search works.
- [ ] On supported English speech hardware, process in airplane mode to verify local-only operation.
- [ ] Transcribe a >2-minute recording; compare text around each 45-second boundary and timestamp playback. Boundaries may cut words; overlapping chunks and alignment are future work.
- [ ] Pause and background while processing; confirm queue recovery and retry after termination.
- [ ] Exercise 100-file imports before progressively testing the 800-note target on a charging phone. Measure memory, heat, storage, and battery rather than claiming verified throughput.
- [ ] Edit mood, title, date, topics, reflection, transcript; restart and verify persistence/search.
- [ ] On an Apple Intelligence iPhone, check reflections on neutral, happy, sad and mixed notes: they should stay close to what was said and never diagnose. Say a crisis phrase in a test note and confirm the 988 support card appears. On a non-Apple-Intelligence iPhone, confirm the basic suggestion and explanation appear.
- [ ] On a non-Apple-Intelligence iPhone (e.g. 13 Pro): AI Model & Memory → Google Gemini → paste a free key → Test with a Sample Note shows "Working". Reflect on a note and confirm the footer says "Written by … via Google Gemini". Turn on airplane mode and reflect: the basic suggestion appears with a readable reason.
- [ ] Mention a person or habit in two notes; confirm "Afterword will remember" appears, the memory shows in What Afterword Remembers, and the second note's reflection uses it. Delete the first note and confirm its memories go too. Run Reflect on N Earlier Notes on 10+ notes and confirm it paces without rate-limit failures.
- [ ] Verify sentiment and topic suggestions with ambiguous and negative text; present them as suggestions.
- [ ] Verify failed queue items have readable errors and retries.
- [ ] Delete a recording and verify it leaves both the index and audio directory.
- [ ] Export audio and transcript; verify expected content in another app.
- [ ] Test VoiceOver, large text, dark mode, and iPad layouts.
- [ ] Configure signed hosted macOS archiving and TestFlight only after the checks above.

