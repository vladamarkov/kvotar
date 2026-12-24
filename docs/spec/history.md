---
summary: The History window — one page with a period switch (7 days, 30 days, 12 months), a headline, a Limits table (one row per limit) and a Work table with day squares for Claude and Codex side by side, and a link to Plan Check. How it opens and lives, whose history it shows, the counting rules, the quota-window outcome fold it shares with the forecast's shadow tables, account changes, the look, and what went away with the four old modes.
read_when: Changing HistoryWindowController, HistoryPageView, HistoryPageViewModel, HistoryPageTheme, HistoryPage or any HistoryDisplay*.swift file; HistoryLimitFacts, HistoryWorkFacts, HistoryLimitWindows, HistoryReportReader, HistoryReport, QuotaWindowOutcomes, or the History reads in SQLiteStore+HistoryEvidence.swift, +HistoryWork.swift and +History.swift; PollCoordinator.historyPage; the popover's `History ›` footer; deciding whether a fact belongs in History, the popover or Plan Check; or any History copy.
---

# History window

History is one page: the limits and the work of the last 7 days, 30 days or 12 months, for Claude
and Codex side by side, with one link to Plan Check. Agreed 20 December 2026 and built on the
`history-v2` branch in five steps (*How it was built*); it replaced a window of four modes (*What
went away*).

It sits on top of the plan check ([stops, past readings and the plan check](stops-and-plan-check.md))
and its [next version](plan-check-v2.md): it reads their stop record and their window ends, and
counts nothing a second way.

## Questions for owner

None open.

## Decided

The maintainer's rulings, 19 and 20 December 2026.

1. **One purpose per surface.** The popover answers "am I safe right now?". Plan Check answers "is
   my plan right?" and gives advice. History answers "when did limits get in my way, and what
   changed in my usage?". It is the record. It gives no advice and no forecast.
2. **One page.** No tabs, no modes, no hover cards, no drill-down, no links between parts of the
   page. The one picture is the day squares of 16 below.
3. **One switch:** `7 days`, `30 days`, `12 months`. Rolling, not calendar weeks or months. It
   opens on `30 days` from closed; a return to a window still open keeps its period.
4. **Claude and Codex side by side,** one column each. Nothing is added up across the two tools.
5. **A headline, then two tables:** Limits, then Work. The headline comes from limits when
   something happened and from work when nothing did.
6. **No weekly bars.** Plan Check draws the weeks. *Reversed in part on 22 December 2026* (16
   below): the Work table now shows one square per day.
7. **Limit evidence stays in Plan Check.** History states counts and dates. One link opens Plan
   Check.
8. **The dark look,** on every Mac, whatever the system appearance. No light version (see *The
   look*).
9. **Sharing is out.** Sending a report to a lead is a separate decision with its own rules.
10. **The losses are accepted** (see *What went away*).
11. **Tool names in the app's tool colours,** blue for Claude and teal for Codex, as the first-run
    window draws them. Not the prototype's orange: amber means elevated across the app, and an
    orange name beside the amber `Partial history` mark reads as a warning about one tool.

12. **Earlier readings count.** Limit readings a tool kept before Kvotar watched it are counted
    as the plan check counts them. They can prove a high reading, never a stop; the coverage line
    says where each kind of record starts.
13. **A monthly limit has its row now** (21 December 2026), not in a later version.
14. **The word is `weeks`.** Only in a period that holds a week that ended early does the row say
    `weekly windows`, because such a period can hold more of them than calendar weeks
    (21 December 2026).
15. **A week that spans a plan change is counted apart,** under neither plan: `1 week spanned the
    change` (21 December 2026).

The look round, 22 December 2026:

16. **Day squares in `Active days`.** The page as built read as a wall of words, and the question
    the Work table answers, "when did I work", is about days. A square per day answers it at a
    glance, needs no hover to mean something (empty, or brighter for more), and stays a record: no
    trend line, no forecast. It reverses the "no picture" part of 2 and 6. Weekly bars stay out:
    Plan Check draws the weeks.
17. **One row per limit.** Weekly, monthly, each model's weekly, 5-hour, then `Unavailable` and
    `Changes`. `partly seen` leaves the page; one caution line says what readings cannot.
18. **The words are `reached` and `unavailable`.** A meter at 100 % has `reached` its limit; not
    being able to work is `unavailable`. `Access closed`, `stop`, `ran out` and `locked out` are not
    on the page.
19. **The estimated value has its own row,** second, in the large figure type, with `at API rates ·
    not a bill` under it. No `≈`, no fallback note.
20. **Three pages in memory.** The window holds `7 days`, `30 days` and `12 months` while it is
    open, so a switch is instant once they are read.
21. **The window opens at 860 × 640** once more, and the page is capped at 960 pt wide, centred.
22. **No closing, no `Unavailable` row,** even where a stop record could not be read; the failure
    is said under the tool's name instead.

Earlier, for the old window, and still holding:

