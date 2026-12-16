# Afterword: UX review 2

Screens: `design/ui-review-2/01`–`18`. The first review (`design/ui-review/REVIEW.md`) was about the visual system: colour roles, contrast, stock screens, spacing. Most of it has landed, so this pass looks at what using the app every day feels like.

**Screenshot notes.** `05-note-middle` and `06-note-bottom` are nearly the same frame (both start at Follow-ups), so the key points and quotes cards weren't captured. `17-home-dark` is scrolled past the greeting. Everything else matches its name.

---

## 1. Verdict

The look is right. The warm paper, the oxblood, the serif AI voice and the four feeling colours feel calm and grown-up, and the app no longer looks like a mix of Settings and a journal. What lets it down is the **content layer**. The same week is summarised three different ways (Home, the week sheet, History). Feelings appear as percentages in five places. Every row carries a status sparkle. The note page asks you to read four AI paragraphs before you reach anything of your own. The result is easy to look at but slow to *understand*, and it isn't yet fun: nothing reacts when you record, finish a check-in or return the next day. The next step is to remove repetition and make a few moments feel good, not to add more chrome.

---

## 2. Top 10 changes (ranked by day-to-day impact)

### 1. One story per week, not three. Effort: M
**Wrong:** On `01-home`, the week card reads "…with a quiet pride and hope in your work moments." On `01b` (seconds later) it's a shorter sentence. `02-week-top` repeats that sentence as its headline, and `12-history`'s "This week" card has a third version ("…and now proud, hopeful—working with coworkers."). The week sheet is also labelled **"The last 7 days"** (`WeekDetailView.start = now − 7 days`), while History says **"This week, Dec 13–19"**. Those are two different windows with the same name.
**Fix:** Make `WeekOverview` the single source. `HistoryView`'s `PeriodSummary` for the current week should read `library.weekOverview.feeling`, not generate its own. Pick one window: use the calendar week everywhere and change `WeekDetailView.start` to `Calendar.current.dateInterval(of: .weekOfYear, for: .now)!.start`. Rename the eyebrow from "The last 7 days" to "This week · Dec 13–19". Only regenerate when `weekFingerprint` changes *and* the sheet isn't on screen, so the text never rewrites while you're reading it.

