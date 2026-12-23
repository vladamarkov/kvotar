---
summary: The agreed rules, built on this branch, for three things — Kvotar's own record of each time a limit stopped a tool; the one-time import of the past limit readings that Codex keeps in its session logs and the Claude desktop app keeps in its own file; and the plan check, which gives one conclusion per tool from the developer's own record, shows the rule behind it, and suggests one next step without promising an outcome.
read_when: Building or changing the stop record, the list of stops in the Plan check window, the keeping of usage credits spent, the import of past limit readings from Codex's logs or the Claude desktop app's file, the plan fields kept with each reading, the bundled plan table, the Plan check window, its conclusion rules, its question, its request to an administrator or its popover line, how a saved or early reset is counted, or any copy that compares one plan with another.
---

# Stops, past readings and the plan check

**Version note.** [Plan Check v2](plan-check-v2.md) supersedes the affected rules on this page for the next implementation, including the older-reading restriction, thin-history fallback, open week, comparison and price rules. This page remains the record of the first implementation and the source for unaffected rules.

## Questions for owner

1. **The plan check's thresholds are starting values.** Two weeks in four, three days in 30,
   eight weeks under 25 %, and 90 % used for a tight week or a counted saved reset
   ([The conclusion](#the-conclusion), [Resets before the deadline](#resets-before-the-deadline)).
   The 90 % cut-off and the separate conclusion for one model's limit are proposals. Confirm or
   change them after the fixtures named in *Known gaps* pass, before the branch merges.

## Decided

The maintainer ruled on items 1 to 5 on 2026-12-04 and on item 8 on 2026-12-06. Items 2, 3, 6 and 7
were replaced and items 9 to 11 added between 2026-12-12 and 2026-12-15. **Part A is built:** the
record of runs, the weekly readings, the plan fields and credits kept with them, and the reader that
works out the stops ([How it lands](#how-it-lands)), and History reads it (A2). **Part B is
built:** the two imports, the plan table, the rules, the early look, the Plan check window and the
popover line. What is still open is in *Known gaps*; it all lands together, on one branch and in one
pull request.

1. **Kvotar keeps its own record of stops.** Every fresh reading is kept in the record of runs, and a
   stop is worked out from it whenever a reading was in Over quota or Spend control, whatever the
   notification switches say. This answers the History window's
   open question on what counts as a recorded block
   ([History window](history.md#decided), ruling 23): both states count, and the record does
   not depend on a notification. Reason: with **Notify me ▸ Over quota** off, History said there
   were no blocks, and a Spend control stop never appeared at all.
2. **Nobody is asked about a single stop.** There is no card in the popover, no question on a
   stop's row and no answer button on a banner. The plan check asks
   [one question about the last 30 days](#the-question-about-work) instead. Replaces a card with
   three answers after every stop (2026-12-04; dropped 2026-12-15). Reason: it interrupted after
   each stop, asked much the same thing, and no conclusion used its answers.
3. **A plan check is in scope.** It reopens *plan-right-sizing claims from utilization outcomes*,
   which the History window rejected, for a window of its own.
4. **Codex's past limit readings are imported once from its own session logs.** Claude Code's
   logs hold no limit readings, and the page says so rather than showing an empty chart.
   Added 2026-12-06: where the Claude desktop app has kept its own file of past readings, those
   are imported the same way.
5. **Usage credits spent are kept.** Before v32 no row kept the amount: a poll stored only whether
   credits were on (`extra_usage_is_enabled`), so even an immediate upgrade cannot recover what was
   spent before it ([storage](storage.md#tables-by-purpose)). Live amounts begin with the v32 runs;
   earlier spend is unknown. The plan check needs it by calendar month.
6. **The plan check gives one conclusion per tool, and at most one suggestion.** It replaces two answers
   side by side (2026-12-06). Reason: the facts alone read like a report without a conclusion, and
   most developers will not work out the next step themselves. The rule and the readings are one
   click away ([The conclusion](#the-conclusion)).
7. **A conclusion is about the past; an outcome is never promised.** Eight quiet weeks with every
   limit under a quarter may name a smaller plan and its price. It never says the smaller plan
   would be enough, because a developer who paces their work also shows low readings.
8. **The plan fields are kept as the provider reports them,** with every reading. Where they fit
   more than one paid tier, the tier is unknown and that plan gets no list price.
9. **A company seat leads straight to a request the developer sends by hand.** A monthly limit is
   assumed to be theirs alone, with the assumption shown. An amount is offered and added only by
   the developer.
10. **A week rescued by the developer's own saved reset counts like one that ran out**
    ([Resets before the deadline](#resets-before-the-deadline)).
11. **The stop record and the answer about work go into the extended diagnostics file only**
    (2026-12-15), never the default one. Reason: the extended file is a whole copy of the database,
    already holds more than these, and is made only behind its consent window.

## About this page

This page is the specification for one piece of work, agreed with the maintainer and built on one branch,
in two parts, both now built. It travels with the code. A block is read from the stop record of
reading runs, whatever the notification switches say. Old `over_quota` notification rows with no
`beside_runs` mark were blocks too until the one-page History window, which reads the stop record
only ([History window](history.md#what-went-away)). The Plan
check reads with its window closed too, so the popover line can show before the window is ever
opened.

The page was checked against the main branch on 2026-12-12, after Claude accounts, the usage
breakdown and the compact popover merged. What changed here: stops, past readings and the plan
check are per account for both tools, and three rows were added to *Known gaps*.

Each part rewrites its share of this page from "decided" to "what the code does", adds the
symbol and test names, and moves the rules that belong elsewhere to the pages that own them
(listed under [How it lands](#how-it-lands)).

Words used here:

| Term | Meaning |
|---|---|
| **Stop** | One stretch during which a tool was in Over quota or Spend control ([state](state.md#the-states)). Other pages say *block*; this page uses *stop* for the recorded thing |
| **Run-out** | A quota window that reached 100 % used, by the provider's readings ([History window](history.md#the-quota-window-outcome-fold)) |
| **Plan** | The subscription a tool's account is on, as the provider names it ([product scope](product-scope.md#account-kinds)) |
| **Usage credits** | As on [credits and monthly limits](credits-and-monthly-limits.md#terms-used-here) |
| **Saved reset** | A reset the provider gave the account, which the developer can use when they choose |
| **Past reading** | A limit reading that Codex wrote into its session log, or the Claude desktop app into its own file, before Kvotar was watching |

What this page does **not** own:

| Topic | Page |
|---|---|
| When a tool is in Over quota or Spend control, and what a block episode is | [State](state.md#blocks-are-episodes) |
| The Over quota and Spend control banners | [notifications](notifications.md) |
| How History shows stops (its `Unavailable` row and headline) | [History window](history.md#the-limits-table) |
| How quota windows are folded into outcomes | [History window](history.md#the-quota-window-outcome-fold) |
| Reading session logs, and what is never decoded or stored | [Local usage](local-usage.md) |
| Token prices and the estimated token value | [Estimated value](estimated-value.md) |
| Tables, retention and migration rules | [Storage](storage.md) |

## The stop record

### Runs are stored, stops are worked out

**Built (Part A1).** Kvotar keeps its readings for good, compacted into **runs**, and stores no stop.
A run is a stretch of consecutive fresh polls of one account whose meaning did not change. Stops,
closings, their lengths and causes are worked out from the runs by one pure reader
([The reader](#the-reader)), so a wrong rule is a code fix and not wrong data
([storage](storage.md#store-observations-not-conclusions)).

- **The writer is the poll.** `writePoll` writes the run inside the poll's own transaction, with the
  poll's own instant, after the reading's other rows. The state engine writes nothing here, and
  nothing about notifications is consulted: not the group switches, not the caps, not macOS
  permission. So a Spend control stop, and a stop with notifications off, are in the record.
- **Each fresh poll extends its account's latest run or starts one,** by the rules below. Launch
  restores, failed polls and local changes write nothing. Nothing is seeded at launch or on a
  switch. A reading with no account key writes no run; the unidentified account's key is an
  account like any other.
- **A failure keeps the poll.** The run has a savepoint of its own: if reading the latest run or
  writing the new one fails, only that part rolls back, one line is logged without contents, and
  the reading, the account switch and the rest of the poll stay. A latest run that cannot be
  decoded (any column, also a number column holding text) is left as it is and a new run starts,
  which the next poll extends; the reader skips the bad row. Every column is read by a throwing
  decode, so one bad row can neither stop a poll nor block the rest. A value of the right type but
  out of range rejects the row the same way: a time or reset outside 0 to 2200-01-01, a width
  outside 0 to ten years, a first reading after the last, an occurrence below 2. A reading's reset
  or width outside those ranges is stored as missing, and a plan reading dated outside them is left
  out, so the writer never writes a row it would reject.
- **Blocked is the one derived column,** from the same test as the state
  ([state](state.md#the-states): one blocked test, shared with the runs), with its evidence beside
  it. It reads the reading, not the displayed state, which holds Over quota for up to three calm
  polls. A model's own limit never decides it.
- **Spent is read once, from the reading as the state judged it,** after
  `degradingExpiredWindows(now:)` at the poll's instant: a limit whose reset has passed is not
  spent, also when the provider still sends 100. Each limit, models included, carries that answer
  as `spent`. Rule 3 keeps it the same through a run, and the blocked column, rule 3 and the reader
  all use it, so they cannot disagree. It is never worked out again from the stored reset: that is
  the reset the provider reported, while the state tests the one the adapter steadied, and whole
  seconds would turn 60.5 s past a reset into 60. The percents and resets stay as sent.

### When a new run starts

A model's limit is treated like any other limit here. A new run starts when any of these is true:

1. The last reading is more than 10 minutes old (`cachedStateTTL`), or the clock went back.
2. Blocked or clear changed, or a signal did (the provider's flag, the spend-control flag, the goal
   database).
3. The set of limits that came with the reading changed, or a width, or which of them are spent.
4. A limit's reset appeared, went, or moved more than 60 s from the run's **first** reading of it.
5. A used percent fell, or a used amount did (credits or monthly). A percent that went missing or
   came back counts here too: a fall across the missing reading could not be seen otherwise.
6. Credits changed between paying, not paying and not reported. The monthly cap or its unit changed.
   The credits cap, its unit or who manages the credits changed, compared between live readings only.
   The balance changed between not reported, zero and above zero.
7. A plan reading's source or fields changed. Its time is not compared.
8. A new UTC hour began, as in `history_rollups`. So each hour keeps its last live credits figure.

**What never starts a run:** a percent or a spend that rises, a positive balance that falls to
another positive one, a placeholder reset (the adapters remove those before the store sees them).
Limits are compared by slot, with models by key and then window, so a change of order is no change.
Two model entries with the same key are told apart by their order in the reply: the first keeps the
plain key, the next ones carry an occurrence number (2, 3, …). Each is judged on its own, spent
included, so they never share a fact; if the provider swaps them, a percent falls or the spent set
changes, and rule 5 or 3 starts a run.
An account that starts more than 300 runs in a UTC day logs one line, with no values.

(`History/ReadingRun.swift`: `ReadingRun.newRunReason(for:)`, `RunObservation`;
`Storage/SQLiteStore+ReadingRuns.swift`: `writeReadingRun`)

### What a run holds

One row of `reading_runs` ([storage](storage.md#tables-by-purpose)). Every field is something read,
or the blocked test of it; no field holds a duration.

| Field | Content |
|---|---|
| Tool, account, first and last reading | The reading's own account key, and the instants of the run's first and last poll. The row id orders runs, also within one second |
| Blocked, signals | The shared blocked test, and the signals beside it: `provider`, `spend_control`, `goal` |
| Limits | Each limit that came with the reading (`primary`, `secondary`, `monthly`, and each model's window under its id, else its name, with `occurrence` from the second entry with that key on), its width as reported, whether it is spent in the run, and its percent and reset at both ends of the run, either of which may be missing. The weekly's reset is the one the provider reported, where the adapter steadied it |
| Plans | Each plan reading of the run, by source, with the fields as sent and when the first and the last of them were read ([The plan on record](#the-plan-on-record)) |
| Credits (Claude) | Paying, not paying, or not reported (no credits object; always on Codex). The first and last live figure in the run, each with its own time, as exact decimal text in major units; the cap, the currency and its exponent, and whether the organization manages them, from live readings only |
| Balance (Codex) | The credit balance at both ends, as the provider sent it, with no unit |
| Monthly limit | The amount used at both ends, the cap, its currency and exponent. These two are the unit the limit was counted in, with Claude's defaults (`USD`, 2) where the reply left one out |
| Monthly units as sent (Claude) | `monthly_units_sent`: the currency and the exponent at each end, each only when both money objects sent it, with that reading's time. An end with neither is left out. Built (`v34`) |
| Saved resets (Codex) | `saved_resets`: at each end, the count of saved resets, with that reading's time; `complete` when the reply listed exactly that many available resets, each with a readable expiry or an explicit `null`; and then the earliest expiry, none meaning none expires. The first end is set only by the run's first reading, the last by every reading, and a reading with no count clears it. A change of count starts no run. From the app-server's reply when it sent a count, else the web reply's count alone, never one with the other's detail. Built (`v34`) |

- **A cached credits figure is not a reading.** A cached reading still makes credits `not paying`
  and leaves the figures, the cap and the manager as they were.
- **The table is permanent,** not in the retention job. A row holds no content.

### The weekly readings

`quota_series` holds a weekly reading only beside a running primary window. So when a poll leaves
no `quota_series` row of its own (no primary percent or reset, or another account holds that
second), it writes one row per weekly slot to `weekly_series`: a primary of seven days, and a
secondary of seven days or with no width (Claude states none). The reset is `secondaryResetsAt`, as
in `quota_series`. Same account, second and slot: the later one replaces. Every poll keeps its own
reading and time, so a week's sum, peak and last reading before the reset can be read back. The
weekly row has a savepoint of its own, apart from the run's. (`SQLiteStore.writeWeeklySeries`)
History's weekly fold reads the secondary rows beside `quota_series`
([History](history.md#the-quota-window-outcome-fold)).

### Old rows and an older build

- **An account's record starts with its first run.** No old row is copied in and there is no
  cutover setting. Every `notification_events` row a build with runs writes carries
  `beside_runs` = 1 ([notifications](notifications.md)). The old History modes showed an
  `over_quota` row only when the mark was empty, so blocks from before the update, and from an
  older build used later, showed there. The one-page History window reads no notification row:
  its stops come from the runs alone, so a block before the first run is not shown.
- **Going back to an older build** leaves the runs alone. It adds none, so the time is a gap.
- **An end of the saved resets or of the monthly units counts only when its time is the run's own**
  first or last reading. An older build extends a run by column name and leaves both columns as
  they were, so the last end it leaves behind no longer matches and is ignored; the next reading of
  this build sets it again. Text that cannot be decoded rejects the row, as for every other column.

### The reader

**Built (Part A1).** `StopReader.stops(runs:now:)` works out one account's stops from its runs, in
id order. It is pure: nothing it decides is stored. History (Part A2) and the plan check (Part B)
both read it.

**Access in a run:**

| Run | Access |
|---|---|
| Clear | Open |
| Blocked, credits paying | Open, on credits |
| Blocked, credits not paying | Closed |
| Blocked, credits not reported | As in the run before it in the same stop; closed at the start of a stop |

**A stop** is an unbroken series of blocked runs, whichever limit holds it: one uninterrupted
closure counts once. A clear run ends it, for good. Two blocked runs side by side are two stops only
when **a reopening is proven**, however long or short the time between them:

- every account limit at 100 % before has passed its reset, and is not still at 100 % in the same
  window; and
- at least one limit is at 100 % after, and each of those was below 100 % before or is in a new
  window. A limit absent before, or with no percent, proves nothing.

**Widths.** Each reading is judged by its own width, never one borrowed from the reading before
it. A secondary with no width is seven days (Claude sends none; its adapter states five hours for
the primary). A primary with no width stays unknown: it proves no new window and is no 5-hour
limit. Whether a later reading is in the same window as an earlier one has three answers:

- *The same window:* the same deadline, give or take 60 s; or, with a known width, a later window
  that starts (its reset less its width) before the old reset, less 60 s: a moved deadline.
- *A new window:* with a known width, one that starts no earlier than the old reset, give or take
  60 s. The monthly limit has no width: a later reset after the old one passed is a new window.
- *Unknown:* a missing reset, or a moved deadline with no width to judge it by. Unknown proves no
  reopening and bridges no long gap.

A block known only from a signal proves nothing either. Without proof it is one stop. A stop is a Spend control stop when any of its runs carries
the spend-control signal or the monthly limit at 100 %.

**A closing** is a stretch of closed access inside a stop. It starts only where access goes from
open to closed, or where the stop starts closed. So a first `not paying` after `not reported`
starts nothing.

- **Its cause** is the account limits at 100 % in its first reading, with their resets, and never
  changes. The row names the one with the latest reset among those read inside their own window. A
  closing whose every limit at 100 % was read after its own reset, as a poll at the boundary can
  still carry the old window's 100 %, stays a closing (access was closed) but names no limit, in
  History as in the plan check; a stop on credits whose first reading is such names none either,
  and the plan check says `A limit reached 100%`. With none at 100 % (a flag or a goal alone)
  it names the monthly limit on a Spend control stop that has one, else the primary window by its
  width; that counts as no 5-hour day. A 5-hour day is a closing with the five-hour limit in its
  cause, so one spent while another limit already kept access closed adds none.
- **Already under way** when no reading showed access open in the 10 minutes before it.
- **Its length** runs to the first reading with access. It is known when a reading showed access
  closed at most 10 minutes before that, and every longer gap inside it has one limit spent on both
  sides and proven to be in the same window. Otherwise it is unknown, and so is one that ended by a proven
  reopening nobody read. **Never the reset:** a stop at 11 pm with a reset at 4 am held nobody up
  for five hours, and Kvotar does not guess it from local activity either.
- **A clock that went back** (a run that starts before the one before it ended) makes the length of
  the closing it falls in, or ends, unknown, also when the clock catches up later. It is never proof
  of 10 minutes or less.
- **What shows it closed:** a blocked reading with credits not paying. Where no reading of the
  closing reported credits, any blocked reading will do if a clear one ends it, and none if paying
  does.
- **Still closed:** the last run is in it, such a reading is at most 10 minutes old, and the resets
  of the limits spent **in the last reading**, not those of its cause, have not all passed. With no
  limit spent in the last reading (a flag or a goal alone), the signal in that reading holds it, so
  it is still closed while such a reading is at most 10 minutes old. An age is never negative: a
  reading later than now (the clock was corrected back) is not fresh, and neither is evidence read
  before a clock that went back between it and the last reading.

**Credits paying is not a closing.** On Claude, Over quota with usage credits paying means the limit
is spent and work goes on, paid for. The stop is in the record; with no closing it reads
`limit spent · continued on usage credits` and is not counted as a time the developer was stopped.
Credits can stop paying, and start again, inside one stop, so the state alone does not show it:
from the first reading where they stop (their own monthly limit is reached, or they are switched
off) access is closed, and a closing starts, on the day access closed. If they pay again, access is
open again.

**Counting** (built, Part A2). A period holds each closing that starts in it. A stop with one or more of
them counts once. Each closing marks its own day, and its length belongs to that day. Any slice (a
period, a day, a week) cuts the closings first and then counts stops, and a
stop with no closing in the slice shows there only if it never closed and began there.
(`HistoryReport.LimitBlock.sliced(from:until:)`, `HistoryReportReader.recordedBlocks`; tests
`HistoryStopRecordTests`)

(`History/StopReader.swift`: `StopReader`; tests `StopReaderTests`)

### The list of stops in the Plan check window

The window lists the account's stops under `Why this conclusion?`, newest first: the date, the limit
(`Monthly` only where the account has a monthly limit; a Spend control stop without one names the
window it was counted against, [state](state.md#blocks-are-episodes)), the time, and how long the tool was closed, where that is
known. A stop that continued on usage credits is listed and marked as such. A row asks nothing.

### What changes in History

**Built (Part A2)** for the old Hard blocks mode. The one-page History window that replaced it
reads the record the same way and shows it as its `Unavailable` row
([History window](history.md#the-limits-table)); the bullets below say what A2 changed.

- **How History reads the record.** For each account the owner rule names, its runs in id order from
  the nearest clear run (by id) before the first run that can overlap the period (the lowest id
  ending at or after its start), so a stop that began earlier is read whole; ids, not times, find
  the edge, because a clock correction can write an earlier time after a later one. With no clear
  run before it, from the account's first run. `StopReader` works out the
  stops; History only cuts them to the period. The read also
  carries the time of the account's first run that can be read, where its record begins.
  (`SQLiteStore.stopRecordRuns`, `firstRunAt`; `HistoryReportReader.recordedBlocks`)

- **Hard blocks reads the stop record,** so it lists Spend control stops, no longer depends on a
  notification switch, and its coverage note loses the sentence about **Notify me ▸ Over
  quota**. A Spend control row reads `Monthly` where the account has a
  monthly limit, and the window's width otherwise.
- **The block rows, the count of blocks and the blocked days change source together.** One read
  feeds all three today. A stop that continued on credits is a row marked as such, and is in
  neither the count nor the blocked days until credits stop paying.
- **Nothing else in History changed** but the past readings in Explore quota
  ([What it feeds](#what-it-feeds)). It asks nothing, and it gets no new
  mode. Reason (maintainer, 2026-12-12): the plan check is a place for a decision, not a look
  back, and it is kept apart from the History window.
- **Blocks from before the record began** were read from notification rows without the
  `beside_runs` mark ([Old rows and an older build](#old-rows-and-an-older-build)) until the
  one-page History window, which reads the stop record only.
- **History shows the stops of the account it shows,** by the owner rule its other quota rows
  follow ([storage](storage.md#accounts)). Another account's stops are never listed or counted.

### What stays on the Mac

The stop record and the answer to the question about work are stored only in the local database, and
Kvotar sends them nowhere by itself. They leave the Mac in two ways, both by the developer's own hand:

- **A request they copy** holds the readings shown in it, and their answer only where they ticked it.
- **The extended diagnostics file** is an unredacted copy of the whole database, so it holds both.
  Its consent window says so in plain words ([diagnostics](diagnostics.md)). The default file holds
  neither.

## Usage credits spent are kept

**Built (Part A1), in the runs.** A new UTC hour starts a run, and each run keeps its first and last
live credits figure with its time, so the last figure of each account's hour is kept permanently,
with its currency and cap ([What a run holds](#what-a-run-holds)). It is the provider's own running
figure for the month, not a sum Kvotar makes.

- **Kept from v32 on, never before.** Earlier builds stored whether credits were on, not the
  amount. Spend before an account's first v32 run is unknown, and the month of the upgrade is
  partial.
- **A month's spend is the last `credits_last` before the month ends.** The month as a UTC month is
  unverified for self-serve credits; Part B must not use it as a confirmed provider month. A month
  Kvotar did not watch to its end is partial and is labelled so. A month before the keeping began is
  unknown and shown as `—`, never as zero.
- **A cached figure is not kept as a reading.** Where the adapter filled the figure from its cache
  ([Claude account](claude-account.md)), the run keeps nothing new.

## Past limit readings

**Built (Part B1): both imports, their table, and what History shows of them.** The plan check's
early look under What it feeds is Part B's. The rules each import follows are under
[How an import runs](#how-an-import-runs).

### What is imported from Codex

- **Source.** Codex writes its limits on the token lines of its session logs: percent used,
  reset time and window width for the main window and, where present, the second one, and the
  plan. Kvotar already reads those lines for token counts
  ([local usage](local-usage.md#codex)); the import reads these fields too.
- **Once, at most 90 days back, and only for the time before Kvotar was watching.** The import
  runs once per install, after the launch backfill, behind a setting. It keeps readings older
  than their account's first poll-side record and newer than 90 days before the import. Where
  Kvotar was watching that account, its own readings stand and nothing is imported. Readings
  with no account are measured against the tool's first poll-side record.
- **An existing install runs it too,** at the first launch of the build that has it. An install
  that has watched an account for 90 days or more imports nothing for it. A stretch inside the
  watched time when Kvotar was not running is not filled.
- **Stored apart.** Past readings go to their own permanent table and never into the tables that
  hold what Kvotar polled. Each row keeps the time on the line, the two windows as read, the
  plan, and the account its session belongs to
  ([local usage](local-usage.md#sessions-by-account)). Reason: History keeps two kinds of evidence
  with different reach apart ([History window](history.md#whose-history-it-is)); a third kind gets
  the same treatment.
- **No content is read.** The fields are numbers, a plan name and an account identifier. The
  rules on what is never decoded or stored are unchanged
  ([local usage](local-usage.md#what-is-never-decoded-or-stored)).
- **A window that has not started keeps no reset,** by the rule live Codex readings follow
  ([Codex account](codex-account.md#the-placeholder-reset)), measured from the line's own time:
  its used percent and width are kept, and it enters no window.
- **A percent above 100 is kept as read.** It counts as a run-out; only the drawing stops at
  100.
- **A model's own limit is kept apart from the account's,** by the limit's name on the line,
  also when both have the same width.
- **A window missing from a line is missing, not zero,** and a line whose session has no owner
  is kept with no account and enters no plan check.
- **Compressed logs are read like plain ones.** A log and its compressed copy are one file, and
  a line replayed into a forked session is one reading.

### What it feeds

- **History counts past readings for the time before watching began** (built for the old Explore
  quota mode; the one-page window counts them as earlier readings,
  [History](history.md#one-record-many-dates)), so a new install shows earlier windows, and they
  join Kvotar's own older readings in the plan check's
  [early look](#the-first-weeks-and-thin-records). A past reading joins one of Kvotar's own
  windows only where the fold would have joined it, and the rest are folded into past windows of
  their own. Joining can raise that window's peak and give it a hit: a week Kvotar saw at 62 %
  reads 100 % where a past reading in it did (`HistoryLimitWindowsTests.testAnEarlierHitAndAnEarlierQuietWeekAreTwoFinishedWeeks`).
  It never adds a stop. The old Explore quota mode marked a window
  from Codex's logs `From Codex's own records`; the one-page window has no window detail to mark.
- **Past readings come only from hours the developer was working,** or had the desktop app open.
  An idle stretch has none. A
  window is drawn from what was read and is marked partly seen by the fold's existing rule; no
  reading is invented between two sessions.
- **A past run-out is shown, not recorded as a stop.** A past window that reached 100 % is a
  high reading in History and a run-out in the plan check's early look. It gets no row in the stop record,
  because Kvotar was not there.

### What is imported from the Claude desktop app

- **Source.** Where the Claude desktop app is installed and has been used, it keeps a file of its
  own limit readings: an instant, the organization the reading belongs to, and the percent used
  of the five-hour and the weekly limit. It keeps about a month of them, a reading every quarter
  of an hour while the app is open. Claude Code's session logs carry no percent used, no reset
  and no plan, so nothing is imported from them.
- **The same rules as for Codex:** once per install, also on an existing one, at most 90 days
  back, only for the time before Kvotar was watching, into the past-readings table with the
  source named, and nothing but numbers and the organization identifier read.
- **Only readings of the live, proven Claude account are kept.** The import waits for a launch
  in which a Claude reading proved its owner
  ([Claude account](claude-account.md#whose-reading-it-is)). A reading is kept when its
  organization is that account's, compared in memory, and is stored under that account's key;
  any other reading is dropped. No raw identifier is stored
  ([storage](storage.md#accounts)). Reason: an account's key is a digest of the login and the
  organization together, so a stored key cannot be matched to the file's organization alone.
- **That the readings are this login's is an assumption.** The file names the organization only, and
  another login of the same organization may have made them. They feed the chart and the early
  sign and nothing else.
- **The file gives no reset time and no plan.** Its readings are placed in no window: they are
  kept with no reset and no plan, and show as points.
- **Marked wherever its detail shows:** `From the Claude desktop app's records`.
- **Without the file,** wherever Claude's limit history starts later than its token history, the
  surface says: `Claude limit history starts <date>, when Kvotar began watching. Claude Code
  keeps no past limit readings.`

### How an import runs

- **One transaction per source.** Each source's checked readings are collected in memory, then
  its rows and its done mark (`past_limits_done_<tool>`) are written in one transaction, so there
  is never a half import and a retry starts clean. A crash, a quit, a cancel, a failed lookup
  or a failed write writes nothing and is not an attempt; the next launch tries again. A cancel
  is checked as the write begins, every thousand readings and rows, around the sort and again
  just before it commits, so a quit that arrives while the write waits for the database or works
  through a large import still writes nothing. On quit the cancel is set before the quit's own
  event is queued, and the quit waits two seconds for it. The sort of the kept readings cannot be
  interrupted: a quit that lands just before a very large sort (about 200,000 readings in a Debug
  build) can return before its event is written, and the import still writes nothing.
- **One range for every try.** Before the first try its start is stored
  (`past_limits_started_<tool>`); every retry imports after *start − 90 days*, up to *start*. If
  it cannot be read or stored, nothing runs.
- **Whose reading it is.** A Codex reading belongs to the stored owner of its session, else to
  the account its first line names, else to none. A Claude reading is the live account's, and
  the write checks that the live Claude account is still that one; if it changed, nothing is
  written.
- **The cutoff.** A reading is kept if it is older than its account's first own record; with no
  account, the tool's first; with no own record yet, everything up to the start. The exact
  records are `known_accounts.first_seen_at`, the `polled_at` of `quota_series`,
  `weekly_series` and `poll_snapshots`, and `reading_runs.first_at`; the earliest wins. An
  account's hourly row counts, by its hour, only when that hour is earlier than the hour of every
  exact record of that account, whose exact records are permanent: a first poll at 10:47 keeps a
  reading from 10:15. That can lose part of one hour, never import watched time.
- **Rows from before accounts were tracked** are resolved on their own, because their only exact
  record can be a snapshot that the cleanup later folds into an hour: their earliest exact record,
  or their earliest hour, taken at its one poll's time when it holds one poll and from its start
  when it holds more (the earlier poll's time is then unknown, so the hour is left out whole).
  That cutoff is also the adopting account's, and the tool's cutoff is the earliest of every
  account's and this one.
- **Repeats.** Two readings are the same only if every column is equal; repeats collapse after
  each has its final account, so the same sample in two accounts stays two. Rows are written in
  the order time, reset, percent, then the rest, so file order never matters.
- **Codex: when.** The last step of the launch backfill's task. A file is skipped only when its
  session has a stored owner and was already watched at the lower end; every other file changed
  after the lower end is read, plain or compressed, whatever its first line says. Only a fork
  whose first line has no usable time skips a file. In a fork, a line up to 2 s after the fork's
  time, or any time before it, is inherited and skipped, as in token counting; a line with no
  readable time is skipped.
- **Codex: what is read.** Only a line whose bytes contain `"rate_limits"` is decoded, and it is
  used only when it is a token line. `limit_id` exactly `codex` is the account's limit; another
  well-formed id is a model's own; a missing or malformed id drops the line's limits, so it can
  never become an account reading. The two are counted apart in the log (`limits_without_id`
  for a missing or null id, `limits_with_bad_id` for any other). The plan, the id and the name are kept as read after a check
  of their shape (1–64 characters of `A–Z a–z 0–9 . _ -`, a name may also have spaces); a bad
  plan or name becomes nothing. A percent must be finite and 0 or more, with no upper cap; a width
  is 1 minute to 366 days and a reset is in the years 2020 to 2100, else unknown.
- **Codex: a file that cannot be read.** The import's own transaction counts one attempt for
  that session (`past_limits_unreadable_codex`) when the sweep otherwise completed, and writes
  nothing else; the count is saved only with that outcome, so a refused or cancelled write leaves
  it as it was. When every unreadable file has three attempts they are left out and the import
  finishes, and the count is cleared with an audit row, as other settings are. A
  folder that cannot be listed is tried again at every launch. A damaged archive or a file that
  is gone is permanent: what was read counts.
- **Claude: when.** After a Claude poll whose reading has an identified owner and was written,
  by either write path, once per launch until done. The organization is compared as a UUID inside
  the account adapter, and the readings leave it without the organization.
- **Claude: done or not.** Read to the end, also when nothing in it is kept, or no file at all,
  finishes the import: a file that appears later only covers time Kvotar was watching. A file
  that cannot be read, changes while it is read (also when it is replaced in one step or
  removed before the read ends), is not JSON or has an unknown version, an owner change, a cancel
  or a failed write does not; the next launch tries again.
- **Logs** carry counts, durations to the millisecond and a fixed error kind, never file, parser
  or SQL error text. A failed write of the import logs its kind at ERROR from the store.

## The plan check

Built (Part B, step 2): the rules below in Core, from the plan on record to the conclusion, the one
action and the request as cases and numbers, what the developer said kept with how it ended, and
the reader. Built (step 3): the window, every word in it, the question, `Not now` (removed
2026-12-22), who pays, the comparison, the price, the request and its amount. Built (step 4): the `Plan check ›` link beside
History and the [popover line](#the-popover-line). A Debug build can also open the window on
synthetic states through the `KVOTAR_PLAN_CHECK_FIXTURE` diagnostics switch
([Code and tests](#code-and-tests)).

### Where it lives

A window of its own, titled **`Plan Check`**, 640 × 740 points (660 until 2026-12-22, superseded by [Plan Check v2](plan-check-v2.md), “Where the window opens”), at least 460 × 420. One tool at a
time, for the account the popover shows: it offers the same tools as the popover's tabs, and with
two a `Claude | Codex` switch (spoken `Tool`) picks the panel; with one there is no switch. A tool
offered before its first reading says `No readings of Codex yet.`, and the window stays on it when
the reading comes. There is no menu item for it. It follows the History window's rules for a window that opens and lives
([History window](history.md#opening-and-living)) and shares none of its modes or layout, except
where it opens: not centred and then at its remembered frame, but where the click was, keeping
only its size ([Plan Check v2](plan-check-v2.md), "Where the window opens").

It opens from a `Plan check ›` link beside the popover's History footer, and from the
[popover line](#the-popover-line). It never opens by itself, sends no notification and puts no
sign in the menu bar.

### What the window shows

In this order:

1. The tool, the plan, the account, and [who pays](#who-pays-and-who-can-act).
2. While new requests are blocked, the block and its scheduled reset.
3. **One conclusion** as the heading, with one or two sentences of evidence under it.
4. A small chart, only where it makes the evidence easier to see.
5. **One suggestion** with one button, where the rules below give one. (`Hide this suggestion` was
   removed on 2026-12-22: [Plan Check v2](plan-check-v2.md), ruling 33 e.)
6. `Why this conclusion?`, closed: the rule that was applied, the dated readings, the resets and
   the coverage.
7. [The question about work](#the-question-about-work), closed.

As built:

- **Every word comes from `PlanCheckDisplay`,** from one `PlanCheckResult`: the heading, its
  sentences, the chart, `Why this conclusion?` and the request read the same evidence once, so
  their counts cannot disagree. At most two sentences sit under the heading; what does not fit goes
  to the top of `Why this conclusion?`. A clause whose input is missing is dropped. Floors round
  down. Codex says `credits` where Claude says `usage credits`.
- **The block box** (`New requests are blocked.` and the scheduled reset of the limit that holds
  the block longest, or `The reset is not known.`) shows outside rule 6. A limit read after its
  own reset holds nothing there: it is never named, nor its reset given, in the box or the
  request, though access stays shown closed until a newer reading. While it shows there is one
  sentence under the heading and no line under the suggestion.
- **The chart** is drawn for rules 3, 4 and 5 only: rule 4 marks each of 30 local days with a
  counted closing; rules 3 and 5 draw one bar for each of the last four weeks at the highest usable
  reading inside the week, never a sum or a bound. A week with no reading says `No readings` and
  has no bar. `Ran out`, `Saved reset used` and `Partly covered` are written, not only coloured.
- **The list of stops** under `Why this conclusion?` reads as in History, newest first, ten at a
  time. A block the rules leave out says why after its value: `earlier plan`, `plan unclear` (an
  hour whose answers named two plans) or `plan changing` (a change not yet settled).
- **States with little to show:** `Reading local records…`; `No readings of Codex yet.`, also for
  an account with no run yet (one restored from before the update, until its first poll is
  written: older readings alone make no conclusion); a failed
  read keeps the last panel with `Couldn’t update just now. This is from 3:12 pm.` until its own
  time to look again passes, and is then history only (no block box, no suggestion, no copy); rule
  6 is never kept. With nothing to keep: `Kvotar couldn’t read its own records just now.` and `Try
  again`. An account the provider did not name shows `Account not identified`, and its readings
  are unticked in a request.
- **A choice that fails** says `Couldn’t save that. Nothing changed.`; one saved whose read failed
  says `Saved, but this page couldn’t update.`, until a read confirms the save. A choice is
  written to the account it was clicked for, even after a switch; only a failed write stops it.
  When the last save waiting is refused and an earlier one left the facts unconfirmed, they are
  read again, and so are the facts of an account switched away from and back to while its save
  was written.

### Four kinds of sentence

| Kind | Example | Used |
|---|---|---|
| Fact | `The 5-hour limit ran out on four days.` | Always from a reading |
| Conclusion | `Your 5-hour limit keeps running out.` | About the limit and the past, by a rule the window shows |
| Suggestion | `Consider usage credits instead of upgrading.` | The next step for the limit that caused the conclusion |
| Promise | `You would save $100.` `The larger plan would have been enough.` | **Never** |

A conclusion is about the limit, never about the person's work: `keeps running out`, not `keeps
stopping you`.

### The plan on record

- **The provider's plan fields are kept as read, with every reading (built, Part A1).** Each run
  keeps every plan reading of its polls, one per source (`claude_profile`, `claude_credential`,
  `codex_account`, `codex_rate_limits`, `codex_web`): the plan word, the tier and seat fields
  where the provider sends them, and when the provider's answer was read, first and last
  ([Claude account](claude-account.md), [Codex account](codex-account.md)). Each answer is dated
  when it came back, not when it was asked for or when the reading was put together: Codex's two
  app-server replies keep a time each, and the web reply its own. Claude's credential is dated when
  it was read, also when it is read again after a refused usage call. A Claude profile reused from
  memory keeps the time its answer came back. Never an organization's name or id, never the token. A value over
  1,000 characters is left out and named; nothing is cut. The limits that came with the same reading
  are beside it in the run. The hourly quota summary still keeps one reduced plan word.
- **The plan is identified from all its fields together.** A tier string alone is not enough: an
  individual plan and a company seat can carry the same one.
- **The tier is unknown whenever the kept fields fit more than one row of the plan table,** or
  hold a value the table has never seen. So is an hour in which two sources named different plans:
  both names are kept, and neither is chosen.
- **One hour's answers are read together.** The rows they name must share one row. A flag the
  provider sends as false rules out every row named by it being true, so a profile that says
  neither Pro nor Max beside a credential that says Pro makes the hour disputed.
- **A word no row knows, read in an hour whose other answers name rows, stands for those rows**
  wherever it appears, unless two hours tie it to different rows. Otherwise it never displaces a
  plan the table identifies, nor cancels a change to one.
- **The plan is its rows and its name.** Two names in one row of the table (`business` and
  `enterprise` in the workspace row) are two plans: one after the other is a change, and both in
  one hour dispute it. A word no row knows is not a name here.
- **While the latest answers are disputed and name another plan,** as in the minutes after an
  upgrade, or rule out every row of the settled plan, as a profile saying neither Pro nor Max
  does beside a Pro credential, no plan is compared and none is said to fit. The count does not restart on that alone:
  a clean answer for the settled plan ends it, and one for the other plan opens the usual change.
- **An unknown tier names every plan it can be,** as the window's title `Claude · Team Standard or
  Team Premium` while the popover says `Team`, with no list price and no price difference for it. The conclusion does not depend on the tier and still shows. A price the
  developer enters does not settle the tier.
- **A plan observation dates what was read, not a contract.** The date a plan word first
  appeared is not shown as the day a subscription began.
- **A limit missing from one reading is not a change of plan.** The set of limits an account has
  changes only when a limit is gone from, or new in, every reading for 24 hours (a starting
  value). Until then the change is open: readings from its first are left out, and there is no
  suggestion; the current block is still shown. A model's limit, gone from or new in every reading
  the account sent, is open for that model alone: nothing is suggested about it, and no
  conclusion says the plan fits. The existing plan-change rule only recognises two names trading places
  ([History window](history.md#account-changes)), so this one is new.
- **What ends the evidence:** any plan field (the name, the tier or the seat) that changed and held
  for the same 24 hours, or a settled change in which limits the account has. Counting then starts
  again, at the first answer that held the change; an answer to the question given before the
  answer that confirmed it ends. The answer is saved with the changes already confirmed, and only
  a change it did not know of, confirmed after it, ends it: a later reading that moves a
  confirmation's time, or an old gap the 93 days now start inside, cannot; a limit change is confirmed at the first
  reading of its run that is a day on, where the run starts that late. A model's own limit that is
  new or gone restarts that model's own weeks and run-outs only: every other test (resets, coverage,
  room on the other limits, a smaller plan) still reads all its readings on the plan. Until a change
  settles, there is no suggestion and no conclusion that the plan fits.
- **What does not end it:** a new amount on the same monthly limit, an unknown price tier under an
  unchanged plan name, or two sources trading names. Hours in which the sources disagree are left
  out, and the time around them still counts.

### What is counted

- **The last 30 days for stops and the 5-hour limit, the last four weeks for weekly limits, two
  calendar months in a row for a monthly limit, and eight weeks for room to spare.** Only time on
  the current plan, with its current limits, counts ([The plan on record](#the-plan-on-record)).
- **One account only,** the one the panel shows.
- **Evidence is counted in weeks or days, never in events.** Two full meters in one week are one
  week.
- **Claude weeks are the provider's fixed weeks. Codex weeks are plain 7-day stretches counted
  back from the moment shown,** because a Codex week can start or end early. A Claude week still
  open takes a place among the four only once it has itself run out, been rescued or got tight.
- **Each limit and week has one mark, the first that fits:**
  1. *Ran out*: one reading at 100 %.
  2. *Rescued*: a saved reset that qualifies ([below](#resets-before-the-deadline)).
  3. *Tight*: 90 % used with more than a day to go, a reset at 90 % or more with more than a day
     to go, or a sum above 100 %. A reset is dated, and said to have had a day to go, only when
     the readings on both sides of it fall on one day and both show the day; otherwise the earlier
     reading's sentence is used, and `Why` marks the reset's date `first seen`.
  4. None of these.
- **Weekly use is summed across resets.** The sum adds the rises between consecutive readings
  inside the week, and after a reset the first reading from zero only where the refill is
  proven ([Plan Check v2](plan-check-v2.md#build-one-evidence-record)). Use from before the week began
  is not carried in, and a rise across a gap that crosses the boundary is left out, so the sum is
  a floor. The sum alone proves a tight week, never a run-out. A weekly reading the provider
  withdrew (0 % with no reset time while the window is still open) is left out of the sum
  ([Plan Check v2](plan-check-v2.md#build-one-evidence-record)).
- **Reaching a limit and losing access are two things.** A stop that continued on usage credits is
  a run-out of its limit and not a stop ([above](#the-reader)).
- **What a reading proves is one-sided.** One reading at 100 % proves the limit ran out. A low
  reading before a gap proves nothing about how high it went.
- **Two bounds.** A claim that use was high rests on readings that are still usable (their reset
  not passed): the low bound. A claim that use stayed low takes, for every run that touches the
  time, its last percent: the high bound, which counts a run or a step that crosses a week's edge
  whole, except a reset into a window that began at the week's end: a Claude week ends at its
  reset, so that use is the next week's. The high bound only withholds a claim and is never shown
  as use.
- **Possible marks.** A run that began with over a day to go and ended at 90 % or more is possibly
  tight; an early reset that passes the rescue test only on the high figures, or whose saved reset
  can be neither proven nor ruled out, is possibly rescued. They block room to spare, `This plan
  fits` (both kinds), and `held`; they never make a pattern.
- **A fall of 5 points or more is a reset, a smaller one a correction.** Reason: a reset goes to
  zero, so a drop of a few points within minutes is the provider correcting itself. After a
  correction the weekly sum waits until the old figure is passed.
- **One event marks one week,** the one where it began. A full meter stays one event until a reset,
  or a reading below 100 % that is not a correction, so 100, 99, 100 is one run-out. A reading
  unchanged after a correction is still the corrected one, so 100, 99, 99, 100 is one too, also
  when a week's edge falls between the two 99s. A window proven tight is one event: its later runs
  at 90 % are no possible mark in the next week.
- **The newest Codex week ends one second after the moment shown,** so a reading taken at that
  second counts once. A Claude week ends at its reset; a poll at that second is the next week's.
- **The weeks that held, and the weeks rule 4 calls watched, are chosen as the conclusion chooses
  them:** a Claude week still open takes a place once marked, and a possible mark in it withholds a
  claim even when it takes none. Each must be seven full days on the counted plan.
- **Older readings enter no peak, sum, mark, rescue, coverage or eligibility,**
  also in a week that spans the day Kvotar was installed. Imported past readings, and Kvotar's own
  readings from before the account's first run, join one timeline with the new points and are
  classified claim by claim ([Plan Check v2](plan-check-v2.md#build-one-evidence-record)); today
  they give the [early look](#the-first-weeks-and-thin-records) and dated facts only.
- **Kvotar's own notifications are not evidence.** Whether one fired depends on switches, caps
  and pace rules ([notifications](notifications.md)).

### What counts as watched

- **A week is watched for a weekly limit,** the account's or a model's, when the last reading
  before each of its resets, and before the end of the week, is at most 12 hours before it. Before
  a reset it must be a reading of the window that ends there: one taken at the deadline belongs to
  the next window. A reset on the week's start is the week before's end, and counts there only. The 12 hours are the plan check's alone; History's fold keeps its own tolerance
  ([History window](history.md#the-quota-window-outcome-fold)). A gap in the middle does no harm,
  because the percent only rises until a reset. The price: use on another device in the last 12
  hours before a reset can be unseen.
- **A week is watched for the 5-hour limit** when, across every gap long enough to hide a window,
  the weekly percent did not rise and the weekly limit was not reset. With no weekly limit to
  check against, such a gap leaves the week unwatched.
- **The fold's own mark is not enough.** It calls one window complete; it does not say that every
  limit was seen through seven days.
- **A watched week is seven full days** after Kvotar's first own reading of the account.
- **A week not watched still counts for what it reached,** and never for staying low.
- **The coverage is named** under `Why this conclusion?`: the weeks watched, partly watched and
  not watched.

### Resets before the deadline

A limit can go back to 0 % early: the provider resets everybody, or the developer uses a *saved
reset*, one the provider gave them to spend when they choose.

- **Early means more than 60 seconds before the old deadline,** the tolerance resets share. A
  real reset in the last minute is read as the window ending on time.
- **A fall of the used percent is a reset also when the deadline stays the same.** Some resets move
  the deadline and some do not.
- **`A saved reset was used` needs four things:** the count of saved resets read in the last
  reading before the reset and the first one after it, no gap between the two, a drop of the
  count, and no saved reset expiring in between. Where several limits went back together, it also
  needs the provider to state that one saved reset renews all of them. Otherwise the sentence is
  `the weekly limit was reset`, and nobody is named.
- **A week rescued by a saved reset counts like a week that ran out,** when the reset was used at
  90 % or more, or when the use before it plus the use from it to the original deadline passes
  100 %. Reason (maintainer, 2026-12-14): the allowance was spent; only the saved reset kept it
  open. Several in one week are still one week.
- **Any other reset** is a plain fact. It can still leave a tight week.
- **The saved-reset count is read from bodies Kvotar already receives.** No new call is made.
  Built: the count and what the list proves are kept at both ends of each run
  ([What a run holds](#what-a-run-holds)). Nothing logs a count, and no line says a saved reset was
  used.
- **Saved resets of the 5-hour limit are not counted** in this work.

### The conclusion

The first rule that matches gives the conclusion. Each rule counts only its own limit.

| # | When | Conclusion |
|---|---|---|
| 1 | The tool is blocked, or was in the last 7 days, and the [evidence below](#stopped-with-credits-left) shows credits left | `<Tool> stopped with credits left.` No cause is named |
| 2 | A monthly limit was reached in two calendar months in a row, the later one this month or last, and does not rise on a schedule | `Your monthly limit keeps running out.` Where the developer said it is shared: `The monthly limit keeps running out.` |
| 3 | The weekly limit ran out or was rescued in 2 or more of the last 4 weeks | `Your weekly limit keeps running out.` With fewer than two real run-outs: `Your weekly limit keeps getting tight.` |
| 4 | The 5-hour limit closed access on 3 or more different days in 30 | `Your 5-hour limit keeps running out.` |
| 5 | One model's own weekly limit ran out in 2 or more of the last 4 weeks | `Your <Model> weekly limit keeps running out.` |
| 6 | Blocked now, and the next scheduled reset is more than a day away or not known | `<The limit> is blocking new requests.` Held by a credit limit, or by no named limit: `New requests are blocked.` |
| 7 | The developer answered `A few times` or `Often` | `This plan is tight for you.` |
| 8 | Fewer than two watched weeks | `It’s too early to judge your plan.` Where Kvotar has run for two weeks or more: `There are too few readings to judge your plan.` Where older readings show the weekly limit at 100 % in 2 or more of the last 4 weeks: `Early look: your weekly limit may run out often.` ([below](#the-first-weeks-and-thin-records)) |
| 9 | A monthly limit was reached in two months in a row but rises on a schedule | `Your monthly limit rises on a schedule.` |
| 10 | Exactly one stop, finished, an hour or longer or of unknown length | `One long interruption in the last 30 days.` or `One interruption of unknown length.` |
| 11 | [Room to spare](#room-to-spare) | `You have room to spare on this plan.` On a company seat: `You have a lot of room on this seat.` With no smaller plan: `This plan fits.` |
| 12 | One model's limit ran out in one week; no stop, no block now, no weekly run-out or rescue | `<Model> reached its weekly limit once.` For several times in that week: `<Model> reached its weekly limit in one week.` |
| 13 | Tight weeks only; no stop, block, run-out or rescue | `This plan fits, although one week got tight.` or `… two weeks got tight.` |
| 13a | As 13, with three or four tight weeks | `Your weekly limit often gets tight.`, with the count under it. No suggestion |
| 14 | One weekly run-out or rescued week; no stop and no block now | `Your weekly limit ran out once.`, `Your weekly limit nearly ran out once.` or, for a reset used below 90 %, `A saved reset gave you extra room one week.` |
| 15 | At most one stop, finished and shorter than an hour; no block now, no limit of any kind reached without a stop, no rescue, no tight week | `This plan fits.` |
| 16 | Everything else | `No recurring pattern yet.`, with what was seen named under it |

- **Rules 1 to 6 report what was recorded, and no answer changes them.** Rule 7 can take the place
  of the headings below it, `This plan fits` included. The recorded facts then stay as the
  evidence under it.
- **Rule 14 needs a proven run-out, not a reset.** A weekly limit seen at 100 % with work going on
  by credits gives `ran out once`. A weekly run-out that closed access is a stop, and rule 10 or
  16 names it. The run-out is matched to its own stop before any filter by period, plan or hour:
  a closing that began before the 30 days, or in an hour left out, is still a closing for its
  week, and only a stop that went on with credits throughout, which takes a reading that showed
  them, says work went on with credits. That match is made once, for each run-out, and every
  sentence reads it, so what is said of a week does not change when its stop leaves the 30 days.
  `Work went on with credits.` for several weeks together needs every run-out in them to have.
- **A limit that went on by credits and a monthly limit reached once** have no rule of their own
  and fall to rule 16, which names them.
- **`Your weekly allowance held` needs the four weeks watched, with no weekly run-out or rescue.**
  Where one of the four weeks ran out, the sentence is `Your weekly limit also ran out once.`
  Otherwise it is left out. A request follows the same check.
- **`Your other limits still had room` needs a reading of each, below 100 %, at each of the
  times counted.** A missing reading is not room. The evidence and the suggestion use the same
  check.

#### Stopped with credits left

All of these, in one fresh reading: the provider reports the tool as blocked, every limit the
account has on record is in it, none at 100 %, and a monthly meter below its limit or a credit
balance above zero is present. The reading must count on the current plan. Kvotar keeps its time
and which of the two it was, for the request. A block known
only from Codex's goal database does not qualify: that row carries no time. Room on one limit
is not enough either, because another may be spent. Where the evidence is incomplete the stop is
recorded as today, its cause is `unknown`, and the later rules apply.

#### Room to spare

Eight weeks in a row, each watched for **every** limit the account reports: 5-hour, weekly and each
model's own. The highest reading of each, and the weekly sum, stay under 25 %. No stop, run-out,
rescue, tight week or usage credits spent. A limit that appears in some readings and has no
watched peak blocks the rule.

With the answer `Once`, on a plan the developer pays, the heading is `You had room to spare, but
limits affected your work once.`, with no suggestion. A company seat keeps its own heading.

#### A limit that rises on a schedule

Two or more rises seen, by the same amount and the same number of days apart, give or take a day.
One rise is an adjustment, not a schedule.

#### How long a tool was closed

It runs from the first reading in which access was closed to the next fresh reading with access,
as an approximate duration (`about 4 h in total`). Time paid for by credits is not in it, and a
stop that starts after credits stop paying belongs to the day access closed. The word is `closed`
or `unavailable`, never `lost`. A stop still running has no length. A stop whose end falls in a
stretch without fresh readings has an unknown length. A limit with no reset says so.

### The first weeks, and thin records

- **Rules 1 to 7 can match from the first day,** because each rests on something Kvotar saw itself
  or the developer said. Two partly watched weeks can each prove a run-out, so rule 3 is among
  them.
- **Rules 9 to 16 wait for two watched weeks.** Until then rule 8 applies, also to a long-running
  install with too few readings.
- **Rule 8 dates Kvotar's checking, never the readings:** `Kvotar started checking coverage on
  Dec 16.`, the account's first run's day. Older readings may go back further.
- **Older readings may give an early look** under rule 8. Built (Part B, step 5):
  `PlanCheck/EarlyLook.swift`. One principle: when anything about the owner or the plan is unclear,
  there is no early look and rule 8's own text stays.

  | State | Heading | Sentences |
  |---|---|---|
  | 2 or more of the last 4 weeks at 100 % | `Early look: your weekly limit may run out often.` | `It reached 100% in 3 of the last 4 weeks.` `This is based on older readings, so it may change.` |
  | The same, with the block box above | The same heading | `It reached 100% in 3 of the last 4 weeks, going by older readings.` |
  | One such week, none, or anything unclear | Rule 8's | Rule 8's. The older readings are not mentioned |

  The number is the count, 2 to 4. An early look has no chart, suggestion, request, price or
  popover line, and never says the person was blocked. The question about work stays.
  `Why this conclusion?` shows, in this order: the rule `An early look needs a weekly limit at
  100% in 2 or more of the last 4 weeks.`; `To say this plan fits, Kvotar needs two weeks that pass
  the coverage check.` and `Kvotar started checking coverage on Dec 16.` in place of rule 8's two
  sentences; one row for each week counted, newest first, dated by its run-out (`Dec 12 · Weekly`,
  `100% used · older reading`, or `100% used` where only a new reading shows it); `Older readings
  can’t show whether you were blocked, and don’t show every plan change.`; at most one line on
  where the older readings of the counted weeks come from, joining what applies (`Some readings are
  from before this version of Kvotar, some from Codex’s own records on this Mac.`; the Claude
  desktop app's `matched by organization only`); and, only where rows with no account were
  counted, `Some are from before Kvotar told accounts apart. They are counted as this account’s.`
  Nothing else: no stops, coverage totals or week lines, how a week passes, the 5-hour gap, what a
  Codex week is, or the plan prices. The new readings' own counts are left out, so a run-out
  already full when Kvotar was updated is not named in a second week.
- **The early look's count.** First a clean current reading: the latest run has the account's
  weekly limit, its hour is not disputed, the plan is identified and no change is open or
  contested, and the account is identified. Older readings are the account's own weekly limit,
  taken before its first run, as far back as the store reads them (13 weeks): from `quota_series` the primary if 7 days
  wide, else the secondary if 7 days wide (a Claude secondary with no width is the weekly limit; a
  Codex one is left out), and from `past_limit_readings` the account's own 7-day limit. A reading
  taken after its own window's known reset is dropped first; one with no reset is kept. The older
  readings and the new points, in time order, give run-outs by `LimitWeeks.Series.runOuts`; two
  whose known resets are within 60 seconds are one. A run-out belongs to the week of the normal
  rules in which it began. The four weeks are the latest four completed ones; an open week takes no
  place. A week counts where a new reading shows its run-out, or an older reading of the plan now
  that has a window: a Claude reading with no reset is a dated fact only. Two or more must
  have run out, and at least one only by an older reading: new readings alone never give one.
- **Whose rows.** Rows with this account's key count. Rows with no account count only when this
  account adopted them, they are from before the adoption time, and no other account key is known
  for the tool (in `known_accounts`, as a stored session's owner, or in the imports; the fixed
  `unidentified` key counts as another). Plan events with no account follow the same conditions.
- **Whose plan, reading by reading.** An older reading is of the plan now when the last word
  read at or before it names that plan, or none was read, and no word read after it names another:
  Plus on day 37 and Pro on day 42 leave the readings after day 42 on Pro, and Plus alone before
  them leaves them dated facts of the earlier plan. The words: `poll_snapshots` and `history_rollups` by their
  last poll, both sides of `plan_changed` events, and the plan word on imported Codex readings. Two
  words are the same when they are equal, case ignored, or when the plan table puts them on the
  same rows; so Codex's workspace words, which share one row, are one here, though the normal rules
  tell them apart as plan changes. A word the table doesn't know differs from every other. No word
  now (`known_accounts.plan_type`) means no early look. A word, also on a row with no account, can
  only rule out. A settled change in the runs (plan, tier, seat or limits) also cuts off every
  run-out before it.
- **When it ends:** at two watched weeks, at a match of rules 1 to 7, when the owner or plan
  becomes unclear, or when the older weeks leave the last four. Nothing is stored, and older rows
  are read only by a full read, while the first run is under 91 days old, in the same transaction.

### The question about work

- **One optional question,** in the window only: `In the last 30 days, how often did limits make
  you change or delay work?` with `Never`, `Once`, `A few times`, `Often` and `Not sure`. It can
  be changed and cleared. Where the conclusion is room to spare, its closed title is `Have you
  been holding back to stay within your limits?`
- **`A few times` and `Often`** give rule 7, and change the wording of a suggestion that stands
  (`A larger plan could help.` becomes `Consider a larger plan.`). They change no order.
- **`Never` removes the suggestion and the popover line.** It never removes a conclusion or a
  running block. It agrees with room to spare, so that suggestion stays.
- **`Once` and `Not sure`** change nothing, except `Once` under [room to spare](#room-to-spare).
- **An answer holds for 30 days from the instant it was given, or until a settled plan change.**
  After that it is kept and no longer used, and the question is open again. So `Never` cannot
  silence new advice for good.
- **It is kept with the instant, the tool and the account.** Where it goes is under
  [What stays on the Mac](#what-stays-on-the-mac).

### Not now

**Superseded on 2026-12-22 ([Plan Check v2](plan-check-v2.md), item 58): `Not now` is gone. A
suggestion is never set aside; a stored `notNow` is ignored and dropped at the account's next
ordinary save.** What follows is kept as the record of what it did.

`Not now` sets one suggestion aside, for that tool, account and conclusion, and hides its popover
line. It can be undone. It ends with a new stop, another conclusion, or after 30 days. It changes
no answer, and a request stays reachable as a plain link. In Plan Check v2 it is offered only under a
`Consider …` heading, as `Hide this suggestion` on the `What to do` title line, and the notice reads
`Suggestion hidden.` with `Undo`; it is still stored as `Not now`
([plan-check-v2](plan-check-v2.md), ruling 33 e).

### Who pays, and who can act

- **Who pays is a guess from the plan:** an individual plan is paid by the developer, a company
  seat by the company. The guess is shown as one (`Company pays (assumed)`) and is changed in one
  click.
- **A limit an administrator sets always leads to a request,** whoever pays. That covers a monthly
  limit on a company seat and a credit limit on one.
- **Every other limit follows who pays.**

### The suggestion when the developer pays

| Conclusion | Suggestion, in order |
|---|---|
| 1. Stopped with credits left | None. The facts stand alone |
| 2. Monthly limit | The request below, where an administrator sets the limit; none where the developer set it |
| 3. Weekly limit | The larger plan first, credits second |
| 4. 5-hour limit | Usage credits first, the larger plan second |
| 5. One model's limit | `Use another model when <Model> fills up.` only where the other limits had room; otherwise `Compare your options for <Model>.` Another model, credits, the larger plan |
| 6. Blocked now | `Compare your options.` Credits, the larger plan, waiting for the reset only where the reset is known |
| 7. Tight for you | `Check which limit fills up next time.` The options are not ranked |
| 11. Room to spare | `<Smaller plan> costs <difference> less per month than <Plan>.` |
| 8 to 10, 12 to 16 | None, and no link |

- **The button opens a comparison** that always includes `Keep <Plan>`. Kvotar changes no plan; the
  window says where that is done.
- **An option that is not known is left out.** With an unknown tier or no known next plan, the
  larger plan has no name or price, or is missing. `Keep <Plan>` always stands.
- **Two rows, one larger than the other** (Max and Ultra; a Team seat's Standard and Premium):
  the larger is offered only if the person is on the smaller, with no price, and on a seat the
  request asks for it `if I’m on <Seat>`. A larger seat is asked for only where the plan is a seat;
  a company paying for an individual plan is asked to compare a larger plan with credits.
- **Credits are described by what they do:** `Credits let you pay for extra usage when your 5-hour
  limit runs out, without raising your monthly subscription.` Nothing is said about how many busy
  days there are or what credits will cost.
- **A smaller plan is named with its price and its risk,** never as enough: `Smaller limits. Your
  current percentages cannot predict whether these will be enough.`
- **A larger plan `includes more usage`.** That one limit is larger is said only where the plan
  table holds the provider's own dated statement for exactly those two plans and that limit. No
  multiplier is shown and no percentage is scaled to another plan.
- **The developer can enter their own price.** Calculated differences are then dropped, other plans
  show list prices, and credit spend stays visible. Where the smaller plan's list price is not
  below the entered price, nothing is suggested: the window says `At your price, <Go> would not cost
  less.` with a plain `Compare plans` link, so the price can be changed. That is the only plain
  link to the comparison.
- **A price belongs to its plan.** It is kept with the plan rows and word it was entered for, and
  stops applying when the plan on record changes.

#### Credit spend changes the advice, it does not create it

- **It applies to conclusions 3 and 4 only.** With no recurring pattern, spend gives no suggestion.
- **This month's spend above the price difference** to the next plan makes the suggestion `Compare
  your credit spend with <Larger plan>.`, with both figures and `Extra usage may still cost more.`
  The order of the options stays.
- **Last month's spend is never known** ([Known gaps](#known-gaps)), so spend never puts the larger
  plan first.
- **The provider's figure is a running total,** so a fresh reading is enough for this month.
- **For room to spare, any rise of the figure is spend,** compared on the figures as read, before
  any is dropped as not the last of its day.
- **Only money charged to this account counts.** A pool the organization pays, a promotional
  balance and metered use that is not a charge are shown as what they are and never compared with
  a plan's price ([credits and monthly limits](credits-and-monthly-limits.md)).
- **Both prices must be known and in one currency.** No currency is converted. With the developer's
  own price, the spend is shown beside the list price, without a difference and without changing
  the order.

### The suggestion when a company pays

The suggestion is to ask. The button, `Preview request`, opens a message the developer copies and
sends; Kvotar sends nothing.

| Conclusion | What is asked |
|---|---|
| 1. Stopped with credits left | What stopped access. No cause and no amount |
| 2. Monthly limit | A higher monthly limit |
| 3. Weekly limit, the seat has a larger seat type | The larger seat, `if I’m on <Seat>`; and, as a separate ask, the credit limit that blocks now, if one does |
| 3. Weekly limit, no larger seat type known | To compare a larger plan with credits |
| 4. 5-hour limit | Usage credits for busy hours |
| 5. One model's limit | Which options would give more usage of that model |
| 6. Blocked now by a credit limit | Which limit applies, and whether it can be raised |
| 6. Blocked now by another limit | Which options are available until the reset |
| 7. Tight for you | Which limits apply to the account and what is available |
| 11. Room to spare | Nothing. A fact for the developer, with no popover line |
| 8 to 10, 12 to 16 | Nothing |

- **The ask comes first and stands alone:** no date, count, reading or "because", and no claim of
  whose meter it is; the one exception is an amount the developer added with `Use`. **The message
  is in the developer's voice:** their ask, then up to six dated readings from this conclusion
  only, under `Include the readings`, which they can untick. It never says what Kvotar suggests, and holds no project name, no prompt and no
  content. Their answer to the question and how they managed (`put work off`, `switched tools`)
  are added only when they tick them.
- **A monthly limit is assumed to be the developer's alone.** The assumption stands under the
  message, whether or not an amount is open: `Assuming this limit is yours alone.` with `It’s
  shared`. `The monthly limit was reached` is one of the optional readings, not part of the ask.
- **After `It’s shared`** the message asks which limit applies, an amount already added is removed,
  and `Why this conclusion?` says `You told us this limit is shared.` `It’s only mine` reverses it
  without bringing the amount back. Keyboard focus stays on the replaced link.
- **`Never` keeps the request reachable** while a pattern or a block stands (`Not now` did too
  until it was removed on 2026-12-22).
- **`Copy message` copies exactly the preview,** and only once a read that started after the
  latest change (a run written, a choice saved, a deadline, a wake, an account change) has
  confirmed the facts; until then it is off with `Checking the latest readings…`. It checks the
  clock again when clicked. `Copied. Nothing was sent.` stands only while the preview is the text
  copied, and only when the copy took. A draft is tied to its facts: when they change from outside,
  the sheet says `The readings behind this message changed.` with `Done`, and `Start again` while
  there is still a request to start. A sheet is never blank: a comparison or a price form whose
  panel no longer has one closes.
- **Choices are saved one after another, in the order clicked.** Copy is off from the click until
  the read made after the save is in. A failed save leaves what was shown and says so where the
  person is: in the open sheet, else on the panel. A choice belongs to the account shown when it
  was clicked; after a switch it is still written there, and the window no longer acts on it.

#### The amount

- **Offered, never added by itself.** It enters the message only by `Use <amount>`. Without one the
  message is complete.
- **The pace of a month** is the use on the meter divided by the days since the month began, up to
  the reading where the limit was reached or else the latest one, times the days in that month. The
  higher of the two months is used, and its basis is shown.
- **Rounded up** to the next 50 below 300, and to the next 100 from there, in the meter's currency.
- **No amount** for a shared limit, for one that rises on a schedule, where the use was not seen
  building up on at least two days up to the reading the pace rests on, or where the rounded figure
  is not above the current limit. On Claude a rise counts only between two readings that both
  carry, as sent, the units the amount is worked out in. The
  developer may type another amount above the current limit: digits, with thousands commas where
  they belong, and for money at most two decimals after a point. Anything else is `Enter more than
  <limit>.` The field holds the number alone; `Use <amount>` fills it so.

### The popover line

Built (step 4), as ruled on 2026-12-16 (ruling 5 replaced the return with a new limit window).

**Overruled by [Plan Check v2](plan-check-v2.md#implementation-status) (ruling 29 c).** The
recommendation is now part of the popover's plan row for every account, a Keep too, with no close
mark: the *Where*, *When*, *Look*, close-mark and *It returns* rules below are replaced there. The
24-hour settling rule, the expired result, the not-drawn cases and the reads with the window
closed still hold as written; `Not now` no longer exists (2026-12-22).

- **Where.** Under the recommendation's place and above `Usage breakdown`
  ([popover](popover.md#section-order)), also when there is no recommendation, on the tab of the
  tool it is about and only in the content phase. The app window shares it.
- **When.** `PlanCheckLine.visible(result, now)`, pure, in Core: the window has a suggestion that is
  not set aside (`Never`; `Not now` until 2026-12-22), the account's first own reading is at least 24 hours old, and
  the line is not closed. Nothing else decides. So there is no line under an early look, for room to
  spare on a company seat, or with only the plain `Compare plans` link. Where the developer pays,
  room to spare has a comparison, and so a line.
- **Not drawn** while the popover shows another account than the one the line was read for, or
  while the quota on screen is still the previous account's after a switch (as for the day
  report), after
  a failed read past the result's own `recheckAt`, or under a forced menu-bar fixture.
- **Copy.** The heading without its full stop and ` ›`: `Your 5-hour limit keeps running out ›`.
  While new requests are blocked it reads `Review access options ›`, because the block is already
  described above it. VoiceOver reads it without the arrow. One line, never a second sentence.
- **Look.** Plain ink on the card, a hairline below, no status colour and no icon. Two separate
  buttons: the line opens the window, and the close mark (spoken and on hover `Hide this line`)
  hides it. It is not tagged for explanations and does not move; a line that arrives while the
  popover is open moves what is under it.
- **It opens the window on the tool it stood under,** and the window reads the account again, so a
  switch in between never shows the other account's conclusion.
- **The close mark hides the line only.** The suggestion stays as it was. It is
  saved at once, with the latest stop's first run id, in the same `plan_check.…` value
  ([storage](storage.md)); if the save fails the line comes back. Nothing about it is said in the
  window, not even when the read after it fails. It stays hidden across launches.
- **It returns** with a stop recorded after the one it knew (the first stop ever, if it knew none),
  or seven days after it was closed. Nothing else brings it back: not opening the window, not a
  deadline, not another conclusion and back. Run ids give the order, so two stops in one second or
  a corrected clock can't confuse it, and the same stop going on or ending keeps it closed. A close
  mark dated in the future, by a clock set back, hides nothing.
- **It is read with the window closed.** The window's reader ([Code and tests](#code-and-tests)) runs whether or
  not the window is open, so the line follows the latest run write without the popover waiting:
  the line comes from the last finished read.
- **The existing block advice is separate** and nothing here hides it.

### The plan table

- **One bundled file is the only source of plans,** loaded at start like the price table
  ([estimated value](estimated-value.md#the-price-table)). No remote fetch. This page does not
  copy its figures.
- **A plan row** holds the provider fields that identify the plan, the display name, the listed
  monthly price and currency, the dates between which that price applied, whether the developer
  or an administrator chooses it, and the next smaller and next larger plan.
- **Which limits a plan has is never read from the table.** Limits are named only from the
  account's own readings. Providers change them without notice.
- **A larger-limit statement** is held for an exact pair of plans and one limit, with the address of
  the provider's page and the date it was read. Without one, the general wording is used.
- **A price that cannot be tied to the provider's own field values stays empty.** That plan is
  named, not priced.
- **The table carries a version and a checked date,** shown under `Why this conclusion?`. A test
  fails when the date is more than 90 days old, as for prices.

Built: `Resources/plans.json`, bundled by `project.yml` beside `pricing.json`, decoded by
`PlanTable` (`PlanCheck/PlanTable.swift`). Read from the providers' pages on 2026-12-16; each row
names its pages and the day.

- **A row:** `id`, `tool`, `name` (nil for Codex's other workspace values: the popover badge's name
  is used), `match` (field sets by the provider's own names: `plan_type`, `subscription_type`,
  `has_claude_pro`, `has_claude_max`, `rate_limit_tier`, `seat_tier`, `organization_type`; any one
  set is enough, never a label), `tier_decides_price` with the confirmed `tiers`, `price` (`amount`,
  `currency`, `from`, the day it was read, and `until`), `payer`, `chosen_by`, `smaller` and
  `larger` (a plan, `none` or `unknown`; only `none` lets a plan fit), `larger_if_seat_confirmed`,
  `credits` (whether the plan can buy usage credits: `yes`, `no` or `unknown`, with its page), and
  `sources` (`url`, `read_on`, `supports`, and a `note` where a fact was confirmed beside the page).
- **Two pairs of rows share their fields:** Max and Ultra, and the two Team seats. The tier tells
  them apart. One value is confirmed: `default_claude_max_5x` is Max, confirmed on a Max account
  (the page says five times Pro). Where several rows fit and exactly one lists the settled tier,
  the account is on that row, with its name and list price; the answers' identity stays as they
  voted. Any other tier, or none, leaves Max or Ultra, and no Ultra value is guessed. The two Team
  seats have no confirmed tier, so such an account has no price of its own.
- **A missing tier changes nothing:** an answer without one casts no vote, so the settled tier and
  the name stay. A first tier after none is not a change. A different tier settles after 24 hours,
  as any plan field does, and restarts the count; a tier last read before a settled plan change
  describes nothing, also while a new one is pending. A price the developer enters keeps the
  settled tier of that moment (none, if none was known; a price stored before this was kept counts
  as entered with none). It applies while the account's settled tier is that same one, or while
  either is unknown; with a different known tier it does not apply, and the list price is used.
  It is kept, not deleted, so away and back to the same tier it applies again.
- **`larger_limits`** holds exact pairs only: Pro → Max for the 5-hour and weekly limits, Pro →
  Ultra weekly, Pro 100 → Pro 200 and Pro 200 → Pro 500 weekly. OpenAI compares Plus with Pro only
  as a family, so that pair is out. They state order only; how much larger is `plan_ratios`, one
  per directed pair and limit, stated or derived, with its source
  ([Plan Check v2](plan-check-v2.md#implementation-status)).
- **`saved_resets`** names, per plan, the limits one saved reset restores to 100 %: Go monthly;
  Plus 5-hour and weekly; Pro 100, Pro 200, Pro 500 and Business Premium weekly. A proven saved
  reset on a listed limit is a refill from zero; where several limits fell, all must be listed.
  OpenAI also states it for Business Standard, but `team` does not say its seat type. Go's
  monthly limit is not counted as a proven refill until its meter is known
  ([Plan Check v2](plan-check-v2.md#implementation-status)).
- **With no file,** one log line and no table: the provider's own plan word, no prices.
  (`ShippedPlanTableTests`, `PlanTableTests`)

### What the plan check never does

- Promise an outcome: that a plan would be enough, or that money would be saved.
- Say how much work an allowance is, or how much work was lost.
- Name who reset a limit, or what stopped access, without a reading that shows it.
- Advise across tools, or compare with a plan of another provider or with paying by the token.
- Use the estimated token value as a cost.
- Send a request, change a plan, or put Kvotar's own opinion in the developer's message.
- Fill a gap in the record with an assumption. The one assumption it makes, that a monthly limit
  is personal, is shown and can be corrected.

## How it lands

One branch, one pull request, and no issue: it is the maintainer's own work. The branch carries this page and the code, and merges
when both parts below are built, so the main branch never holds half of this work. A release
follows the merge. The main branch is merged into the branch while the work runs.

| Part | Contains | Pages it rewrites |
|---|---|---|
| **A. The stop record** | A1 (built): the record of runs and the weekly readings, with the kept usage credits and the plan fields kept as read (one migration, `v32`), written by the poll; the reader that works out the stops; the consent window's copy. A2 (built): Hard blocks, the block count and the blocked days reading the record | This page (the first three parts); [state](state.md), [storage](storage.md), [History window](history.md), [notifications](notifications.md) (the groups' rule on History and the Known-gaps row on the switch), [diagnostics](diagnostics.md) (the extended file and its consent copy) |
| **B. Past readings and the plan check** | B1 (the imports built): the two imports and their table (one migration, `v33`). B2 (built): the count of saved resets (`v34`), the plan table and its tests, and in Core the conclusion, suggestion, request and the stored answer. B3 (built): the Plan check window with its words, question, comparison and request. B4 (built): the popover line and the `Plan check ›` link. The early look (built): older readings behind rule 8 | This page (the rest); [local usage](local-usage.md), [storage](storage.md), [History window](history.md), [popover](popover.md) (the line and the link), [Codex account](codex-account.md) (saved resets), [diagnostics](diagnostics.md) (the answer about work), [estimated value](estimated-value.md) (the footer) |

A is built first, because B's conclusion reads the stop record and the kept usage credits. The
record itself only grows from the day the release ships.

## Left out, on purpose

- **A report to anyone else.** Nothing here is sent or exported.
- **Pausing or stopping a session.** Kvotar still never acts on a session
  ([product scope](product-scope.md#what-kvotar-is-not)).
- **A notification from the plan check,** or a plan check that runs in the background and speaks
  up.
- **Importing Claude Code's refusal lines as past stops.** They exist only where a request was
  refused, and carry no reading.
- **A period picker** for History.
- **Asking the developer for their tier.** They can enter the price they pay, which does not
  settle the tier.
- **Counting saved resets of the 5-hour limit.**

## Rejected alternatives

- **Keeping notification rows as the record of blocks.** No migration for the record, but a stop is
  still lost while the switch is off, a Spend control stop is never recorded, and the rows are
  deleted after 90 days.
- **A card after every stop,** asking whether the developer waited, switched tools or was blocked
  (agreed 2026-12-04, dropped 2026-12-15). See Decided 2. What is given up: a record of what
  happened after each stop.
- **Answer buttons on the Over quota banner.** The question arrives before the developer knows the
  answer, and it would end the one-action rule for notifications.
- **Deriving blocked time from the time to reset,** or guessing an answer from local activity.
  The first overstates it; the second claims to know what the developer did.
- **Writing past readings into the polled series.** One table would then hold two kinds of
  evidence, and every reader would have to tell them apart.
- **A plan check from money facts only.** It would say nothing about the limits, which are the
  reason most developers look.
- **Two answers side by side and no overall verdict** (agreed 2026-12-06, replaced). Every line
  was safe, and the developer still had to work out what it meant. What it protected is kept: a
  conclusion counts only its own limit, and credit spend shows beside it as figures.
- **A catch-all verdict for a thin record.** The first two weeks say it is too early, and a
  missing reading never counts as room.
- **Saying that a smaller plan would have fit,** or scaling percentages to another plan by a
  published ratio. Low readings may be paced work, and a partly seen week can hide its peak. The
  price and the risk are shown instead.
- **A strength label on each suggestion** (`Worth a look`, `Kvotar suggests`). It added words and
  no information the developer could act on.
- **Asking first whether a monthly limit is personal.** It put a question before every request.
  The assumption is shown, and corrected in one click.
- **Naming the provider or the developer behind every early reset.** The readings do not show it.
- **Counting Kvotar's own low-quota notifications as evidence of holding back.** They depend on
  settings and pace rules, and a notification says nothing about work not done.
- **Asking the question about work every week,** by a card or a notification. It interrupts, and
  it misses the developer who budgets by other means.
- **Stating that the next plan up would have cost less.** The price difference is known; whether
  the larger plan would have covered the work is not.

## Known gaps

Everything on this page that is not marked built is a gap until the branch merges.

| Gap | Today | Proposed |
|---|---|---|
| Placing a reading that has no reset time | The Claude desktop app's readings have no reset, so no window follows from them | Accepted: shown as points, placed in no window |
| A background read holds the store | One read runs on the store's actor and reads and decodes every run at once. With 6,650 synthetic runs in a release build, a poll write that arrived during it waited about 0.1 s (0.4–1.8 ms alone), and a quit-event write the same, within its two-second allowance. Nothing on the main thread waits | Accepted for now. Measure overlapping store calls if histories grow; then move the long read to a pool read that releases the actor |
| Readings of an account not identified | Codex did not say whose readings these are, so they may cover more than one sign-in | Accepted: the window says so, and a request leaves the readings unticked |
| The thresholds are starting values | Synthetic fixtures are built: one for each conclusion, matching and just missing, and one for each collision this page settles (`PlanCheckTests`, `PlanCheckCollisionTests`) | The maintainer settles the values in Questions for owner, item 1, before the branch merges |
| Claude's saved resets are not read | The shape of a filled field is not confirmed by a fixture | Until one is, a Claude reset before the deadline is `was reset` |
| OpenAI's own report of finished Codex weeks is not used | Each finished week's total is saved for the usage breakdown ([usage breakdown](usage-breakdown.md#what-is-saved)); it is not proven equal to the week's final percent used | Kept out of the plan check until a fixture proves it equal |
| Two logins in one organization | The Claude desktop app's file names the organization only, so its readings cannot be told apart by login | Accepted: they are kept under the live account. Revisit if the file is found to name the login |
| Two Claude app readings at 100 % over a week apart, with none between | They count as one run-out | Accepted: it only withholds an early look |
| A Claude week that filled while no 5-hour window was running | It may be missing from the older rows | Accepted: it only withholds an early look |
| Sources that trade plan names | A reading with another name read after it is a dated fact only | Accepted |
| A plan change inside one name | Older data can't show one, such as Max to Ultra, and the Claude app's readings carry no plan | Accepted: the note under `Why this conclusion?` says older readings don't show every plan change |
| Max and Ultra can't be told apart | Their fields match both rows; one `rate_limit_tier` value is confirmed, for Max | With that tier the account is Max, at its list price, and Ultra is offered at the difference. Any other tier, or none, stays Max or Ultra: neither is the account's own price, and Ultra is offered only if on Max, unpriced. If the tier stops being sent and the person then moves to Ultra, the name stays Max until a tier is read |
| A reset in the last minute before the deadline | An early reset needs its first reading more than 60 seconds before the old deadline, the tolerance resets share; a real one with 30 seconds left reads as the window ending on time | Accepted: the margin errs towards no rescue |
| A profile that contradicts later credentials | A Claude profile votes only in the hour its answer came back, so `neither Pro nor Max` disputes that hour and not the credential's later hours | Accepted: the profile is read again when it is fetched again |
| Sources that keep disagreeing | After a settled plan, two sources naming two plans of one row (`enterprise` from the app server, `business` from the web) in every hour keep the plan on hold, with no comparison and no fit, though nothing changed | Accepted: the two names are two plans, and the clock alone cannot clear the last disputed answer |
| A model's limit gone for good | Its readings still count against room to spare and a smaller plan, and its last weeks are unwatched, until they leave the eight weeks | Accepted: not proven means no smaller plan |
| A model's limit that comes and goes | Gone from every reading for a few hours opens a change for that model: nothing about it is suggested, and no conclusion says the plan fits, for up to a day | Accepted |
| Last month's credit spend is always unknown | Nothing the provider sends proves a month's end | So spend never puts the larger plan first; this month's spend only adds a comparison, for rules 3 and 4 |
| Two equal one-off rises of a monthly limit look like a schedule | Two rises by the same amount are a schedule, as agreed | Accepted: rule 9, and no amount, until a third rise differs |
| Codex's other workspace values | `business` and the other workspace plan values share one row with no name, price or neighbour: OpenAI's own client calls `business` `Enterprise` while the popover badge says `Business` | Accepted: the badge's name is used |
| A block across a switch of builds | A block running exactly while builds are switched can show two rows, once: the notification row of one build and the runs of the other | Accepted |
| Access that came back unseen | Access that came back inside a gap, or in an older build, without a passed reset to prove it, is not seen: two blocks read as one | Accepted: a reopening needs proof ([The reader](#the-reader)) |
| The Codex import's memory and launch cost | Measured once on a synthetic 1.1 GB folder of 500 sessions and 40,000 rows: a 15.7 s sweep after the launch's other passes, 0.9–1.1 GB peak memory (the existing backfill reached the same peak on that folder; the cause and a denser folder are not measured), and one poll waiting 0.46 s for the write. Every reading is held in memory until the write | Accepted for a one-time import; revisit if a real launch shows more |
| Two model readings in one second | `model_limit_series` keeps one, as before; the run keeps each change | Accepted |
| A lost reading | A reading lost to a failed write that was the only one of a block, or the only clear one, changes the count | Accepted: a failure keeps the poll, and the next poll writes again |
| An older build | Shows no Spend control block, and no block while its notifications were off; adds no runs | Accepted |
| Old log lines name two saved-reset counts | Earlier releases, and an older build after a downgrade, logged `Banked reset used with early reset` with the count before and after; a diagnostics bundle copies the logs as they are | Accepted: two small counts, gone with the log's rotation. No filter over old logs |
| A saved reset used below 90 % | `Why this conclusion?` explains a use across resets only for a saved reset at 90 % or more; below it, the week's figure stands without that sentence | Accepted |
| Coverage for an account with no weekly rows | The coverage lines in `Why this conclusion?` are counted on the weekly limit's weeks; an account with no weekly limit gets none | Accepted |
| An older build that extends a run in the same second | Its update leaves the saved resets and the monthly units as they were, and an end whose time still matches the run's last reading keeps the old count | Accepted: it needs a downgrade and a poll in the same second as this build's last |
| A second account first seen in a session file while polling is on hold | A new session for another account, from the watcher or the backfill, gives it its first owner with no poll; nothing asks for a read, so the first account's early look can stay up | Accepted: it goes at the next focus of the window or the hourly look |
| One second of Claude reset drift | A reply that names a reset one second off the steady one, polled on that second, can put one reading on either side of its reset, so History and the plan check can disagree on that one hit | Accepted: both read by the same rule; only the input moves |
| A clock set back inside a week | After a clock set back a few seconds, two full readings of one paid window can read as two run-outs | Accepted; match stops by run, not time, if clock corrections are revisited |
| A weekly-only account sharing a second | Where another account held the second, a weekly limit in the primary slot leaves History one block and no weekly window; History's extra samples read the secondary slot only | Accepted: it needs two accounts polled in one second |

## Code and tests

Part B, step 3, the window:

- Core: `SQLiteStore.writeReadingRun` says whether it wrote, and `PollWrite.runWritten` carries it;
  `PlanCheckResult.Evidence.monthlyMeter`, `CurrentBlock.creditCap`, `LimitWeek.tightAt` and
  `tightPercent`; `PlanCheck/PlanCheckChoice.swift`: each choice saved as one change, only over the
  value it was worked out from.
- UI: `Model/PlanCheckDisplay.swift`, `PlanCheckDisplay+Sheets.swift` (every string) and
  `PlanCheckPanel.swift` (the types); `ViewModel/PlanCheckViewModel.swift`;
  `Views/PlanCheck/PlanCheckView.swift`, `PlanCheckCharts.swift`, `PlanCheckSheets.swift`;
  `Previews/PlanCheckFixtures.swift` (histories run through `ReadingRun` and `PlanCheck.evaluate`,
  never a hand-made result) and `PlanCheckPreviews.swift`.
- The reader, in `PlanCheckViewModel`: one for each tool. Every reason to read asks through one
  door: a committed run write, open and focus, an account change, a past-readings import, owners
  stored for past sessions (one can name another account, which the early look reads), a wake,
  the clock or time zone being changed,
  a saved choice, opening a request, a deadline. At most one read runs, with one mark to read once
  more; it reads with the window closed too, for the popover line. One timer, set only when reading ends: the panel's
  `recheckAt` (a second past each edge, and the live monthly balance's ten minutes), used once (a
  panel whose read started after its `recheckAt` sets none; one whose `recheckAt` came during its
  read is read once more at once); after
  a failed read, again after a minute, then every ten, or sooner where a kept panel expires. One
  full read of about 6,700 runs took 0.23 s in a release build, so reads after run writes are
  limited to one a minute for each tool, the last one always made (a clock set back counts the
  last read as a minute old, so a correction never stretches the wait), except while a request preview
  is open; opening one reads at once. Time comes from `PlanCheckClock`, a manual one in tests.
- App: `PlanCheckWindowController.swift`, `PlanCheckKeyRule.swift`, `PlanCheckRefresher.swift` (the
  app's events, passed to the reader). In a Debug build only, `KVOTAR_PLAN_CHECK_FIXTURE=<name>`
  opens the window on a synthetic state; its choices are kept in memory and each read rebuilds the
  state over them, with only that state's tool offered.
- Step 4: `PlanCheck/PlanCheck+Line.swift` (`PlanCheckLine.visible`) and the choice
  `closeLine(stopRunID:)` (Core); `PlanCheckPanel.line`, `PlanCheckPopoverLine`,
  `PlanCheckViewModel.lines` and `closeLine`, `AppViewModel.planCheckLine(_:)`, `openPlanCheck`,
  `Views/PlanCheckLineView.swift` and `PopoverFooterView` (UI); the wiring in `AppDelegate`.
  Tests: `PlanCheckLineTests`, `EarlyLookTests.testAnEarlyLookHasNoPopoverLine` (Core);
  `PlanCheckLineViewTests`, `PlanCheckViewModelTests` (the line and its close mark),
  `AppViewModelTests.testPlanCheckOpensTheShownTool`, `PlanCheckSnapshots.testThePopoverLineDraws` (UI).
- Tests: `PlanCheckWindowNeedsTests`, `PlanCheckChoiceTests`, `DiagnosticsConsentTests` (Core);
  `PlanCheckDisplayTests`, `PlanCheckEvidenceTests`, `PlanCheckRequestTests`,
  `PlanCheckViewModelTests` (on a manual clock), `PlanCheckAmountTests`, `PlanCheckSnapshots` (UI); `PlanCheckRefreshTests`,
  `PollCoordinatorPlanCheckTests`, `PlanCheckWindowControllerTests` (App).

Part B, step 2, what is kept:

- `Adapters/AccountAdapter.swift`: `SavedResets`, `MonthlyUnitsSent` on `ReadingProvenance`;
  `CodexRPCResponses.swift`: `CodexRateLimits.ResetCredits` (the app-server's count and list);
  `CodexAccountAdapter.swift`: each reading's saved resets from one source;
  `ClaudeAccountAdapter.monthlyUnitsSent(by:)`.
- `History/ReadingRun.swift`: `SavedResetsEnd`, `MonthlyUnitsEnd`, set at both ends;
  `Storage/SQLiteStore+ReadingRuns.swift`: the two columns and the rule for an end's time;
  migration `v34_saved_resets_and_units`.
- `PlanCheck/PlanTable.swift`, `Resources/plans.json` ([The plan table](#the-plan-table)).
- Tests: `CodexSavedResetsTests`, `ReadingRunsTests` (saved resets and monthly units),
  `SQLiteStoreSavedResetsMigrationTests`, `ClaudeReadingProvenanceTests.testTheMonthlyUnitsAreKeptAsSent`,
  `PollCoordinatorSavedResetsTests`, `ShippedPlanTableTests`, `PlanTableTests`.

Part B, step 2, the rules (Core, no screen):

- `PlanCheck/PlanCheckRules.swift`: every threshold, in one place.
- `PlanCheck/PlanOnRecord.swift`: the plan from all its fields, disputed hours, changes that settle
  after 24 hours, the account's limits by width, where counting starts.
- `PlanCheck/LimitWeeks.swift`: each limit's weeks, steps (rise, reset, correction), both sums,
  proven and possible marks, early resets, saved resets and rescues, the gaps behind coverage.
- `PlanCheck/MonthlyRecord.swift`: months, two in a row, rises and a schedule, the amount, this
  month's credit spend.
- `PlanCheck/PlanCheck.swift`: rules 1 to 16 and 13a, the evidence, the block
  (`StopReader.Closing.closedProvenUntil`), the line's key, when to look again;
  `PlanCheck+Suggestion.swift`: the one action, the comparison and the request.
- `PlanCheck/PlanCheckState.swift`, `Storage/SQLiteStore+PlanCheck.swift`: what the developer said,
  how each part ends, the sensitive `plan_check.` setting, and for a full read the early look's
  older rows and plan words (`olderEvidence`); `PlanCheck/PlanCheckReader.swift`: one account in
  one transaction. `PlanCheck/EarlyLook.swift`: the early look behind rule 8.
- Tests: `PlanOnRecordTests`, `LimitWeeksTests`, `MonthlyRecordTests`, `PlanCheckTests` (each rule
  matching and just missing), `PlanCheckCollisionTests`, `PlanCheckSuggestionTests`,
  `PlanCheckStateTests`, `PlanCheckReaderTests` (one account, a failed read, the cost of a full
  read), `EarlyLookTests`, `EarlyLookStoreTests` (whose rows, whose plan, widths, an answer saved
  when the older tables can't be read), `PlanOnRecordTierTests`; in KvotarUI
  `PlanCheckEarlyLookDisplayTests` (the words, and nothing else moved by older readings).

Part A1:

- `Adapters/AccountAdapter.swift`: `ReadingProvenance`, `PlanReading` (what a reading came with,
  kept through every rebuild); `State/StopObservation.swift`: the one blocked test.
- `History/ReadingRun.swift`: `ReadingRun`, `RunObservation`, the eight rules
  (`newRunReason(for:)`); `Storage/SQLiteStore+ReadingRuns.swift`: `writeReadingRun`,
  `writeWeeklySeries`, `readReadingRuns`; migration `v32_reading_runs`.
- `History/StopReader.swift`: `StopReader.stops(runs:now:)`, the stops, closings and their lengths.
- `DiagnosticsCapture.consentText`, `saveDecision`, `SavePlan`: the consent window names the record
  of stops, and an extended save is decided once ([diagnostics](diagnostics.md)).
- Tests: `ReadingRunsTests` (each rule, credits, the stored text, failures), `StopReaderTests`,
  `DiagnosticsConsentTests`, `DiagnosticsBundleTests.testTheRunsTravelInTheExtendedCopyOnly`,
  `SQLiteStoreWeeklySeriesTests`, `SQLiteStoreReadingRunsMigrationTests`, `StopObservationTests`,
  `ReadingProvenanceTests`, `ClaudeReadingProvenanceTests`, `CodexReadingProvenanceTests`,
  `PollCoordinatorAccountSwitchTests.testArrivalEvaluatesAtTheInstantItWasWritten`.

Part A2:

- `Storage/SQLiteStore+ReadingRuns.swift`: `stopRecordRuns`, `firstRunAt`;
  `History/HistoryReportReader.swift`: `recordedBlocks`; `History/HistoryReport.swift`:
  `LimitBlock` (a recorded stop, `sliced(from:until:)`); the stop rows Plan Check prints in
  `HistoryDisplay+StopRows.swift`. The old modes' copy went with them
  ([History window](history.md#what-went-away)).
- Tests: `HistoryStopRecordTests`, `HistoryStopRowsTests`,
  `SQLiteStoreAccountsTests.testHistoryReadersGivenAnOwnerReturnOnlyItsRows`.

Part B1, the imports:

- `Adapters/PastLimitReading.swift`: `PastLimitReading`, `PastLimitSource`, `PastLimitFileRead`;
  `Storage/SQLiteStore+PastLimitReadings.swift`: `importPastLimitReadings` (the one
  transaction, the owner, the range, the cutoff, the repeats, the attempts and the cancel
  checks), `pastLimitStart`, `pastLimitCutoffs`,
  `pastLimitSessionsWatchedBefore`, `readPastLimitReadings`; migration `v33_past_limit_readings`.
- `CodexAdapter/CodexPastLimits.swift`: the first line, the limit fields and their checks, the
  fork and placeholder rules; `CodexLocalAdapter.pastLimitReadings(after:skip:)`, the sweep
  through `JSONLBackfillReader`.
- `ClaudeAdapter/ClaudePastLimits.swift`: the file's shape; `ClaudeAccountAdapter`'s
  `PastLimitSource`, the organization compared as a UUID; `ClaudeAppDetector.readBoundedFile`
  tells a missing file or folder apart, and a file replaced or removed during the read.
- `App/PollCoordinator.swift`: `runCodexPastLimitImport` after the launch backfill,
  `startClaudePastLimitImport` after a written Claude reading with a proven owner;
  `cancelPastLimitImports`, which `App/QuitEventWrite.swift` calls before the quit event is queued.
- History: the old Explore quota mode read them through `PastLimitHistory`, which went with it; the
  one-page window reads them as earlier readings (`SQLiteStore.readHistoryEvidence`,
  `HistoryLimitWindows`; [History](history.md#one-record-many-dates)).
- Tests: `PastLimitImportTests`, `SQLiteStorePastLimitReadingsMigrationTests`,
  `CodexPastLimitsTests`, `CodexPastLimitsSweepTests`, `ClaudePastLimitsTests`,
  `ClaudePastLimitsAdapterTests`, `ClaudeAppPresenceTests.testABoundedReadTellsAbsentApart`,
  `PastLimitImportCoordinatorTests`, `ClaudePastLimitImportCoordinatorTests`, both
  `NoContentStoredTests`' past-limit tests,
  `DiagnosticsBundleTests.testThePastReadingsTravelInTheExtendedCopyOnly`,
  `HistoryLimitWindowsTests` (earlier readings),
  `PastLimitImportTests.testALargeImportChecksForAQuitAsItGoes`,
  `DisplayFormatterTests.testHugePercentsAreWrittenSafely`.
