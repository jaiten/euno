# Euno — product spec

**One line:** a private voice journal that helps a person notice what makes them feel better or worse over time, in their own words.

## Who it is for

One person keeping spoken notes about their life, wanting to understand patterns ("When was I happiest this year, and what was going on?") without handing their inner life to a company. Later: people who also want to keep therapy-session recordings or meeting notes in the same private place.

## Core experience

1. **Record or import** a voice note (Voice Memos share sheet, Files, multi-select).
2. **Transcribe** on device (Apple Speech or Whisper small.en); an opt-in hosted API is available but off by default.
3. **Analyze delivery per segment** after trimming silence and splitting at pauses: words per minute, pauses, share of time speaking, loudness, pitch. Shown as a pace-over-time chart.
4. **Check in:** after each note, one tap on a 1–5 mood scale (optional short note). **This is the mood signal.** Voice metrics and wording are *supporting evidence only* and never turned into a mood score.
5. **Catalog:** each entry gets a summary, topics, people, events, emotions (each with the sentence it came from) and commitments ("I'll call Mum on Sunday"). The user can fix or merge names, fix words, mark commitments done, and re-read an entry with another model.
6. **See mood over time:** by day, week and month, with gaps shown as gaps, not zeros.
7. **Find the happiest periods and why:** the best weeks/months by check-in average (minimum number of check-ins), with what was over-represented then (topics, people, events), the person's own quotes, and voice context labelled as such.
8. **Search any date range:** full text and filters (people, topics, mood range, kind), highlighted snippets, jump to the moment in the audio.
9. **Ask Euno:** an assistant that answers questions about the person's entries by reflecting patterns back using **their own words and dates**. Every claim cites an entry date; quotes are verified against the transcript and unverifiable citations are dropped. If the entries do not support an answer, it says so.

## Quality of life

- **Fix names and words in one tap.** Tap a person ("Jon") → choose the right person ("John") or type the spelling → apply here or everywhere → optionally remember it so future transcripts are corrected automatically. "Did you mean Sarah?" suggestions for near-duplicate names. Every correction can be undone.
- Quick check-in after processing, optional daily reminder, commitments list (open/done), "On this day", pinned entries, search presets (this week, last month, this year), export everything, delete everything.

## Secondary (later)

Therapy recordings and meetings use the same pipeline with an entry **kind**. They require a recording-consent confirmation before they are analyzed, are marked in the timeline and filterable, and never go to a hosted model. Speaker separation is not in scope yet.

## Privacy

- **Private by default:** audio, transcripts, analysis and the database live only in the app's sandbox with iOS file protection. No accounts, analytics or ads.
- **Processing is on-device by default.** Transcription: Apple Speech / Whisper. Extraction and the assistant: Apple's on-device model where available, otherwise a basic built-in extractor that needs no network.
- **Hosted processing is opt-in per feature**, shows the destination, sends only what the task needs (speech segments for transcription; one transcript or the retrieved excerpts for the assistant), and is recommended only with a provider/account under a **zero-data-retention** agreement. Keys stay in the Keychain on this device.
- **Full delete:** deleting an entry removes its audio, transcript, segments, links, check-ins tied to it, search index rows and report file; SQLite `secure_delete` overwrites freed pages. "Delete everything" removes all of it, including stored keys and reminders, and optionally the downloaded Whisper model.
- Export everything as JSON so the person owns their data.

## Recording consent

Recording other people may require their consent (all-party consent laws in several provinces/states and countries). Journal notes are assumed to be about the user. Therapy and meeting entries need a consent confirmation ("Everyone recorded agreed") before they are analyzed; the confirmation and its date are stored with the entry.

## Safety

- Transcripts and assistant questions are screened on device for language about suicide or self-harm.
- When it appears, Euno shows a calm support card first: the person's own **safety plan** (warning signs, coping steps, people to contact, professionals), **call or text 988** (Suicide Crisis Helpline in Canada, Suicide & Crisis Lifeline in the US), and **call 911 / local emergency services if in immediate danger**. The card is shown before any analysis.
- The assistant does not analyze self-harm content as a "pattern", does not give clinical advice, and encourages reaching out to a person.
- Screening is a simple phrase match and will miss things; this is stated in the app.

## Not a therapist

Euno is a reflection tool, not a medical device, diagnosis or treatment, and not a replacement for a therapist or crisis service. Mood is self-reported; voice measurements describe delivery (pace, loudness, pitch), not feelings. The assistant can be wrong and says what it is basing an answer on.

## Success measures

Check-in completion rate after notes; weekly return; search and Ask usage; % of assistant answers with ≥1 verified citation; corrections per 100 entries trending down; zero unplanned network calls with hosted options off (verified in airplane mode).

## Non-goals

Emotion detection from voice, diagnosis, social sharing, cloud sync (for now), therapist portals.