### 2. Retire the percentages. Effort: S
**Wrong:** "tired 40%, nervous 30%, relieved 30%" (`04`), "nervous 30% · tired 23% · hopeful 17% · proud 17%" (`02`, `12`), and **two** identical 45/35/20 blocks on `14-patterns`. For a 16-second voice memo these numbers are false precision, and they make reflection feel like a lab report. That works against "grounding".
**Fix:** Keep the coloured ribbon (it's lovely) and drop the numbers from the text. In the note header (`NoteDetailView.headerSection`), show the words in order of weight using size, not digits: the first word at `Theme.Fonts.reflection` (22 pt), the rest at 17 pt in their `…Text` colours, e.g. *mostly tired, some nervousness, a little relief*. The words "mostly / some / a little" come from share bands (≥0.4, ≥0.2, else). Keep percentages only in the VoiceOver label (InsightsView line 97 already does this) and in Patterns' family list.

### 3. Lead the note with the takeaway; fold the retelling. Effort: M
**Wrong:** `04-note-top`: under "AFTERWORD", the first thing you read is a 6-line retelling of what you just said ("You talked about taking a long walk…"). The **takeaway**, the one line worth keeping, comes second. Then an italic grey observation, then a question card. That's about 180 words of AI before you see anything of your own. "Your feelings" and "Add your own thoughts…" are pushed down to `05`.
**Fix:** In `reflectionSection`, reorder to: takeaway (ember rule, 20 pt serif medium) → question card → "What you said" as a `DisclosureGroup` that holds the summary, collapsed by default when the transcript is under 150 words. Move the observation into that disclosure too. Move the "Add your own thoughts…" editor directly under the question card, labelled **"Your words"**, so the page reads AI → you → AI. Delete the separate "Your feelings" section: make the header feeling line itself tappable to open `FeelingEditor`, with a small `pencil` glyph after it.

### 4. Kill the status sparkle on healthy rows. Effort: S
**Wrong:** Every `NoteRow` (`01b`, `03`, `08`, `12`) ends in an ember ✦ meaning "reflected on". That's the normal state, so it's noise. It also needs a four-item legend in Help (`16`), which is a sign the icon system is doing too much.
**Fix:** In `AIStatusIcon`, render nothing for `.deep`. Show a spinner only while working and the warning only on failure. Use the faint sparkle for "not yet", made tappable to reflect now. Cut Help's "Icons on your notes" down to the two states you can actually see.

### 5. Make check-in two taps when you want it to be. Effort: M
**Wrong:** `09 → 10 → 11` is three screens every time. On `10`, **"How strongly?"** appears only after a selection and is hidden under the "Next: calm" button, so in practice it's never seen. On `11`, the "Anything on your mind?" field sits under "Save check-in", and the "I'm feeling **calm**" hero takes 300 pt.
**Fix:**
- In `EmotionPicker`, move the intensity row to directly under the first chip block, always visible but dimmed (`opacity 0.4`, disabled) until a word is picked.
- Replace the single bottom button with two: a primary **"Save"** (saves now with `doing/with` empty) and a secondary text button **"Add context"** that pushes `.details`. Most days you'll tap tile → word → Save.
- In `CheckInDetails`, shrink the hero to one line ("I'm feeling **calm**", 22 pt) and add `Color.clear.frame(height: 96)` at the end of the scroll content so the text field clears the button.

### 6. One vocabulary for feelings. Effort: S
**Wrong:** The tile says **Calm** (`09`), the next screen's title says **Settled** (`10`), the other rows say **Tense / Bright / Heavy**, and Patterns says **Tense / Heavy / Settled** (`14`). The home filter menu (`LibraryView` toolbar) still uses the old `Mood` set (happy, excited, sad, anxious, frustrated, mixed), which matches nothing on screen.
**Fix:** Family names are the system's nouns, so show them. On each grid tile, add `Eyebrow(area.plainName)` above the big word ("SETTLED / Calm / content, relaxed"). On `EmotionPicker`, title the screen with the tapped word ("Calm") and keep the family as the eyebrow. Rebuild the filter `Picker` on `FeelingArea.allCases` (four families plus "All notes"), using the tile colours as the label symbols.

### 7. The failed note should solve itself in one place. Effort: S
**Wrong:** One problem gets three phrasings: "Couldn't hear this one yet. Tap to try again." (row, `01b`), "Couldn't transcribe this one" plus "Speech recognition couldn't run on this device just now." (`18`), and Help's "Couldn't reach the AI" with a *triangle* (the row uses a *circle*). On `18`, "Try again" renders in ink, not accent, so it doesn't look tappable. "Add a transcript" is two cards further down, and the title is "Recording Dec 16 at 1.…", truncated and greyed.
**Fix:** In `failureSection`, use one line, "Couldn't make out this one", with three inline buttons in `Theme.accent`: **Try again · Type it · Delete**. A 4-second note is often a pocket recording, and Delete should be one tap. Use the same copy in `NoteRow.failedText`. For untitled notes, set the title to "A 4-second note" (duration-based) at `Theme.ink` and `.lineLimit(2)`, never a timestamp. The timestamp is already in the eyebrow.

### 8. One name for the AI. Effort: S
**Wrong:** "Afterword" (eyebrows), "the AI" (`13` "Found by the AI", `14`, `16`, Memory toggle "Let the AI hear my voice"), "Apple Intelligence" (`12` footer, `15`), "Afterword AI" (Help). It reads as three different actors reading your diary.
**Fix:** The voice is **Afterword**, everywhere. The engine is mentioned once, in Memory: "Afterword runs on Apple Intelligence, on this iPhone." Rewrite: `PeopleView` "Afterword noticed these people in your notes." Memory: "Let Afterword hear how I sound". History footer: delete it and keep the Rewrite button. Help: "Afterword has read this note."

### 9. Week sheet: move Rewrite off the close position, fix the legend. Effort: S
**Wrong:** `02/03`: a lone ↻ sits top-left, where the thumb expects Close or Back, and it discards the AI's text. The ribbon has **5** segments but the legend lists **4** (relieved is missing). The three solid oxblood mic discs on "Questions to sit with" are the heaviest objects on the sheet.
**Fix:** Remove the leading toolbar item in `WeekDetailView`. Put "↻ Rewrite" at the bottom of the Afterword card, as History already does. Show every legend item, or group the tail as "+1 more". Make the question rows `Button`s over the whole row with a 17 pt `mic` glyph in `Theme.accent`, no fill.

### 10. History: chips that don't look like buttons. Effort: S
**Wrong:** On `12` and `02`, "+ Evening walks" and "− Presentation" read as *add/remove* controls in neutral grey wells.
**Fix:** Drop the glyphs. Tint "Helped" chips with `Palette.sage.opacity(0.14)` and `sageText`, and "Weighed on you" with `Palette.dusk.opacity(0.14)` and `duskText`. That's the existing family system doing the work. If they open filtered search (see QoL), add a trailing `chevron.right` at caption size.

---

## 3. Per-screen notes

**01 / 01b Home**
- The week card and the toolbar both show a spinner at once (`WeekOverviewCard` `ProgressView` plus toolbar `busy`). Keep only the toolbar one.
- On `01` the week reflection is 5 lines at 22 pt and pushes today's notes below the fold. Cap `WeekOverview.fit` at about 110 characters (2–3 lines).
- The greeting subtitle "3 notes this week. Nice to hear from you." is fine. Make "3 notes" tappable to open History.
- After you've checked in, the check-in card has no affordance. Add the trailing chevron the empty state already has.
- Follow-up rows show `arrow.turn.up.left` (↳) before the title with no explanation. Use "Reply ·" in the meta line instead.

**02 / 03 Week sheet**
- The story paragraph is 14 lines of 20 pt serif with no break. Split it at day boundaries into 2–3 paragraphs and set `lineSpacing(3)`.
- "Notes this week" repeats Home's list exactly. Collapse it to "3 notes →".

**04–06 Note**
- About 100 pt of dead space between the toolbar and the eyebrow (`04`). Reduce the header top padding to around 8 pt.
- The "You spoke quickly…" observation is grey italic at `ink2` on `card`. It's readable but feels like a disclaimer. Fold it (see #3).
- The Details card's "Topics: presentation, sister" is an uneditable-looking row. Show the topics as neutral chips.
- The footnote "Wording and audio measurements are rough signals…" belongs only inside Audio details.

**07 Transcript**
- The `highlighter` icon sits beside the toolbar's **Edit** and reads as a pencil. Swap it for a 10 pt swatch of the highlight colour.
- "56 words · tap a paragraph to hear it" on a one-paragraph transcript: only show the hint when `paragraphs.count > 1`.
- A short transcript leaves two-thirds of the screen blank above the player. Use larger body text for short transcripts (`.title3` under 120 words). It reads like a quote.

**08 Menu**
- Six destinations, with "Check in" duplicating the home card. Patterns (`14`) is thin enough to become a "Patterns" segment in History. Then the menu is History · People · Memory · Help.

**09 Check-in grid**
- "Stressed" sits higher than "Happy" because its subtitle wraps. Give the subtitle `.lineLimit(1).minimumScaleFactor(0.85)`, or show two words, not three.
- The axis labels sit at three positions (top, bottom, a separate left/right row). Put "Unpleasant ← → Pleasant" *above* the grid with "Higher energy", so the eye reads both axes before choosing.

**10 Words**
- "Next: calm" lowercases a capitalised chip. Use "Next" plus a count once you pick a second word ("Next · 2 words").
- The horizontal rows clip mid-word ("Frustr", "H"), which is fine as an affordance. Add a 16 pt trailing fade so it looks intentional.

**11 Details**
- "Strangers" is orphaned on its own row. Fine, but "Pet" and "Classmates" for a single adult user are noise. Let chips be hidden by long-press → "Hide this option".

**12 History**
- The Weeks/Months control is a stock segmented control with a white thumb. That's fine. The week title "Dec 13 – 19" at 34 pt competes with the sheet title "History". Drop it to `Theme.Fonts.title`.

**13 People**
- One row on an empty page. Add the most recent quote under each person (`lineLimit(1)`, serif italic) so the screen has something to read.

**14 Patterns**
- No time range anywhere. Add an eyebrow, "Last 30 days", and a period control.
- Both cards show identical numbers when each family has one word. Hide "Feelings that come up most" when it adds nothing.

**15 Memory**
- "Reflections by … Apple Intelligence" is laid out like a tappable row but does nothing. Turn it into a footer sentence (see #8).

**16 Help** is good. Shorten it once #4 lands.

**17 Home dark**
- The record button `accentFill` dark (#B3374A) reads raspberry next to the coral (#EE8A7A) links. Move dark `accentFill` to about #9E2F3E so it stays a deeper member of the same family.

**18 Note dark (failed)**
- See #7. Also, the "Afterword" section with "Add a transcript and Afterword can reflect on it." is redundant with the failure card. Hide `reflectionSection` while `status == .failed`.

---

## 4. Make it fun and grounding

1. **The ink settles (Recorder → Home).** When you tap Save, the live waveform collapses into a single line that floats down into the new row's feeling bar, with a soft `.impact(weight: .light)`. When the reflection lands minutes later, the row's bar fills with its colours left to right (0.6 s ease-out) and the title cross-fades from "A 16-second note" to its real name. You *see* Afterword finish listening, which is far nicer than a sparkle.

2. **Breathe before you check in (Check-in grid).** Optional, one tap: "Take a breath first". The four tiles slowly expand and contract together (4 s in, 6 s out, once) with a gentle `.sensoryFeedback(.levelChange)` at each turn, then settle. It's grounding, it takes 10 seconds, and it is never forced.

3. **The weekly weave (Week sheet, top).** Replace the flat ribbon with seven thin vertical stripes, one per day, each stacked in that day's feeling colours. It's a small textile of your week. Tap a day and the notes list below scrolls to it. Over months in History this becomes a quilt, which is rewarding to look at without being a score.

4. **Kept lines (Note → long-press a quote or the takeaway).** "Keep this line" saves it to a *Kept* shelf: a single card on Home, shown once a day, that surfaces one kept line from at least 7 days ago in serif italic, with its date. It's a quiet "you said this, and it was true" moment, and the most journal-like delight you could add.

5. **Answer the question, close the loop (Note / Week sheet).** When you answer a "Question to sit with" out loud, the question card turns its italic to upright, gets a thin sage left rule and reads "Answered Tue". The week sheet shows "2 of 3 answered" in plain text. There is no streak and no badge, only a visible sense that the conversation went somewhere.

6. **Morning / night tint (Home).** `Backdrop(tint:)` already exists. Feed it a time-of-day wash: faint gold 5–11, none in the day, dusk-blue after 21, at the existing 0.14/0.22 opacity. "Hello, night owl" with a blue-dusk header at 1 am feels like the app noticed.

7. **First words of the day (Home, empty state).** On a day with no notes, replace the subtitle with one of the week's open questions ("Did calling your sister help?") and a small accent "Answer" link. The app opens with an invitation instead of a count.

8. **Sound and feel of saving a check-in (Check-in → Home).** `CheckInView` already fires `.success`. Add the payoff: the home check-in card's words fade in from the tile colour, with a mini 2×2 grid at left where the chosen quadrant gently pulses once. That ties the gesture to the result.

---

## 5. Quality-of-life gaps

- **Swipe actions on rows.** Only delete exists (`LibraryView` line 53). Add a leading swipe "Answer" that opens the recorder with the note's question, and "Rename".
- **Tap a feeling or topic to filter.** Feeling words in rows, the week ribbon, Helped/Weighed chips and Patterns topics should all open search pre-filled with that word. The data is there and nothing links to it.
- **Lock Screen / Control Center record.** A `ControlWidget` and an App Intent "Record in Afterword" would cut 3 taps from the most frequent action. `reminder.recordRequested` already handles the routing.
- **Auto-handle pocket recordings.** Under 3 s and with no speech, ask on save: "That was very short. Keep it?". This prevents most `18`-style failures.
- **Re-check-in today.** With a check-in done, the card only edits it. Add "Check in again" in the card's context menu. Moods change by evening.
- **Resume playback.** `AudioPlayer` restarts at 0 each time. Remember the position per note for recordings over 60 s.
- **Rename from the note title.** Make the serif title in `headerSection` tap-to-edit. Today, renaming means hunting.
- **Keyboard "Done" vs toolbar "Save" on the note.** Both appear while editing thoughts. Autosave the thoughts on blur and remove the Save state from the toolbar.
- **Week sheet Done → back to where you were.** Closing it should keep Home's scroll position. Verify it isn't reset by `.animation(.default, value: library.notes.map(\.id))` when the overview regenerates.
