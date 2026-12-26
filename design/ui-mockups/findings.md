# Afterword: bugs and broken interactions

Tested on the iPhone 17 simulator with made-up notes, using the build that was ready before 1.0.29.
Line numbers are from 1.0.29. "Open" means the same code is still there in 1.0.29. It was read, not re-run.

## Confirmed in the simulator

### High

**1. Typing on a note is lost when you go back.** Open.
- Page: note detail (Your thoughts tested; title, topics and date use the same draft).
- Steps: open a note, add words to Your thoughts, tap Back without tapping Save. The saved file still has the old text, with no warning.
- Where: `Afterword/NoteDetailView.swift:154` only stops the player when the page closes. Saving happens only from the button at `:123-124`, through `save` at `:714`.
- Fix: call `save` when the page closes and when the keyboard is dismissed.

**2. Week summaries were rewritten at every launch.** Fixed in 1.0.29.
- Steps: close and reopen the app with nothing changed. The Home week text changed each time and the spinner came on. At least three weeks got new fingerprints within 25 seconds, and one request went to the cloud address (a local stand-in here).
- Cause: Swift's `hashValue` differs per launch. `Afterword/WeekOverview.swift:57-60` now uses a stable one.

### Medium

**3. Buttons on a note it couldn't hear are broken at normal text size.** Open.
- Steps: open a failed note. "Try again" and "Type it" wrap, and "Delete" splits into "Delet / e".
- Where: `Afterword/NoteDetailView.swift:734-750`. The labels need `.fixedSize()` or a stacked layout.

**4. Speech permission off is a dead end.** Open.
- Steps: record, tap Don't Allow on the speech prompt. Home says "Couldn't make out this one". The note says to use Settings but has no button, and Try again cannot work.
- Where: message at `Afterword/SpeechService.swift:56`, buttons at `NoteDetailView.swift:737`.

**5. History forgets the day you picked.** Open.
- Steps: History, Month, tap December 6, tap Week. It shows December 20 to 26.
- Where: the week comes from `anchor`, not `selected`: `Afterword/HistoryView.swift:180, 190, 217, 371`.

**6. Days in the week strip can't be tapped.** Open.
- The seven days are plain text: `HistoryView.swift:371-376`. In Month they are buttons.

**7. Large text breaks the hierarchy.** Open.
- Steps: set text to Accessibility Large. Grey text grows, but serif titles, note names and summaries stay small. The week summary is cut off and the streak badge spills out as "da...".
- Where: fixed sizes at `Afterword/Theme.swift:64-69`, four-line limit at `WeekOverview.swift:224`, fixed 50 by 50 badge at `HomeCards.swift:94-96`.

**8. Check-in problems.** Replaced by the new check-in in 1.0.29, which was not re-tested.
- The step 1 title was cut off at normal size.
- "How strongly?" was hidden below the fold.
- An old check-in opened on the last step with no Cancel or Delete there.

### Low

**9. Filter dots are all the same red.** Open. The menu ignores the feeling colours set at `LibraryView.swift:223`. It needs an image that is already coloured.

**10. Search answers overstate feelings.** Open. The top five are stretched to fill 100%, so "happy 29%" is a share of five feelings, not all: `SmartSearch.swift`, `combinedMix`.

**11. Search counts a note that only says work did not come up.** Open. Any mention counts as a match: `SmartSearch.swift`, `searchable`.

**12. Two different week counts.** Open. Home said 8 notes and the week page said 7. Home counts the last seven days (`LibraryView.swift:339`), the page counts the calendar week.

**13. Long questions slide out of the search field.** You can't see what you asked while reading the answer.

**14. Discard asks in the wrong place.** Tapping the bin in the recorder shows the question at the top, by Cancel.

**15. Recently deleted title is off centre**, pushed by Delete all: `SettingsView.swift:155`.

**16. Patterns reads out different numbers than it shows.** VoiceOver says 26% and 36%, the screen says 27% and 37%. `InsightsView.swift:103` cuts instead of rounding.

## Suspected from the code, not tested

- **Separate on a person applies at once**, even if you then tap Cancel. Medium. `PeopleView.swift:407`.
- **Clearing a memory's text deletes it without asking.** Medium. `LibraryStore.swift:333-336`, called from `AISettingsView.swift:135-147`.
- **Editing topics drops the hidden ones.** Medium. "rest" was saved on a note but not shown. Saving a topic change writes back only the visible ones. `NoteDetailView.swift:714-724`.
- **Your own title may be replaced** if it starts with "Recording " or "New Recording". Low. `Models.swift:84-87`.
- **An empty week shows no message** after moving between weeks. Low. `HistoryView.swift:217, 303`.
- **"Mixed or neutral"** still appears in Audio details. Low. `NoteDetailView.swift:659`.

## Could not be checked

- Choosing a file to import: the file browser stayed blank in the simulator.
- The 1.0.29 topics view, new check-in and Live Activity: they arrived after the tested build.
- Transcribing a new recording: speech permission was declined in the test.
- Merging people, restoring a backup, Apple Health, reminders and the share sheet were not run.
