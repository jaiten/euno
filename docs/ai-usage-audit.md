# Afterword AI usage audit

25 December 2026. App line numbers are for commit `7d78957` (1.0.28). A topics change was being made in the working tree during the audit, so lines in `Companion.swift` and `NoteDetailView.swift` have since moved.

## Summary

- **Requests per day are the only tight limit.** A note uses about 4,400 input tokens. At full pace that is roughly 53K tokens a minute per model, against 250K allowed. Trimming prompts saves little; removing requests and thinking time saves a lot.
- **The per-note path is good.** It is one request per note, and pacing holds. In simulation 24 notes a minute went through with one request each, so 800 notes take about 35 minutes of running time and fit in one day.
- **The waste is around it.** Week summaries are rewritten after every app launch, and several small requests are cut off because thinking uses up their output limit.

## Ranked fixes

| # | Fix | Where | Saves | Risk |
|---|---|---|---|---|
| 1 | Use a stable hash for the week fingerprint, not `hashValue` | `WeekOverview.swift:60` | Up to 26 requests per cold launch, more if History is open | Very low; every summary is rewritten once more |
| 2 | Send `minimal` effort on small requests, `low` on the note reading; treat `finish_reason: length` as a failure | `CloudAI.swift:76-82, 222, 334-346`; caps in fix 2 below | Person summaries and titles start working; about 2 s per note | Low; compare a few real readings |
| 3 | Do not rewrite a week's summary while its notes are still being read | `LibraryStore.swift:117-128`, `LibraryView.swift:152-160`, `WeekOverview.swift:251, 361`, `HistoryView.swift:530` | Estimated 12 to 25% of requests while recent notes are read | Low; the card updates a little later |
| 4 | Trigger memory merging on lasting facts only, and keep facts learned during the merge | `LibraryStore.swift:534-545` | Up to 1 request per note over the last six months of notes; stops lost memories | Low |
| 5 | Limit repeat tries for a note that keeps failing | `LibraryStore.swift:548-593, 829-835, 920` | 1 to 2 requests per bad note per pass, without end today | Low |
| 6 | Shorter server timeout (12 s) for quick models, and rest a model after two failures in a row | `proxy.js:28, 235-267` | One model stalling: median 30 s to 5 s, quota per success 1.72 to 1.23 | Medium; a slow long note could be cut off |
| 7 | Report the day as used up when a backup is retired; use the real reset time | `proxy.js:262-264, 274-277` | Stops repeated 30 s waits; removes a rare false 24-hour block | Low |
| 8 | Let things you are waiting for skip the queue | `CloudAI.swift:404-416` | Up to about 15 s on search and Reflect during a backlog | Low |

## 1. Every AI request

Tokens marked * were measured live. The rest are estimated at 4 characters a token.

| Request | Trigger | Input | Output cap | Effort | Cost |
|---|---|---|---|---|---|
| Note reading, `Companion.swift:285` | Each new note, Reflect, deepening simple readings | about 4,400* (system 1,700, memories and context 1,900, note 340, voice lines); long notes up to about 10,000 | 5,000, cut to 4,000 by the server | medium | 1 per note; 800 for the backlog |
| Shorter retry, `Companion.swift:292` | First reply was not valid JSON | about 4,000 | 2,500 | medium | +1, and usually +1 for details |
| Details, `Companion.swift:501` | Opening an older note (`NoteDetailView.swift:137`); 25 at a time (`LibraryStore.swift:501`); 200 in background (`:922`) | 540 plus transcript | 2,500 | medium | 1 per older note |
| Week or month summary, `WeekOverview.swift:87` | Home, week cards, History cards, detail page, background | about 2,500* | 1,500 | medium | 1 per rewrite; see fixes 1 and 3 |
| Memory merge, `Companion.swift:590` | Over 60 memories after a note teaches something | about 1,500 | 3,000 | medium | Can become 1 per note |
| Person summary, `PersonSummary.swift:57` | Opening a person whose notes changed | 370* for 5 notes, up to about 6,000 for 40 | 500 | medium | 1 per open after a change |
| Search recap, `SmartSearch.swift:172` | A question typed in search, after a 0.9 s pause | up to about 6,000 for 60 notes | 600 | medium | 1 per question; more if you pause while typing |
| People only, `Companion.swift:404` | Opening People, for notes read before people existed | about 460* plus known facts | 800 | medium | 1 per older note |
| Title and mix, `Companion.swift:453` | Home, for older untitled notes | about 480* | 200 | medium | Failed both times it was tested |
| `weekReflection`, `Companion.swift:238` | Nothing calls it | | | | Dead code |

**Typical day** (3 notes, 3 cold launches, all 26 weeks filled): 3 note readings, about 3 to 5 rewrites of this week, and up to 78 needless rewrites of old weeks.

**Backlog of 800**: 800 readings, plus week rewrites, memory merges and retries. Those extras are what could push it past one day's 1,000.