23. **A recorded stop is the stop record's** (4 December 2026). A stop is worked out from the
    record of reading runs, Over quota and Spend control alike, whatever the notification switches
    say ([the stop record](stops-and-plan-check.md#the-stop-record)).

## Why it exists

A quota app must be able to say how the limits went, not only how they stand now. Before this
page that record was spread over four modes with their own charts, and people rarely opened it. The plan check
then took over the investigation: it shows each limit's weeks, run-outs, resets and stops, with
advice on top. What was left unanswered in one place is the plain record: how often access closed,
how close each limit came, and how much work was done, for a period the reader chooses.

## The page

From top to bottom:

1. **Header:** the title `History` and the period switch.
2. **Lead:** an eyebrow with the period and its dates, the headline, one supporting line, and the
   `Partial history` mark when it applies.
3. **Limits table.**
4. **Work table.**
5. **Footer:** one note line and the Plan Check link.

Both tables have a label column and one column per tool, Claude then Codex. A tool with nothing in
either table for the period has no column. A tool with limit facts and no local work keeps its
column and reads `No local work` in the Work table's first row; its other Work rows are empty. A
tool with local work and no limit to show keeps its column and reads `No completed limit windows to
show` once, in the first Limits row where its cell is free: never in another tool's model row,
whose blank says the model is not this tool's; with no free cell, in a row of its own at the top
with no label. Its `Unavailable` cell and its coverage lines still say what its access record
allows.

Every string of the page comes typed from the display model (`HistoryPage`, built by
`HistoryDisplay.page`); the view styles each line by its role and computes nothing.

## Opening and living

(`App/HistoryWindowController.swift`, `HistoryPageViewModel`)

- **One window per process, made on first open.** `AppDelegate` builds one
  `HistoryWindowController` at launch; the window itself is made on the first `show`, and every
  later open brings the same window forward. Every door, the menu item `History…` and the
  `History ›` footer, calls the same `show(from:)`.
- **Where it opens.** The rules agreed for Plan Check on 19 December
  ([plan-check-v2.md](plan-check-v2.md#implementation-status), "Where the window opens"), through the same
  `WindowPlacement`. From closed, History opens at its remembered size, on `30 days`, against the
  surface the click came from, whose frame is read before that surface closes:
  - the footer in the popover: centred under the Kvotar icon, 32 pt below the menu bar, on that
    display;
  - the footer in the standalone Kvotar window, which closes: level with that window and centred
    on it;
  - `History…` from the icon's right-click menu: under the icon, as from the popover;
  - `History…` from the Kvotar window's `⋯`: level with that window and centred on it. A menu
    `History…` leaves the Kvotar window open; only the footer closes the surface it is in;
  - nothing to open against: centred on the main display.

  It is always inside the usable screen: moved first, shrunk only where it cannot fit. Open or
  minimised (the page is open until the window closes, so also while minimised), any door restores
  it and raises it where it is, on any display: the period, the held pages and the scroll stay. A
  return does not restart the page, and fresh pages are not read again; the focus it brings still
  does what any focus does (below): it checks the local day, tries again a page that could not be
  read and lets stale pages refresh. Only when no draggable piece of its title bar is on a display (its display
  was unplugged, say) is it placed again as from closed, still keeping its period and pages.
- **Keys.** While History is key, ⌘W closes it and ⌘Q quits Kvotar: an accessory app has no menu
  bar of its own to give them. Every other key, ⌘ with another modifier, and any key pressed in
  another window or a Plan Check sheet pass untouched (`HistoryWindowController.keyAction`).
- **Kvotar stays an accessory app.** The controller never changes the activation policy; it
  activates the app and makes the window key. Reason: a regular policy would grow a Dock icon and
  an app menu for a window that needs neither.
- **Closing hides it.** The window is not released on close, so the next open reuses it. Polling is
  unaffected.
- **Loading never blanks the page.** Before the first page the body reads `Reading local records…`
  while a read runs and `No local records yet.` otherwise. A read that gives nothing keeps what the
  page held (below).
- **One pricing path.** The page's value is priced by the attribution engine's own pricing engine,
  so History and the popover cannot disagree about a dollar
  ([estimated value](estimated-value.md#spans-and-where-each-figure-shows);
  `AttributionEngine.historyPageFacts`).
- **Three pages in memory.** While the window is open it holds a page for each period. An open
  reads `30 days`, then `7 days` and `12 months` behind it; a period the reader picks always goes
  first. Closing the window drops all three; nothing is kept on disk.
- **One worker, one read at a time.** It always reads the page wanted now. Of the pages owed a
  read (not held, or stale), the one asked for goes first while it is not held, and its owed
  refresh goes first once; after that refresh the others owed a read go before it again, the one
  tried longest ago first (`30 days`, `7 days`, `12 months` for pages never tried). The turn
  counts attempts, never what a page holds, so neither a page that keeps failing nor a zone change
  that moves midnight can keep the other two from being read, and a window opened just before
  midnight corrects the page on screen before it reads the others. The period is picked just before the read starts,
  after any owner-pass wait and after a dropped read has ended (`PollCoordinator.historyPage(pick:)`
  calls back once), and the page is stamped with the writes counted and the local day at that
  moment: a write before the pick is in what it reads, a write after it leaves that page stale,
  owing it exactly one more read.
- **A read that gives nothing** keeps what the page held, with its old stamp, so it stays stale and
  on screen. It is not tried again by itself: a write after it, a new local day, a focus or asking
  for it does, once each.
- **Stale together.** Every committed write the page reads makes every held page stale: a poll,
  every local flush the watchers commit (an ordinary turn in a session already seen too), stop
  evidence that a Codex report commits between polls, a backfill, owners assigned (one notice per
  pass), imported readings. The write is counted the moment it is committed; the window lets the
  worker read for it when about 1.5 s have passed since the first write of a burst, so a burst is
  one refresh, and a page whose read was picked after the write is not read again for it. Held
  pages stay on screen and are read again quietly, keeping the reader's scroll position. A page
  read on another local day is stale (the day is compared, never ordered); one already read on the new day is not, however often the
  day is checked (on wake, at midnight, on a clock or zone change and on focus). A focus with fresh
  pages reads nothing, and neither does a return to the open window through a door: it is no new
  open, only a focus.
- **Closing stops the window's work.** The running read is cancelled and its result dropped, and
  nothing is read while the window is closed. A cancelled read stops at its next step: before
  each tool's limits read, each work read and the pricing, between attempts, and while it waits on
  an owner pass. A read dropped by a close or an account change is kept until it has ended, and the
  next read waits for it: two never read at once.
- **An account change empties the page and all three held pages at once,** and nothing read before
  it comes back. The coordinator tells the window in the same step that moves the account, before
  its first suspension, and a History read waits while the switch is being published, so neither a
  held page nor a new read can show the outgoing account. An open window reads again on the same
  period; a closed one reads nothing until its next open. A pass that holds local reads for a first
  account does the same at its start.
- **One account per tool on one page.** The limit facts and the work facts are read in two
  transactions; the page is kept only when both name the same account for each tool and a look
  after them still does. Each transaction must resolve its owner: one whose owner lookup failed is
  read again like a mismatch. A source that fails after the owner was resolved keeps that owner, and
  its cells say it was not read; the stop record's start among them, which leaves the stops unread
  and the rest shown. Otherwise it is read again, up to four times, then nothing new is
  shown (`HistoryReportReader.pageFacts`).
- **Size.** It opens at 860 × 640 pt the first time and then keeps the size it was left at, across
  closes and launches, under a new saved-frame name (`Kvotar.HistoryPage`) so the frame the earlier
  window saved is ignored once. Only the size is used; the place is not remembered (above). The
  smallest is 560 × 420 pt of content, title bar not counted, also after a resize or a smaller saved
  frame; there every line wraps inside its cell and nothing is cut short. The one exception is a
  display whose usable frame cannot hold the minimum: there the window takes the display's size, a
  resize stops on each axis at what that display holds (a drag of one edge never pushes the other
  axis past it), and the next open from closed on a display that holds it grows it back to at least
  the minimum. The content, header
  included, is at most 960 pt wide and centred. Under the header the whole page scrolls as one.
- **The Plan Check link** opens Plan Check over History: from closed, level with the History window
  and centred on it; an open or minimised Plan Check is raised where it is, its page, sheet and
  draft kept. History stays open behind it either way, and no quota surface is closed: the link
  does not go through the popover's Plan Check opener.

## Whose history it is

- **One account per tool** ([decision 0006](../decisions/0006-accounts.md)). Every limit fact of a
  tool reads one owner, decided in the read's own transaction (`SQLiteStore.historyOwner`): the live
  account's own rows, plus the rows recorded before accounts were tracked when that account adopted
  them. They carry no mark. Another account's rows are never shown, for either tool. When the owner
  cannot be read, no limit fact is shown, because rows that name no account could be another
  account's adopted history. In the "account not identified" mode the history is its own and is
  never merged into a named account. (tests
  `HistoryReportReaderAccountTests.testLegacyReadWithNullUnidentifiedAAndB`,
  `testHistoryOwnerFollowsTheAdoptionMark`, `testAdoptedRowsShownOnlyUnderAdopterAndNeverSeedForecast`,
  `testFailedOwnerLookupShowsNoQuotaRows`, `testUnidentifiedHistoryIsNeverAdopted`)
- **Local work** reads the live account's sessions, plus the sessions that name no account when it
  is the tool's first identified account, whether or not it adopted older rows; with no account
  proven yet, every session of the tool ([local usage](local-usage.md#sessions-by-account)). (tests
  `testOtherAccountsSessionAddsNothingToTokensProjectsOrValue`,
  `testFirstAccountReadsItsOwnAndUnownedSessions`,
  `testFirstAccountReadsUnownedSessionsWithNoOldQuotaRows`)
- **The owner pass.** While a tool's one-time pass over past sessions runs and its live account is
  the tool's first identified account, the page is not read: when the pass starts an open window
  drops its pages, and the read waits under the loading line until the pass is done. A read across
  a pass that started or ended is read again before it is published, and a read cancelled while it
  waits reads nothing, so a partial local side is never shown. (`PollCoordinator.historyPage`,
  `holdsLocalRead`; tests `PollCoordinatorClaudeAccountTests.testFirstAccountShowsLoadingWhileThePassRuns`,
  `testTheHistoryPageReadsAgainAcrossAPassAndStopsWhenCancelled`)
- **Two horizons, never equated.** Local token records are permanent and backfilled
  ([local usage](local-usage.md)). Kvotar's own limit readings and its access records start when
  it began watching; weekly readings a tool kept from before then can start the weekly record
  earlier and show a week at 100 %, never a stop (*One record, many dates*). *Coverage* says where
  each starts.
- **Only the live account's history is shown.** A remembered account's history is kept and shown
  nowhere; the `Changes` row dates the switch (*Known gaps*).

## The period

- **Whole local days.** `7 days` is today and the six local days before it. `30 days` is today and
  the 29 before. `12 months` runs from the day after the same date last year to today. A period
  starts at a local midnight and ends now. Today is one of its days from its first instant, also when
  the page is read at midnight exactly. Reason: a period of 30 × 24 hours touches 31 dates, and
  the page would then say `31 active days` under `30 days`.
- **Dates shown once,** in the eyebrow: `Last 30 days · Nov 20 – Dec 19, 2026`.
- **Every open from closed starts on `30 days`,** from the menu item and from the footer alike. A
  return to a window still open or minimised keeps the period, and so does a focus. The choice is
  not saved.
- **The switch moves at once.** A held page swaps in at once, without dimming. A page not held
  yet: the page on screen stays, drawn at 45 % opacity, with a small progress mark beside the switch,
  until it lands. Meanwhile the dimmed page is hidden from VoiceOver; the switch stays readable and
  the progress mark says `Reading local records…`. A period asked for that could not be read sets
  the switch back to the page on screen.
- **Changing the period reads the record again.** It never changes a fact; it only selects dates.

## One record, many dates

Every limit fact on the page comes from the records the plan check reads, through their own rules for a stop, a window and its end. One tool's evidence for the live
account is read in one database transaction, and becomes **one dated record per limit and
window** (`HistoryLimitFacts.Window`). Every count, highest reading and newest window on the page is
a selection of those records, so no figure can drift from the windows behind it.

| Fact | Comes from |
|---|---|
| Unavailable, how often and for how long | The stop record and `StopReader` ([the stop record](stops-and-plan-check.md#the-stop-record)) |
| Weekly and model limits by week | Every stored weekly reading, Kvotar's and the ones a tool kept earlier. Claude: the window fold (*The quota-window outcome fold*). Codex: the plan check's window ends (`LimitWeeks.windowSpans`), from the readings, the record of weekly windows and OpenAI's saved report |
| 5-hour windows, and windows a month long | The window fold, by width |
| Calendar months | The monthly readings of the stop record, by the reset read with them (`MonthlyRecord`) |
| Early resets, plan and window changes | `discontinuity_events`, through the account-changes read (*Account changes*) |

**The record.** Each window holds its limit, its scheduled and its actual end, whether it ended
early, its highest reading, its first reading at 100 % and what the stop record says of access
then, whether it was watched to its end, its last reading, the plan held at its start, at its end and
at that first reading, and whether the plan changed inside it.

Rules that follow:

- **The period only selects.** A stop counts in the period when one of its closings starts in it.
  A window counts when its actual end falls in it; an end exactly at the report time does not. Local
  work counts by the day of the request. A stop or window that began before the period and falls in
  it by this rule is read whole, not cut at the period's edge: a first reading at 100 % before the
  period stays that window's first.
- **The end comes first.** Where a window ended is worked out before it is decided which readings
  are its own, whether it is finished and how near its end it was last read. A Codex window ends at
  its reset, or earlier where the record of weekly windows, OpenAI's report or another window's
  reading says so. History applies [Plan Check’s rule for conflicting Codex dates](plan-check-v2.md#build-one-evidence-record)
  to the readings available in its own range. A window whose reading was taken away with nothing in
  its place may come back, so it ends nothing. A Codex model's week that shares the account's reset ends with the account's.
- **Ended early** means more than 60 seconds before the scheduled reset, the plan check's own test.
- **Seen or partly seen.** A window is seen when it was read close to its end, or at 100 % at any
  time: use only rises inside a window. Otherwise it is partly seen, and its highest reading is a
  floor. The same for every limit, monthly ones too.
- **Nothing read at or after the report time counts.** A run of equal readings that goes on past
  it keeps only its first figures, and what needs a later one is not said.
- **The open week, month and window are not counted.** Their readings so far are the popover's.
- **A longer read.** The plan check reads 93 days and keeps twelve weeks, on the plan held now.
  History is the record across plans and has neither limit. The account's own
  readings, its earlier readings and the width changes are read from its whole record for every
  period, because a reading long before or after a window can say how wide it was, or that it had not
  started. Runs and the models' own readings are read from forty days before the period, so a window
  of any length that ends in it is read whole. The stop record, the weekly readings
  and the quota series are kept permanently ([storage](storage.md#tables-by-purpose)).
- **What the stop record says of a reached limit.** The stop that holds the first reading at
  100 % says whether access closed, stayed open with credit spending rising, or stayed open with
  credits only available, by the plan check's own rule. With no stop there, nothing is said.
- **Earlier readings.** They join by the limit they name: an account reading never fills a
  model's week, and a model's reading only its own. A Codex week read only from its logs is a week
  like any other, with no stop. The Claude desktop app's readings name no reset, so they belong to
  no week: they prove a high reading on a date and count no week.
- **One limit never ends or fills another.** Two windows of different widths are two limits, also
  on one reset, and a change row ends only the limit it is about. A withdrawal ends the window read
  last before it: its row is named after the reading that came instead, which can be of another width.
- **A width is never borrowed across a width change.** A Codex reading saved without its width takes
  the new one from the change on and the old one before it. With no change recorded, it takes the
  width its reset was read with, however long after the window that reading came. Where these disagree the width is not known, and the reading is no
  limit's. The same where that reset was read further ahead than a window of that width reaches.
- **A reading outside a window is not that window's.** A reset further ahead of the poll than the
  limit's window is wide, by more than 60 seconds, makes the reading no reading of it, for every
  limit and whether the width was saved or worked out.
- **A window that has not started is no window.** Codex can send 0 % with a reset that moves on with
  each poll. The whole run of such zeros is judged together, whatever the time between polls. Those readings are no series of weeks, 5-hour windows or months. A week's
  are read as the plan check reads a 0 % that names no reset: they end the week before them once
  another week is read.
- **Plans.** Flapping plan names are settled from the first day of `12 months` whatever the period,
  so 7 days, 30 days and 12 months agree. A plan read at the very second of a start or a first
  100 % is the plan there. Where a plan change replaced a window, the old one keeps the outgoing plan
  at its end and the next one starts on the incoming; that change is inside neither. Where the two
  names around a moment differ and nobody read between them, or two names keep trading places, the
  plan is not known, and neither is whether it changed inside a window that such a gap touches.
- **What could not be read is not known.** A failed read is never `None recorded` or a count,
  and a scheduled end never stands in for a recorded one that could not be read
  (`HistoryLimitFacts.unread`).
- **Two monthly shapes.** Some plans have a provider window of 28 to 31 days on its own dates,
  others an amount per calendar month. They are two limits and are never added up.

**Agreement with the plan check** is promised for like facts: a weekly window both read, on the one
plan the plan check judges, has the same dates, highest reading and first reading at 100 %.
`PlanCheckSurfacesAgreeTests` compares them window by window, and Plan Check's stops with the
page's closings for the same 30 days. They differ on purpose where:

- the plan changed: the plan check sets an earlier plan's readings aside, History does not;
- a week reached 100 % in an earlier reading and closed access later: History says nothing of
  access at the first reading, and counts the closing in its own row;
- a week is older than the plan check's twelve, or known only from readings past its 91 days;
- a week holds no reading, or only an hour's highest: the plan check may draw it, History has no
  record of it;
- a Codex model's reset is not the account's: the plan check reads it on the account's weeks,
  History on its own.

- **No fact is invented for dates without records.** See *Coverage*.

## The quota-window outcome fold

`QuotaWindowOutcomes.compute` folds readings into one `QuotaWindowOutcome` per provider-reported
window. It is pure: no store, no clock, no copy. The page's limit facts fold Claude's windows and
every 5-hour and month-long window through it (`HistoryLimitWindows`); the forecast's shadow tables
read it to choose the windows they learn from ([forecast](forecast.md#shadow-outputs);
`ShadowTablesReader`). (`History/QuotaWindowOutcomes.swift`; tests `QuotaWindowOutcomesTests`)

- **A reading after its own reset is left out.** A reading polled after the reset it reports
  proves nothing of that window, however high it reads: a poll at the boundary can still carry
  the old window's 100 %. So it is neither a window's highest reading nor its hit, here as in the
  plan check's weeks ([the weekly readings](stops-and-plan-check.md#the-weekly-readings)). (test
  `HistoryStopRecordTests.testAReadingPastItsOwnResetIsNoHitAndNamesNoLimit`)
- **A window is its reset anchor.** Readings are grouped by the reset time the provider attributed
  them to, not by runs of polls. Two anchors within 60 s are one window, and a group may span at
  most 120 s from its first anchor. Reason: the endpoint wobbles its reset by a second or so, and
  twins interleave in time; the cap stops a drift of one-second steps from swallowing the next
  window. The window's reset is the latest anchor in the group. (`anchorJitterTolerance`,
  `groupedByAnchor`)
- **No window is invented.** A stretch the provider reported nothing for produces no outcome, never
  a 0 % window.
- **Width, and why it can be trusted** (`WidthEvidence`), in order: the newest reading in the group
  that stored a width (`recorded`); for Claude, the provider's fixed field width, five hours for
  the primary and seven days for the weekly (`providerContract`); for Codex, a recorded
  `window_width_changed` boundary on the matching side (`recordedChange`); otherwise `unknown`.
  Never from a plan name, a neighbouring window or today's snapshot. A Codex group read across a
  width change, or with conflicting boundaries, stays unknown. An unknown width means an unknown
  start. (`resolvedWidth`)
- **How it ended** (`Ending`): `earlyReset` or `withdrawn` (from `early_reset`,
  `window_demolished` or `window_removed` events), else `reachedReset`. A break is matched to the
  window it ended by the anchor it names (`window_removed`: the window read last before it). It
  counts only if it is more than 60 s before the scheduled reset and not before the window's last
  reading. Reason: a natural reset logged a few seconds late is not an early end, and a window
  dropped and then restored under the same anchor was not ended by the drop. `endedAt` is the
  break's time for an early end, else the reset. (`breaksByGroup`, `ending`)
- **How much was watched** (`Completion`): `current` while `endedAt` has not passed, and left out
  of every completed count; `completedFull` once ended and seen at 100 % or read within the
  tolerance of its end; `completedPartial` when the last reading came earlier, so its highest
  reading is a floor. The tolerance is two base poll ticks, the age at which the freshness stamp
  turns amber (`fullObservationTolerance` = `PollBackoffPolicy.freshnessAmberAge`;
  [display semantics](display-semantics.md#fresh-and-stale)). A reading at 100 % is an ending
  however early watching stopped, because use only rises inside a window.
- **Hit the limit** is the first reading at or above 100 %, from the provider's readings, never
  from a notification.
- **The readings stay on the outcome** (`readings`, oldest first), so a window's facts are read
  from what was recorded.

**A near-twin.** The popover's `Last window ended at N%` line is [explanations](explanations.md)'
own: `SQLiteStore.previousWindowOutcome` reads the last window's highest reading and its first
100 % with no coverage check. Both read `quota_series` by anchor with the same ±60 s rule; they can
word the same window differently.

## Account changes

The page and the popover read the recorded changes (`discontinuity_events`) each in its own way.

The page reads them through one Core fold, `HistoryReportReader.accountChanges`, called by
`HistoryLimitWindows`: `plan_changed`, `window_added`, `window_removed`, `window_width_changed` and
`early_reset` for the shown owner, plus `account_switched` and `account_rebound` (the Claude app,
below), which are read for the whole tool: a switch belongs to both accounts it joins and shows
under either.

- **A Claude app reconnect folds into the switch it led to:** it is dropped when the first switch
  after it, before any other reconnect, arrives at the account the reconnect names; a reconnect
  recorded before it named an account folds into the first switch within an hour
  (`reboundFoldWindow`). Otherwise it keeps its own entry. (tests
  `HistoryReportReaderAccountTests.testClaudeReconnectFoldsIntoTheSwitchToItsAccountWhateverTheTime`,
  `testClaudeReconnectShowsUnderTheLiveAccountAndFoldsIntoItsSwitch`)
- **A flapping plan pair collapses.** Plan rows go through `PlanChangeStability.settled`: a pair
  of plan names trading places three times or more is two sources disagreeing, not an account
  changing. Stored rows are untouched. (test
  `HistoryReportReaderTests.testAccountChangesCarryWindowFactsAndCollapseAFlappingPlanPair`)
- **What the page shows of them** is the `Changes` row: plan changes and account switches only
  (`HistoryDisplay+Page.swift`, `shownChanges`; *The Limits table*). Early resets, window changes
  and reconnections stay off the page.

The popover does not use that fold. Its window facts are read on their own
(`AppDelegate`, `loadWindowFacts`): `window_added`, `window_removed`, `window_width_changed` and
`early_reset` of the live account alone, since the last look; no plan change, switch or
reconnect. A width change and a window added at the same instant are paired into one
restructuring (`HistoryDisplay.changeEntries`) and named by `DeltaLine.windowFactTokens`
([explanations](explanations.md#triggers-and-tokens)). An account switch reaches the popover by its own
path ([explanations](explanations.md#the-account-switch)).

## Claude app account reconnection

An explicit reconnection to a different verified Claude app account or organisation records an
`account_rebound` fact. No binding identity is printed or stored in that event; its `new_value` is
the arrived account's key, the digest a switch row holds. When the switch to that account follows,
the two are one entry, the switch's (*Account changes*). Neither surface shows a reconnect on its
own: the page's `Changes` row shows the switch, and the popover does not read reconnects. Claude's series are kept per account like Codex's (*Whose history it
is*). A stopped source produces no new quota readings before reconnection. Tests:
`ClaudeAppDisplayTests.testHistoricalSourceAndChangedAccountFact`, `ClaudeAppSourceTests`, and
`HistoryReportReaderAccountTests.testClaudeReconnectFoldsIntoTheSwitchToItsAccountWhateverTheTime`.

## The headline

The first level that applies gives the headline and its supporting line.

| # | When | Headline | Supporting line |
|---|---|---|---|
| 1 | A tool was unavailable in the period | `Claude was unavailable 4 times` (`once`, `twice`) | `Last on Dec 10 · about 4h 5m in total.` (the total only when every length is known), then the other tool's own count: `Codex was unavailable twice.` |
| 2 | Nothing unavailable, and a limit was reached | `Claude reached its weekly limit twice` | The other tool's own highest-priority hit, of whatever kind (`Codex reached its 5-hour limit once.`), else `Work continued on usage credits.` or `Access stayed open.` |
| 3 | Nothing reached, a limit window ended | `Claude’s highest weekly reading was 95%` | The runner-up the same way: `Codex’s highest weekly reading was 55%.`; left out when there is none |
| 4 | No limit window, work exists | `25 active days out of 30` (days on which either tool has work) | `Kvotar has no limit readings for these dates.` only where both tools' limit readings, a tool with no column too, were read and hold no reading of any limit at all (`HistoryLimitFacts.readingsRecorded` false: no account, model or calendar-month reading, an open month's too; a coverage date is no proof either way); otherwise none, and the Limits table says `No completed limit windows to show` |
| 4b | No limit window, no work | The newest dated change (`Claude’s plan changed Pro → Max on Dec 14`), else `Kvotar couldn’t read its records just now` | — |
| 5 | Nothing at all | The empty line | — |

- **Level 1 is ranked by unavailable times** (`Closed.stops`), Claude on a tie, never summed
  across tools. A total length is said only when every closing in the period has a known length.
- **Which limit level 2 names:** the longest kind any shown tool reached, in the built priority:
  the account's weekly limit, the provider's monthly window, the calendar month, a model's weekly
  limit, the 5-hour limit. One tool is named, the one with more reached windows of that kind (Claude
  on a tie). A model is named by the model the tool reached most often (on a tie by name, then by
  key, an unnamed one last), as its row names it, with its number where a tool has two models of
  one name or two with none: `Claude reached its Fable weekly limit once`, `Claude reached its
  Fable 2 weekly limit once`, `Claude reached its Unnamed model 2 weekly limit once`; a tool's one
  unnamed model, `Claude reached one of its model limits once`. Level 3 names it the same way. The provider's month is `monthly`, the calendar month
  `calendar-month`.
- **The access sentence** speaks of exactly the named tool's counted hits: `Work continued on usage
  credits.` when the stop record shows credit spending at every one, `Access stayed open.` when it
  shows access open at every one, and nothing otherwise. It stands only where the other tool reached
  nothing. An earlier reading that names no reset never makes level 2, even at 100 %.
- **Level 3 ranks the highest raw reading** of every shown limit window that ended in the period,
  any limit. Ties go to the latest end, then the built priority, then Claude, then the model key. A
  limit whose only record is a reading that names no reset leads with its date: `Claude’s highest
  weekly reading was 93% on Dec 4`. A calendar month hidden behind a provider window never leads,
  nor one whose cell shows only that the readings could not be read.
  `No stop recorded` is gone.
- **Level 4** counts the days of the tools whose work was read; where the other tool's work could not
  be read the line names the tool: `Claude: 5 active days out of 30`. Where any shown tool's work is
  only partly covered, the count alone: `81 active days`.
- **Level 5 is the empty page only:** no tool has a column. The empty line names the period:
  `No local Claude Code or Codex activity in the last 12 months yet.`
- **Unavailable is not a full limit.** A limit can be reached while work goes on with usage
  credits, or for one model only. The stop record tells them apart
  ([counting](stops-and-plan-check.md#the-stop-record)).
- **The words are `reached` and `unavailable`,** never `Access closed`, `stop`, `ran out`, `lost`
  or `locked out`, and never a claim about work time.

## The Limits table

Under each tool's name, the coverage lines say where its records start inside the period (see
*Coverage*). One row per limit, in this order; a row is left out when no tool has anything for it.

| Row | Each cell says |
|---|---|
| `Weekly limit` | Reached, every ending known: `Reached in 2 of 4 weeks`, then `Highest other reading 81%`. Reached, some endings not known: `Reached twice`, then `Highest other reading 81%`. Not reached: `Highest reading 81%`, then small `in 4 weeks`, or with one week `Week ending Dec 17`. None ended: `No weekly window ended in this period` |
| `Monthly limit` | The same shapes by month (`Reached in 2 of 3 months`, `Month ending Dec 1`, `No monthly window ended in this period`). Beside a provider window, the calendar month adds one small line when it was reached: `Calendar-month limit reached once` |
| `<Model> weekly limit` | One row per tool and model, the other tool's cell blank. The weekly shapes |
| `5-hour limit` | `Reached in 3 windows`, then `Last window at 100% ended Dec 10` (the latest reached window's end). None reached: `Highest reading 88%`. No denominator |
| `Unavailable` | Only when a tool has a closing that starts in the period. `4 times · last Dec 10`, then `About 4h 5m in total`, or `Total duration unknown`. Every other column shown, one of work alone too: `None recorded`; `None recorded since Dec 16` when its record starts inside the period (instants compared); `No access records for these dates` when it has none; the unread line on a failed read |
| `Changes` | At most two summaries per tool. Plan: `Plan changed Pro → Max on Dec 18`; several: `Plan changed twice · last Max → Pro on Dec 8`. Account: `Account changed on Dec 8`, `Account changed twice · last Dec 8` (never an email or a key). Under the plan summary, outside the cap, the plan counts |

- **A tool with no limit window** reads `No completed limit windows to show` once, in its first
  free cell (above); with no row at all on the page, the table holds that line alone.
- **A stop record that could not be read** makes no `Unavailable` row on its own. Where the row is
  shown, its cell says so; where it is not, the line `Access records couldn’t be read just now`
  stands under the tool's name.
- **A monthly cell that shows only a failed read** shows nothing of the calendar month's readings
  below 100 %; the headline does not rank them and the caution does not count them. A reached
  calendar month still adds its small line.
- **One caution line** under the table when any counted window's ending is not known: `Based on
  recorded readings. Some limits may have been reached between readings.`
- **Counted once.** A week counts once per limit, however many times the limit was reached in it. A
  stop with several closings in the period counts once.
- **Reached means a reading at 100 % inside the window's own dates,** as the fold counts it. A
  reading taken after its own reset is none. A reading from 99.5 up to 100 reads `99%`.
- **`weeks`, or `weekly windows`.** In a period that holds a week that ended early the row says
  `weekly windows` (`Reached in 3 of 6 weekly windows`), because such a period can hold more of
  them than calendar weeks.
- **Model rows** are ordered by tool, then name (unnamed last), then key. An unnamed model reads
  `Unnamed model`, with an ordinal when a tool has two (`Unnamed model 1`, `Unnamed model 2`); a
  name used twice in one tool takes one too. Keys are never shown.
- **An earlier reading** that names no reset is a small line in the weekly cell: `Earlier reading:
  93% on Dec 4`; it counts no week.
- **What could not be read** reads `Kvotar couldn’t read its records just now` in the cells that
  rest on it, and nowhere else: the stop record (`Unavailable`, the calendar month and every access
  word), the readings (`Weekly`, the provider month, `5-hour`), Codex's recorded week ends
  (`Weekly`), the changes (`Changes` and the plan counts). A row is kept for a part that could not be
  read.
- **The plan counts** sort each finished week of the period into one place: wholly on one plan, a
  week that spanned a change, or a week whose plan is not known. Under the plan summary: for each
  plan left in the period, oldest first, `3 of the 12 finished weeks were on Pro`; then `1 week
  spanned the change` (with several plan changes, `1 week spanned a plan change`); then `Plan not
  known for 2 finished weeks`. With a single finished week: `The 1 finished week was on Pro`.
- **A week spans a plan change when the plan changed inside it,** also when it came back to the
  first plan before the week ended. Such a week is counted apart, under neither plan.
- **Plans are named as the badge names them** (`Pro`, Codex `team` is `Business`), except where two
  plans named in one tool's cell would read alike (both sides of the newest change and every plan a
  week is counted on): then the whole cell keeps the provider's words (`Plan changed prolite → pro`).
- **Leave the page:** early resets, window changes, reconnections and `N more changes`; `partly
  seen` counts.

## The Work table

Under each tool's name, whose work it is: `Current account · this Mac`, or `All work on this Mac ·
account not identified`, only for a tool whose work was read and has work. Rows, in order; a row
with nothing in any column leaves the table, except `Tokens`:

| Row | Each cell says |
|---|---|
| `Tokens` | The displayed tokens of the period, large. Under it, the change: `↑ 12% vs the 30 days before`, `↓ 5% …`, or `About the same as the 30 days before` under 1 % |
| `Est. token value` | `$1,460` in the large figure type, then small `at API rates · not a bill`. Only with a valid price table and priced work; a column whose work no rate priced is blank there, never `$0` |
| `Active days` | `24 of 30 days`; the count alone (`81 days`) when the period is only partly covered. Then the day squares, then `Busiest Wed Dec 9`. On `12 months` the row spans both columns (below), and the line beside each tool's count reads `Busiest month Oct · busiest week Oct 11 – 17` (below), with a block only for a tool that has work; a year with no work has no `Active days` row |
| `Top projects by tokens` | Three project rows, name and tokens, grouped as the popover groups them ([local usage](local-usage.md)) |
| `Top models by tokens` | Two model rows, name and tokens |
| `Sessions` | Small: `164 sessions` (Codex: `threads`), grouped by thousands (`1,164 sessions`) |

- **The day squares.** One square per local day, oldest first, in the tool's colour: an outlined
  square for a covered day without work, and four filled levels for a day with work, relative to
  the tool's busiest day of the period (level = ⌊4 × tokens ÷ busiest⌋ + 1, at most 4). Days before
  the tool's records start, without work, are blank; any recorded day with work is filled. On `7
  days` and `30 days` they are one row under the count, 8 pt squares. On `12 months` the row spans
  both tool columns and stacks one labelled grid per tool, 9 pt squares: the tool's name, its count
  and its busiest month and week above; month names over the columns; `Mon` `Wed` `Fri` at the left; weeks as
  columns starting on Sunday; a `Less ▢▢▢▢▢ More` key under the last grid. No squares for a column
  whose work was not read or that has none. Where they cannot fit their column (the 30-day row and
  the year grid at the 560-pt minimum) the words stand alone.
- **Hover.** Pointing at a square shows, at once and beside the pointer, the page's own small dark
  label, `Wed Dec 16 · 182.4M`, or `Wed Dec 16 · no work` for an outlined day, in all three periods,
  and outlines that square; both go when the pointer leaves. The system tooltip is not used: on the
  page it never showed. The square under the pointer is worked out from the point alone
  (`HistorySquareHit`): each square owns its place and the gap after it, and a blank square is no
  day. The label is drawn over the scroll view, so no row covers it and no edge cuts it: it stands
  below and right of the pointer, above it where it would cross the bottom of what the window
  shows, left of it where it would cross the right edge (`HistoryHoverPlacement`). Its text reads
  4.5 : 1 on its opaque fill. The squares and the label are
  hidden from VoiceOver: the spoken cell keeps the count and the busiest day (on `12 months`, the
  busiest month and week).
- **The busiest month and week** (`12 months`, the maintainer's decision of 22 December 2026). The
  month is the calendar month with the most tokens in the period; a month the period's edges cut
  counts what lies inside it. Its short name, with its year only where the period holds that name
  twice (`Dec 2025`). The week is the year grid's Sunday-to-Saturday column with the most tokens,
  written as its first and last day inside the period: `Oct 11 – 17`, `Sep 27 – Oct 3`,
  `Dec 28 – Jan 3` across the year, one day (`Dec 20`) where the column holds one. Ties go to the
  most recent. Partial history changes nothing in the rule. `7 days` and `30 days` keep
  `Busiest Wed Dec 16`.
- **The change line needs a fair comparison.** It is shown only when the period before, of the same
  length, lies wholly inside the tool's local coverage and belongs to the same account. Otherwise
  it is left out. It is never shown where either period is partly covered. The period before has as
  many local days, all of them whole; before `12 months` it is the twelve months before.
- **No change line while the account is not known.** With no account proven, or in the "account not
  identified" mode, every session of the tool is read, so the two periods can be two accounts'. The
  totals are shown all the same.
- **An active day** is a local calendar day with at least one request that carried tokens. Of two
  days with equal tokens the more recent is the busiest.
- **The change figure.** `About the same` when the change is under 1 % before rounding; `↑ over
  999%` above 999 % before rounding, `↑ 999%` at exactly 999 %; a half rounds away from zero
  (1,000,000 → 1,145,000 is `↑ 15%`). Each is decided on the two token counts themselves, in exact
  whole-number arithmetic that holds for any two counts, however large. No line when the range before held no work.
- **Priced quietly.** The page's reads use the popover's rates and arithmetic, but a model with no
  row of its own is neither logged nor recorded in `unpriced_models`: the worker reads periods the
  reader never chose ([estimated value](estimated-value.md#unpriced-models)).
- **With no price table** there is no value row and the footer has no price date. A table stamp
  that is not exactly three numbers naming a real day (`2026-02-30`, `2026-extra-12-01`) counts as
  no table. No `≈` and no fallback note: a value priced partly at a fallback rate is shown as any
  other.
- **`Top`, never `favourite`.** The ranking is by tokens on this Mac and says only that.
- **No total across tools,** for tokens, sessions, models or value. The two tools count tokens
  differently ([local usage](local-usage.md#counting-tokens)).
- **Estimated value is never set against a plan's price.** It is what the work would cost at API
  rates, not what was paid and not a saving ([estimated value](estimated-value.md)).
- **Under the Work table,** only when squares are drawn: `Brighter squares mean more tokens for that
  tool.`
- **Left out:** busiest weekday, largest sessions, single days.

## Coverage

Limit records and local records reach back different distances, and neither reaches a full year on
most Macs. The page says so in three places and nowhere else.

- **The `Partial history` mark** under the headline, when the period starts before the local
  records of any shown tool: `Partial history · records on this Mac start Sep 20, 2026`. With two
  columns that differ, the tools are named: `Partial history · Claude records on this Mac start Jul
  2, 2026`, or `Partial history · records on this Mac start Jul 2, 2026 (Claude) and Apr 29, 2026
  (Codex)`. A start that is not established gives no date: `Partial history` alone. Work that could
  not be read makes no mark.
- **The coverage lines under each tool's name in the Limits table,** for every column shown, one of
  work alone too, each only when its record
  starts inside the period (after its first instant): `Weekly readings since Sep 13` and `Access
  records since Dec 16`, each on its own line and tested on its own. A date in a year other than
  that of the period's last day carries its year (`Access records since Dec 20, 2025`). A source
  that could not be read gives no line. Weekly readings start at the earliest of Kvotar's own and
  the tool's earlier readings; the first reading that one of the account's weeks counted, whatever
  the period, also where that reading was saved without its window's length and only a later one
  says that it was a week. The Claude app's earlier readings name no reset and still count here.
- **The footer** (below).

**Where local records start** (ruled 21 December 2026): the local day of the tool's oldest stored
request among the sessions shown, but no earlier than the day 90 days before Kvotar first watched
the tool. The date is the same whatever the period.

- **Why the 90 days.** The first sweep reads the session files changed in the last 90 days, and one
  old request inside such a file can sit months before the next
  ([local usage](local-usage.md#where-a-tools-local-records-start)).
- **First watched** is the earliest poll on record of the tool, on any account: the sweep is the
  tool's, not an account's. Each record counts by a poll's own time, a model's limit readings included. An hour's summary counts by its
  last poll, because the hour's start can lie on the local day before the first poll.
- **The accepted cost:** the days just after that date can hold less than what happened (*Known
  gaps*).
- **Not established** when no stored request is shown, or nothing says that Kvotar ever watched the
  tool. A period longer than 30 days is then marked partial for that tool; a shorter one is not.

Limit records start on three dates of their own, whatever the period: the first run of the stop
record, the first of Kvotar's own weekly readings, and the first weekly reading the tool kept
earlier. Each is the first reading that could count in the row it covers: a 5-hour reading, a
model's, or a Codex reading with no reset starts no weekly record. An account with only a monthly
limit has no weekly date.

An account change inside the period is not designed around. The page shows the live account's
records (*Whose history it is*); the `Changes` row dates the switch.

## Footer

One note line on the left, one link on the right.

- `Est. token value uses API rates checked Dec 1.` once, only when a value row is shown. The date is
  the price table's own.
- **`Is your plan right? Plan Check ›`** opens the Plan Check window in its ordinary opening. It is
  the only link on the page.

Whose work each column shows moved under the tool's name in the Work table.

## The look

Dark on every Mac. The window keeps its title bar; everything under it uses these values.

| Part | Value |
|---|---|
| Page background | `#020B16`, with a faint blue glow at the top right |
| Table panel | White at 3 % over the page, 1 px border at `#B8DBEF` 15 %, 10 pt corners |
| Text | `#FFF6E4`; secondary `#B7CEDA`; notes `#8FA7B6` |
| Eyebrow and the `Partial history` mark | `#FFC074` |
| Tool names | Claude `#6FB0EE`, Codex `#5EC4B6`: the dark values of the app's two tool colours (`Theme.claudeAccent`, `Theme.codexAccent`), fixed, not following the system appearance |
| The Plan Check link | The text colour, never a tool's colour |
| Type | The system monospaced font for the eyebrow, headline, labels and values; the system font for the title, the supporting line and the switch. Title 17 pt; headline 22 pt semibold; the token and value figures 19 pt semibold; values 13 pt; labels, small and supporting lines 12 pt; the year grid's month and weekday names 10 pt. Native control sizes stay |
| Width | The content, header included, at most 960 pt wide and centred |
| Day squares | The tool colour at 60, 73, 86 and 100 % for the four levels, over the panel; an outlined day white at 18 %; the key in the secondary colour. The lowest level keeps 3 : 1 against the panel, also under the glow (Claude 3.7 / 3.3, Codex 3.9 / 3.6) |
| Contrast (measured) | WCAG ratio on the page, on a panel, and under the glow at its brightest: text 18.4 / 17.5 / 15.2; secondary 12.1 / 11.5 / 10.0; notes 7.9 / 7.5 / 6.5; eyebrow 12.3 / 11.7 / 10.2; Claude 8.6 / 8.2 / 7.1; Codex 9.5 / 9.0 / 7.8. Every pair passes 4.5 : 1 (`HistoryPageThemeTests`) |

Nothing on the page carries meaning by colour alone: a square's brightness repeats what the count,
the busiest day (month and week) and its hover label say. The squares are the only picture.

## What went away

These left the app with step E:

- The four modes: Weekly recap, Explore quota, Explore usage and Hard blocks, with their charts,
  hover cards, day lens, hour chart, pattern note, allowance history and the work-per-1% line.
- Typed destinations into History and the scope banner. Every door opens the plain page.
- The popover's `N more projects ›` jump on `Today`. It expands the list in place, as in every other
  period ([popover](popover.md#links-to-history)).
- The provider control (`All | Claude | Codex`) and the keys for charts.
- Blocks read from old notification rows. The page reads the stop record only. A block from
  before the stop record existed no longer shows; those rows are deleted after 90 days in any case.

Accepted losses, with no replacement: the window-by-window view of 5-hour windows, the weekly
climb curve, warnings by day, the hour-of-day pattern, the full change log, the work-per-1%
verdict, the largest sessions, and a single day in detail.

What stayed: the window's lifecycle, the account rule, the one pricing path, the window fold (the
forecast's shadow tables read it too) and the work-per-1% series itself
([capacity learning](capacity-learning.md)), which only loses its line in History.

The popover's footer label became `History ›`, which settled the open label ruling on the
[popover](popover.md) page.

## Rejected alternatives

- **A page about work only,** with a single link for limits. A quota app's history that says
  nothing about quota misses its point.
- **Illustrated story cards, one at a time.** Pleasant, but they inform without answering the
  question above, and need stepping through.
- **A tool picker in place of two columns,** and **calendar periods with stepping back.** More
  controls than a rarely opened page should need.
- **A limits card fixed to "Plan Check's period".** The plan check has no single period: eight
  weeks for the assessment, four for recurrence, thirty days for stops.
- **Weekly bars.** Plan Check already draws the weeks with their dates. (Day squares were rejected
  with them at first and taken back on 22 December 2026: see Decided 16.)
- **A light version following the system appearance.** Tried in the prototype; the page read as a
  plain report.
- **A copy or send button.** See Decided 9.

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| Early days can be thin | A tool may have deleted older session files before Kvotar's first sweep, and a long-lived file can hold one early request, so the days just after the local records start can show less work than there was, and a change against them can be too large | None; accepted with the rule |
| An hour of old polls that is all there is | Where the first polls of an old install left nothing but an hour's summary, the first poll is taken at that hour's last one. In a time zone off the whole hour the records can then start a day late | None; late is the safe side |
| A year of limits | Kvotar's own limit readings and its access records start when it began watching the account; only weekly readings a tool kept reach further back. `12 months` will be partial for a long time | None; the coverage lines say so |
| Plan Check's link target | The link opens the window's ordinary opening, not the tool or week a line was about | None planned; the plan check allows a deep link only for an exact account, limit and dates |
| Limits already on record | The rules are checked on made-up readings only. The records Kvotar has saved on real Macs, from older versions too, have not been compared with what these rules make of them | Check them before the page ships |
| A window given back at the report time | Codex takes a week away, replaces it, and gives the old one back at the exact second of the report. The report may then lose the old week's reading at 100 % | None scheduled |
| A calendar month that resets seconds after midnight | It is counted from midnight, so a reading in those seconds is lost and the month can count a few seconds early | None scheduled |
| Two zeros on a moved reset | When Codex moves a running window's reset later by exactly the time between two readings at 0 %, both are taken for a window that has not started and left out | None scheduled |
| A running week ended by a stored one that never started | Where Kvotar stored weekly windows from a stretch that had not started, a week that was still running can be shown as ended at the first of those readings | None scheduled |
| An old reading that fits no known limit | A reading saved without its window's length, whose reset is too far ahead for the length worked out, is left out even at 100 %: its limit cannot be named | None scheduled |
| The plan in an account's first hour | When the very first hour Kvotar watched an account holds both its first 100 % and a plan change, the plan at that hit is shown as not known once the hour's readings are cleaned up. Where an earlier reading from just before that hour names another plan, the hit can show that earlier plan | None scheduled |
| Speed | Measured again in the look round, a cold read and a warm switch. The account's whole record of limits is read for every period. A release build reading both tools from a realistic made-up year (per tool 122,640 polls, 200,020 requests, 2,007 sessions) took, median of five: `7 days` 0.50 s before the step-D read changes and 0.42 s after, `30 days` 0.58 and 0.48 s, `12 months` 1.59 and 1.02 s. What is left at `7 days` and `30 days` is the limits read, about 0.2 s per tool. A stress year with a reading run for every poll took 3.5, 4.4 and 14.0 s before, and was not timed again. It grows with the record (`HistoryPageSpeedTests`, opt-in) | Bound the deadline matching of the window building to the windows that can end near each reading |
| A monthly limit with no month in the period | An account whose only limit is monthly and whose last month ended before the period shows no `Monthly limit` row, so nothing on the page says it has one | None scheduled |
| A report in the same second as a pick | A Codex report committed in the same second as the worker picks a page's period can be missing from that page, which is then marked fresh. The next write corrects it | None scheduled |
| One local write counted twice | A turn that brings tokens and a change the popover reports can be counted as two writes, so one page is read once more than needed | Count the commit notice for tokens, and signal apart only for other History evidence |
| A first read that keeps failing | With no page held yet (a cold open, or after an account switch), a `30 days` read that keeps giving nothing while writes keep arriving can keep `7 days` and `12 months` from being read. The turn rule above holds once a page is held | Rotate failed first attempts too |
| The shown page's place at the next midnight | After a refresh in which the shown page went last, the worker can go idle still marking that refresh done; at the next midnight `30 days` is then read before the shown page, which keeps yesterday's dates until its turn | Clear the mark when the queue drains |
| An open month read in its first seconds | A Codex monthly reading taken seconds after midnight on the first, with a reset seconds later, rounds to the month's start and is dropped; with no other reading the page can say `Kvotar has no limit readings for these dates.` | Check the monthly readings of the runs before grouping them by the rounded reset |
| Only the live account's history is shown | A remembered account's history is kept and shown nowhere; the `Changes` row is the only trace of it | Proposals, each its own decision: an account picker in History; a "last seen" line for an inactive account ([product scope](product-scope.md#known-gaps)) |
| Live diagnostics can read the live database | With `KVOTAR_LIVE=1`, Core `LiveDiagnostics` opens `SQLiteStore.defaultPath()` in several tests, and `ExplanationLiveDiagnostics` falls back to it before copying the file | Require an explicit database copy in every live test, opened read-only without migrations (`SQLiteStore.openReadOnly`) |

## How it was built

No issue: this was the maintainer's own work, and this page was the agreement. One branch
(`history-v2`), one step per session, one pull request to the main branch, so the main branch never
held half of the window. No step added a network request, a migration or a command.

| Step | Delivered |
|---|---|
| **A** | Core: the limit facts for a date range, per tool (`HistoryLimitFacts`) |
| **B** | Core: the work facts for a date range, and where the tool's local records start (`HistoryWorkFacts`) |
| **C** | The display model: the period, the headline rule, both tables, the coverage lines, the footer and every string (`HistoryPage`, `HistoryDisplay.page`) |
| **D** | The window: the one page, the period switch, the dark look and the day squares; `N more projects` expanding in place on `Today`; the footer `History ›` |
| **E** | Removal of the four modes and the reads only they used, and this page in place of the old one |

### Step A — limit facts for a date range

- **Built.** `HistoryLimitFacts`, read by `HistoryReportReader.limitFacts` from
  `SQLiteStore.readHistoryEvidence`; the windows are worked out in `HistoryLimitWindows.swift`.
- Reuses `StopReader`, the window fold, the plan check's Codex window ends and its months. It adds no
  second way to count a stop, a week or a window.
- The range is passed in. Nothing in the result depends on the plan check's 30-day, four-week or
  eight-week rules.

### Step B — work facts for a date range

- **Built.** `HistoryWorkFacts`, one per tool, read by `HistoryReportReader.workFacts` from
  `SQLiteStore.readHistoryWork`.
- **The popover's own report.** The cells are folded as every period of the
  [Usage breakdown](usage-breakdown.md#by-project) is (`DailyLocalReportReader.fold`), so the
  popover and History agree on a project's tokens for the same dates. History reads them, the
  sessions and the day totals in one grouped pass over the period's requests
  (`SQLiteStore.historyCells`), then one sum of the range before; the popover's `dailyLocalRead` is
  unchanged. The earlier read, `dailyLocalRead` once for the period and a token sum per day
  (`readHistoryWorkByDays`), is kept as the test reference. `HistoryWorkOnePassTests` compares
  the two for Claude across every period, four owner cases and two time zones, down to the priced
  facts. For Codex, and for Claude with one-hour cache writes, it compares the read itself (rows,
  sessions, dates and sums) across the three periods and two zones with no account known, not the
  priced facts. It also counts the queries where they run: one grouped pass per period, never one
  per day.
- **One moment.** The owner, where the records start, the period, its days and the range before are
  read in one database transaction. A sweep that stores old requests meanwhile cannot make one day
  larger than the period.
- **Whose work:** the sessions of *Whose history it is*
  ([local usage](local-usage.md#sessions-by-account)).
- The active days are given with their tokens, per tool. The days on which either tool worked, for
  the headline, are step C's to count.
- A tool with no work in the period has no row data and keeps the date its records start. A failed
  read is `isUnread`, never "none".

### Step C — the display model

- **Built.** `HistoryPage`, with `HistoryPeriod`, built by `HistoryDisplay.page` in
  `HistoryDisplay+Page.swift`, `+PageLimits` and `+PageWork`. One summary per tool decides what each
  source holds or that it was not read; the headline, the rows and the coverage lines read only it.
  Lines carry a role (value, detail, small, the token figure, a ranked name and value) for the view
  to style. Dates are written in the injected calendar's zone. A model limit is named by its newest
  name over the account's whole record, whatever the period. `HistoryWorkFacts.ownerKnown` says
  whose work the line under each tool's Work heading speaks of (`Current account · this Mac`). Tests: `HistoryPage*Tests`, which also sweep every string of
  every page they build. The size check spares, by role and place, only the Work table's token and
  value figures, the values of its ranked lines and the squares' hover labels, chosen by where each
  stands and never by its text; it checks every other string, the Work table's labels, names and
  detail lines included, and a string outside the Work table that reads like one of its figures. The sweep also refuses the words
  the look round took off the page: `Access closed`, `stop`, `ran out`, `partly seen`, `fallback`,
  `peaked` and `≈`.
- Every string comes typed from the model; the view computes nothing.

### Step D — the window

- **Built.** `HistoryPageView` prints the page in `HistoryPageTheme`'s fixed look;
  `HistoryPageViewModel` holds the three pages, the period asked for and the one worker;
  `HistoryWindowController` hosts them in a dark window and gathers writes into one refresh.
  `PollCoordinator.historyPage(pick:)` reads both tools under one `now` and the current calendar,
  behind the same owner-pass wait and account checks as before, through
  `HistoryReportReader.pageFacts`; `onHistoryRecordsChanged` and `onHistoryDayMayHaveChanged`
  tell the window of writes and turns of the clock (`HistoryWindowController.listen(to:)` wires
  them for the app and its tests). The attribution engine reports every committed flush
  (`AttributionEngine.setStoredObserver`), and an accepted Codex report that changed stop evidence
  raises the same notice.
- The view is new; the controller and the account-change rule are kept.
- Proof: `HistoryPageSnapshots` draws every case at 860 × 640, at full height at 860 and 560 pt
  wide, and the longest at 560 × 420, plus the switch mid-read and the first read;
  `HistoryPageSquaresTests` pins the squares, the year grid and where they fit; with
  `KVOTAR_SNAPSHOT_DIR` set it writes the pictures. `HistoryPageThemeTests` pins the look and its
  contrast; `HistoryPageViewModelTests`, `HistoryWindowControllerTests`, `HistoryPageFactsTests`
  and the coordinator's History page tests pin the loads, closing, both ways in and the minimum
  size; the coordinator's tests drive real writes with the window open (a watcher's ordinary turn,
  a Codex report between polls), the real owner-pass wait with the controller's own timer, and an
  account switch paused mid-publish. `HistoryPageTruthTests` pins the lines code review 4 found
  false. Every fixture the pictures draw is checked for facts no read gives (a full reading without
  its hit, projects over the total). `PopoverFooterRenderTests` reads the drawn footer: the word
  once and one chevron.

### Step E — removal and the page swap

- **Built.** The old modes' views, display models, destinations, previews and fixtures left the
  app, with the old 30-day report (`HistoryReport.ToolReport`, `HistoryReportReader.report`) and
  the store reads only it used. `HistoryReport` keeps what the page and Plan Check share, the
  recorded stop (`LimitBlock`) and `AccountChange`, and `periodDays`, which no screen reads: the
  page's periods are `HistoryPeriod`'s and Plan Check's is `PlanCheckRules.periodDays`; only tests
  and the opt-in live diagnostics read it. The window fold and the work-per-1% series stayed. This page replaced the old one.

## Code and tests

App: `App/HistoryWindowController.swift`; `App/PlanCheckPlacement.swift` (`WindowPlacement`, shared
with Plan Check); `App/AppDelegate.swift` (the History wiring); `App/MenuBarController.swift`
(`onOpenHistory`, `statusItemAnchor`); `App/PollCoordinator.swift` (`historyPage`).

Core, under `Packages/KvotarCore/Sources/KvotarCore/`: `History/HistoryLimitFacts.swift`,
`History/HistoryLimitWindows.swift`, `History/HistoryWorkFacts.swift`,
`History/HistoryReportReader.swift` (`limitFacts`, `workFacts`, `pageFacts`, `recordedBlocks`,
`accountChanges`), `History/HistoryReport.swift`, `History/QuotaWindowOutcomes.swift`;
`Storage/SQLiteStore+HistoryEvidence.swift`, `+HistoryWork.swift`, `+HistoryOwner.swift`,
`+History.swift`; `State/PlanChangeStability.swift`; `Attribution/AttributionEngine.swift`
(`historyPageFacts`). The series and project grouping files in `History/` belong to
[capacity learning](capacity-learning.md) and [local usage](local-usage.md).

UI, under `Packages/KvotarUI/Sources/KvotarUI/`: `Model/HistoryPage.swift`,
`Model/HistoryDisplay.swift` (the change fold the popover's window facts read),
`Model/HistoryDisplay+Page.swift`, `+PageLimits.swift`, `+PageWork.swift`, `+StopRows.swift` (the
stop rows Plan Check prints), `ViewModel/HistoryPageViewModel.swift`,
`Views/History/HistoryPageView.swift`, `Views/History/HistoryPageTheme.swift`,
`Views/History/HistorySquaresHover.swift`.

Tests. Core: `HistoryLimitFactsTests`, `HistoryLimitWindowsTests`, `HistoryWorkFactsTests`,
`HistoryWorkOnePassTests`, `HistoryPageFactsTests`, `HistoryReportReaderTests`,
`HistoryReportReaderAccountTests`, `HistoryStopRecordTests`, `QuotaWindowOutcomesTests`,
`PlanChangeStabilityTests`, and `HistoryPageSpeedTests` (opt-in). UI: `HistoryPage*Tests`,
`HistoryPageSnapshots` (writes the pictures when `KVOTAR_SNAPSHOT_DIR` is set),
`HistoryStopRowsTests`, `PlanCheckSurfacesAgreeTests`, `PopoverFooterRenderTests`. App:
`HistoryWindowControllerTests` and the coordinator's History page tests.

## Acceptance cases

Each is a synthetic fixture and the page it must give. `30 days` unless said.

| Case | Headline | Must also show |
|---|---|---|
| Claude unavailable 4 times with known lengths; Codex watched, none | `Claude was unavailable 4 times` | `Last on <date> · about <total> in total.`; Codex's `Unavailable` cell `None recorded` |
| Claude unavailable twice, one still under way | `Claude was unavailable twice` | No total in the lead; the cell says `Total duration unknown` |
| Weekly limit reached twice, work went on with credits both times, nothing unavailable | `Claude reached its weekly limit twice` | `Work continued on usage credits.`; no `Unavailable` row |
| Both tools watched, nothing reached | `Claude’s highest weekly reading was 81%` | `Codex’s highest weekly reading was 55%.` |
| Fresh install today, 30 days of local work, no limit records | `<n> active days out of 30` | `Kvotar has no limit readings for these dates.`; the Limits table says `No completed limit windows to show` |
| First day: work today and a weekly reading today, no window ended | `1 active day` | No supporting line; the Limits table says `No completed limit windows to show` |
| Claude unavailable; Codex has work only, its access record starting Dec 16 | `Claude was unavailable …` | Codex's `Unavailable` cell `None recorded since Dec 16`; `Access records since Dec 16` under its name; its `No completed limit windows to show` |
| `12 months`, limits and no work for either tool | By levels 1–3 | `No local work`; no `Active days` row, no squares |
| `12 months` on a Mac watched for three months | By levels 1–3 over the covered dates | `Partial history · …`; `Weekly readings since <date>`; no change line; `Active days` without a denominator; blank squares before the records |
| Only Claude installed | Any | One column; no Codex name anywhere |
| Codex unavailable, no local work | Any | Codex column in both tables; `No local work` |
| A plan change inside the period | Any | `Changes` dates it and says how many of the finished weeks were on the earlier plan, and apart from them how many spanned the change |
| The same fixture at `7 days`, `30 days`, `12 months` | — | The week ending on one date shows one figure in all three |