**Audio** ("hear my voice", off by default) sends up to 170 s of 8 kHz sound, about 3.6 MB per note. Google's published rate is 32 tokens a second (not checked here), so about 5,400 more tokens. It adds no requests when it works, but any error with audio, including a rate limit, repeats the whole request without it (`Companion.swift:192-195`). Leave it off for the backlog, and only drop the audio when the error is about the audio. The wording at `CloudAI.swift:102` says audio never leaves the iPhone, which is untrue with this setting on.

**Very short notes** get the full request: `generateInsight` only checks that there are words (`LibraryStore.swift:448`). I could not count how many you have.

## 2. The fixes in detail

### Fix 1: summaries rewritten after every launch
The fingerprint ends in Swift's `hashValue`, which is seeded differently in each process. Three runs of the same string gave three different values. The saved fingerprint therefore never matches after a relaunch, and `fillWeekSummaries` (`LibraryStore.swift:66`) rewrites up to 26 weeks. A background wake in a new process does the same (`:924`). `FeelingColors.swift:38` already avoids this problem for colours. Use SHA-256 or FNV over the joined string.

### Fix 2: thinking uses up the output limit
Gemini counts thinking inside the output cap. Measured with `medium`:

| Request | Cap | Result |
|---|---|---|
| Title and mix | 200 | Cut off 2 of 2; 189 and 190 tokens went on thinking. With `minimal` it worked (1 try) |
| Person summary | 500 | Cut off 2 of 2, for example "Your brother Leo is someone you've shared casual plans and quiet" |
| Search recap | 600 | Not tested; same risk |

- `CloudAI.content` ignores `finish_reason`, so a half sentence is accepted. A cut-off person summary is **saved** and stays until that person's notes change or you tap Refresh.
- `nameNotesIfNeeded` stops at the first failure (`LibraryStore.swift:987`), so one request is spent each time it runs and nothing gets named.
- For note readings, thinking reached 2,464 tokens and replies reached 1,359. Together that is close to the server's 4,000 cap (`proxy.js:33`). Going over costs 2 or 3 requests instead of 1. None of the 18 note-reading tests was cut off.

After this ships, clear saved person summaries once so the broken ones are rewritten.

### Fix 3: this week rewritten during the backlog
The comment at `LibraryStore.swift:58` says the summary waits while notes are analysed. The code does not. The fingerprint includes each reading's time, so every finished note makes its week stale, and each finished summary restarts the tasks on all visible cards. Only one summary runs at a time, which limits the damage. The 12 to 25% figure is an estimate from that limit, not a measurement. Skip a period while any of its notes is queued, processing or being read, unless you tapped Rewrite.

### Fix 4: memory merging
- **Repeats.** The check counts all memories, but only lasting facts are merged, to at most 40. Once you have more than 20 situations and facts of your own, the total stays over 60 and every note that teaches something triggers another merge. 10 of 12 test readings returned a situation.
- **Loses facts.** The list to merge is taken before the request, and the result replaces all learned facts afterwards. Anything another of the six parallel notes learned meanwhile is dropped.
- **Loses dates and sources.** Merged facts are dated today and are no longer forgotten when their note is deleted.

Fix: count learned facts only, wait for at least 10 new ones since the last merge, and replace only the IDs that were sent.

### Fix 5: notes that always fail
A non-temporary failure (an empty or refused reply) stores a simple reading. That note then counts as "simple" for ever (`LibraryStore.swift:548`) and is tried on every pass. The 15-minute wait is held in memory, so a relaunch resets it, and the background path skips it (`:920`). If the first several notes in the list all fail before any succeeds, the pass stops (`:574`) and later notes are never reached. Store a try count and next-try date on the note; stop after 3.

### Fix 6: stalls and overloads
Live, 2 of 27 requests needed more than one attempt. One waited 25 s on a stalled model and took 28 s in total. Simulated with a 12 s limit and a 30 s rest after two failures in a row:

| Case | Now | With the fix |
|---|---|---|
| One model stalling | 13.6 notes/min, median 30 s, 1.72 quota per success | 19.5/min, 5 s, 1.23 |
| One model returning 503 | 19.0/min, 1.72 | 19.4/min, 1.32 |
| 1 in 5 stalling | 20.0/min | 22.6/min |

Resting a model after a single failure was worse (12.6/min with 1 in 5 stalling), because work moved to the slow backups. The longest successful single-attempt reply seen was 12.8 s, so 15 s is the safer first setting. The simulation used 12 s.

### Fix 7: the "used up" signal
- **Retired backup.** The server says "used up" only if all four models are out for the day. A retired model (404) never counts, so the app is told "busy, try again in 30 s" for the rest of the day. In simulation 12 notes made 36 requests and never got the block. It costs time, not quota.
- **Just after midnight.** Models are held until 00:05 Pacific, but Retry-After is worked out to the *next* midnight. A warm server asked at 00:02 returned 24.05 hours. This is rare, but it would cost a day. Use the earliest stored reset time.

### Fix 8: one queue for everything
Requests are served in order, so a search recap or a tapped Reflect waits behind up to six queued notes at 2.5 s each. Give those a priority slot.

## 3. Limits

- **Pacing** holds in foreground and background, which share one process. App retries go through the pacer. It resets on relaunch, which allows one early request at most.
- **Server retries** go round the pacer: up to 6 upstream calls per request, times 3 app tries, so 18 in the worst case. With everything overloaded, 12 notes used 84 requests (assuming Google counts a 503, which I could not check).
- **The 2.5 s gap** could drop to about 2.2 s for some 13% more speed. At 2.0 s a healthy simulation was clean but had no room for retries.
- **AIAllowance** (`CloudAI.swift:113-152`) rolls over correctly at midnight Pacific. The count is approximate: it includes refused (429) attempts and backups, and misses requests whose connection dropped.
- **Several server instances.** `sharedLimits` is false, so each keeps its own memory of which models are out. The cost is a few extra refused calls. Four instances ran cleanly in simulation. Redis is not needed for one user.
- **The 60 s cap** is respected: attempts stop at 55 s and the app waits 90 s.
- **The request limiter** (1,000 an hour, 5,000 a day) never gets in the way of one user. The README still says 40 and 300.
- **Lost work.** Interrupted notes are picked up again. When iOS suspends the app, up to six requests in flight may be spent twice.
- **Endless loops.** `chat` always stops after 3 tries. The unbounded cases are fixes 4 and 5, across passes.

## 4. Test results

`npm test`: 17 of 17 pass.

**Simulation** (the real `proxy.js`, fake Google with the stated limits, virtual clock, 60 notes unless noted):

| Case | Success | Notes/min | Quota per success |
|---|---|---|---|
| Healthy, 2.5 s apart | 60 of 60 | 23.6 | 1.00 |
| Six at once, no pacing | 60 of 60 | 44.7, using 10 backup requests | 1.00 |
| One model 503 | 60 of 60 | 19.0 | 1.72 |
| One model stalling | 60 of 60 | 13.6 | 1.72 |
| One model 404 | 60 of 60 | 22.1 | 1.00 |
| Both quick models 503 | 40 of 60 | 6.1 | 5.67 |
| Everything 503 (12 notes) | 0 of 12 | 0 | 84 used |
| Reply not JSON at the server level (12 notes) | 0 of 12 | 0 | 12 used |
| All four used up | 0 of 60 | blocked after 6 app requests | 0 used |
| 1,100 notes in a day | 1,040, then blocked | 22.7 | 1.00 |

**Live** (27 requests, invented text, 30 upstream attempts). Same 272-word note, 4 runs per effort:

| Effort | Median time | Range | Thinking tokens | Valid JSON | Exact quotes |
|---|---|---|---|---|---|
| medium | 6.8 s | 3.2 to 13.8 s | 0 to 2,464 | 4 of 4 | 12 of 12 |
| low | 4.7 s | 3.5 to 5.9 s | 0 to 1,440 | 4 of 4 | 12 of 12 |
| minimal | 5.0 s | 5.0 to 12.8 s | 0 | 4 of 4 | 12 of 12 |

Four runs each is a small sample, and the slowest medium run includes two failed attempts. Mood was the same in all 12, and observations read about equally well to me. A 761-word note took 5.8 to 10.7 s with valid JSON 3 of 3.

## 5. Topics

**New notes.** Put them in the existing request and replace overlapping fields rather than adding to them.

| Version | Output tokens | Time |
|---|---|---|
| Today's fields | 805 to 993 | 3.2 to 13.8 s |
| Topics replacing `threads` and `key_points` | 841 and 1,011 | 3.7 s twice |
| Topics added on top | 1,359 | 5.0 s |

The working-tree change already does the cheaper version: it extends `threads` and drops `key_points`. No extra request is needed. Its exact prompt was not tested live.

**Already analysed notes.** Do not run them again in bulk; that would be up to 800 requests, most of a day.

1. Show the existing `threads` straight away. The working-tree change does this, using the first sentence as the gist.
2. Fetch full topics when a note is opened: 1 request per note you look at. The change does this too.
3. If you want all of them filled in, send four transcripts per request at `minimal` and ask only for topics. Two live tests returned all four notes, correctly separated, in 4.1 and 4.4 s for about 1,200 tokens in and 900 to 1,200 out. That is about 200 requests instead of 800. Run it only when nothing else is waiting, and batch by length.

## Not verified

- Your real library: how many notes are short, untitled, failing or already analysed, and how many weeks have entries.
- Actual quota used, and whether Google counts 503s, timeouts or refused requests.
- Behaviour on a phone. App findings come from reading the code; nothing was built or run.
- Search recap cut-off, audio requests, and notes over about 760 words.
- The Vercel log query returned only 7 requests from before the tests, all successful on the first try.
- `live.py` was not at the path given, so a new script was written.
