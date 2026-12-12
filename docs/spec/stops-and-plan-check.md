---
summary: The agreed rules for three things that are not built yet — Kvotar's own record of each time a limit stopped a tool, with the developer's one-tap answer about what happened next; the one-time import of the past limit readings that Codex keeps in its session logs and the Claude desktop app keeps in its own file; and the plan check, which answers from the developer's own record whether limits got in the way and what the plan cost, and compares with another plan only where the evidence supports it.
read_when: Building or changing the stop record, the answer card in the popover or the answer on a Hard blocks row, the keeping of usage credits spent, the import of past limit readings from Codex's logs or the Claude desktop app's file, the plan fields kept with each reading, the bundled plan table, the Plan check mode of the History window, the held-back question, or any copy that compares one plan with another.
---

# Stops, past readings and the plan check

## Questions for owner

1. **The plan check's thresholds are starting values.** Four comparable weekly windows before a
   line about a pattern, 90 % used as *10 % or less left*, three such weeks in four for the
   highlight ([Did limits get in the way](#did-limits-get-in-the-way)). Also open: whether a
   pattern counts weekly windows or the last 28 days, because a provider that ends a weekly
   window early makes some windows only a few days long. Confirm or change them after the replay
   named in *Known gaps*, before the branch merges.
2. **Does a diagnostics bundle carry the stop record and its answers?** This page says no until
   ruled ([What stays on the Mac](#what-stays-on-the-mac)). A bundle with them would help a tester
   report a wrong stop; the answer is the developer's own statement about their work.

## Decided

The maintainer ruled on items 1 to 5 on 2026-12-04 and on items 6 to 8 on 2026-12-06. **None of
it is built.** The code changes are the
rows of *Known gaps*; they land together, on one branch and in one pull request
([How it lands](#how-it-lands)).

1. **Kvotar keeps its own record of stops.** A stop is recorded whenever a tool enters Over quota
   or Spend control, whatever the notification switches say. This answers the History window's
   open question on what counts as a recorded block
   ([History window](history.md#questions-for-owner)): both states count, and the record does
   not depend on a notification. Reason: with **Notify me ▸ Over quota** off, History said there
   were no blocks, and a Spend control stop never appeared at all.
2. **The developer says what happened next, with one tap, inside the app.** Three answers:
   `Waited`, `Switched tools`, `Was blocked`. The question is asked on a card in the popover and
   can be answered or changed on the stop's row in History. The notification keeps its one
   action; no answer buttons are added to a banner. Reason: at the moment of the banner the
   developer does not yet know what they will do.
3. **A plan check is in scope.** It reopens *plan-right-sizing claims from utilization outcomes*,
   which the History window rejected. It may say two kinds of thing: **money facts** from the
   developer's own record, and a **scaled reading** of their own percentages against another plan,
   only where the provider publishes how the two plans compare. Item 7 narrows the scaled
   reading to a stated figure with its caveats; it is no longer a claim that a plan would fit.
4. **Codex's past limit readings are imported once from its own session logs.** Claude Code's
   logs hold no limit readings, and the page says so rather than showing an empty chart.
   Added 2026-12-06: where the Claude desktop app has kept its own file of past readings, those
   are imported the same way.
5. **Usage credits spent are kept.** Today the figure lives only in rows deleted after two hours
   ([storage](storage.md#tables-by-purpose)). The plan check needs it by calendar month.
6. **The plan check gives two answers side by side, not one verdict.** *Did limits get in the
   way?* and *What did this plan cost?* The facts show from the first day; only a line about a
   pattern waits for four weeks. Reason: one developer can be stopped twice and also pay more in
   usage credits than a larger plan costs, and a single verdict hides one of the two.
7. **Not running out is never read as room to spare.** A developer who paces their work may never
   be stopped. The plan check shows how close the windows came, and asks one optional question:
   whether the developer put work off to save their allowance. No smaller plan is ever said to
   have been enough.
8. **The plan fields are kept as the provider reports them,** with every reading. Where they fit
   more than one paid tier, the tier is unknown and no price or comparison is shown.

## About this page

This page is the specification for one piece of work, agreed as one issue and built on one branch,
in two parts. It is written before the code and travels on that branch with it. Until the code
lands, the current behavior is what the other pages describe: a block is an `over_quota` notification row
([History window](history.md#hard-blocks)), nobody is asked what happened, History has four modes
and makes no claim about plans.

Each part rewrites its share of this page from "decided" to "what the code does", adds the
symbol and test names, and moves the rules that belong elsewhere to the pages that own them
(listed under [How it lands](#how-it-lands)).

Words used here:

| Term | Meaning |
|---|---|
| **Stop** | One stretch during which a tool was in Over quota or Spend control ([state](state.md#the-states)). Other pages say *block*; this page uses *stop* for the recorded thing |
| **Answer** | What the developer said happened after a stop: one of three fixed values |
| **Run-out** | A quota window that reached 100 % used, by the provider's readings ([History window](history.md#the-quota-window-outcome-fold)) |
| **Plan** | The subscription a tool's account is on, as the provider names it ([product scope](product-scope.md#account-kinds)) |
| **Usage credits** | As on [credits and monthly limits](credits-and-monthly-limits.md#terms-used-here) |
| **Past reading** | A limit reading that Codex wrote into its session log, or the Claude desktop app into its own file, before Kvotar was watching |

What this page does **not** own:

| Topic | Page |
|---|---|
| When a tool is in Over quota or Spend control, and what a block episode is | [State](state.md#blocks-are-episodes) |
| The Over quota and Spend control banners | [notifications](notifications.md) |
| The Hard blocks mode's layout, its hour chart and pattern note | [History window](history.md#hard-blocks) |
| How quota windows are folded into outcomes | [History window](history.md#the-quota-window-outcome-fold) |
| Reading session logs, and what is never decoded or stored | [Local usage](local-usage.md) |
| Token prices and the estimated token value | [Estimated value](estimated-value.md) |
| Tables, retention and migration rules | [Storage](storage.md) |

## The stop record

### What one stop is

- **A stop starts when a tool enters Over quota or Spend control** and the reading is fresh. The
  state engine writes it, beside the state change it already records. Nothing about notifications
  is consulted: not the group switches, not the caps, not macOS permission.
- **One stop per block episode.** The episode is the spent limit whose reset is latest
  ([state](state.md#blocks-are-episodes)). While that episode lasts, the five-hour window rolling
  underneath it, a stale reading, a poll gap or a restart of Kvotar do not start a second stop.
  A block with no episode (a spent limit with no reset) is one stop from entry until the tool
  leaves the state.
- **A stop ends at the first fresh reading that is no longer in either state.** That instant is
  stored as observed. If no such reading arrives, the end stays unknown; the limit's reset is not
  written in its place.
- **A stop already under way when Kvotar starts watching is recorded and marked as such.** Its
  start is the first reading, not the true start, and every surface says so. An open stop of the
  same episode from before a restart is continued, not marked.

### What a row holds

Every field is something read or decided at that moment
([storage](storage.md#store-observations-not-conclusions)). No field holds a duration.

| Field | Content |
|---|---|
| Tool, and the account the reading came with | The reading's own account key ([storage](storage.md)); empty where the reading has none |
| Kind | Over quota or Spend control |
| The limit that caused it | Which window (by its width) or the monthly limit, and that limit's reset as read when the stop began |
| Started | The instant of the first blocked reading; a mark when the stop was already under way |
| Ended | The instant of the first reading out of both states, or unknown |
| Plan | The plan on the account when the stop began, as the provider's fields gave it ([The plan on record](#the-plan-on-record)) |
| Usage credits at the start (Claude) | Whether credits were paying for work ([credits and monthly limits](credits-and-monthly-limits.md#money-states-claude)), and the instant they stopped paying, if that was seen during the stop |
| Answer | The value, when it was given, or that the card was dismissed |

- **The table is permanent.** It is not in the retention job. Reason: later questions (how often,
  on which plan, what came of it) need months of it, and a row holds no content.
- **No old rows are copied in.** The record starts the day the build with it first runs. That
  instant is kept as a setting. History reads `over_quota` notification rows for blocks before
  it, as today, and the stop record from then on; the old rows leave on their own after 90 days.
  Reason: [no backfill](storage.md#store-observations-not-conclusions) — a notification row is
  not a stop row, and it says nothing of Spend control or of the end.

### Credits paying is not the same stop

On Claude, Over quota with usage credits paying means the limit is spent and work goes on, paid
for. The stop row is still written, because the limit was spent. It is shown as
`limit spent · continued on usage credits`, it is not counted as a time the developer was
stopped, and no answer is asked. If the credits stop paying during the same stop (their own
monthly limit is reached, or they are switched off), the row keeps that instant, and from then on
it is an ordinary stop: counted, and asked about.

## The answer

### The three answers

| Answer (stored value) | Means |
|---|---|
| `Waited` (`waited`) | Stopped using this tool until the reset. Nothing that had to be done was held up |
| `Switched tools` (`switched_tools`) | Carried on with another tool or another model |
| `Was blocked` (`was_blocked`) | Could not do work that needed doing |

- **Exactly one answer per stop, and it can be changed.** The row keeps the latest value and when
  it was given. An answer is the developer's statement; Kvotar never fills one in, guesses one
  from activity, or turns one into a duration.
- **How long someone was blocked is never derived from the time to reset.** A stop at 11 pm with
  a reset at 4 am held nobody up for five hours. Only the answer says whether work was held up.

### The card in the popover

- **Where.** On the stopped tool's tab, directly under the header and above the recommendation
  ([popover](popover.md#section-order)).
- **When.** From the first open after a stop starts, for the tool's newest stop without an
  answer, until it is answered, dismissed, or seven days have passed since the stop ended. An
  older unanswered stop gets no card; it stays answerable in History. No card for a stop that
  was already under way at first sight of it and has since ended, and none while credits are
  paying.
- **Copy.** Title `What happened when <Tool> stopped?`. Under it the stop's own line,
  `<date> · <width or Monthly> limit · <time>`. Three buttons in the order of the table above,
  and a close mark. One tap records the answer and replaces the card with `Recorded: <answer>.`
  and `Change` until the popover closes.
- **Dismissing** records that the card was dismissed and asks no more for that stop. The row in
  History still offers the answer.
- **It never interrupts.** No notification, no badge, no menu-bar change, no window of its own.

### The answer in History

- **Each Hard blocks row shows its answer** after the lockout: `· Waited`. A row without one
  shows `What happened?`, which offers the three answers. A row with one offers the other two.
- **The consequence card counts answers by name** and names the unanswered:
  `Of 5 stops: 2 waited, 1 switched tools, 1 was blocked, 1 not answered.` A stop that continued
  on usage credits is counted apart: `1 more continued on usage credits.`
- **Blocks from before the record began cannot be answered.** They are notification rows.
- **Hard blocks now reads the stop record,** so it lists Spend control stops, no longer depends
  on a notification switch, and its coverage note loses the sentence about **Notify me ▸ Over
  quota**. A Spend control row reads `Monthly` where a window row gives a width.

### What stays on the Mac

The stop record and the answers are stored only in the local database. Nothing sends them
anywhere. Until Questions for owner, item 2 is ruled, a diagnostics bundle does not include them.

## Usage credits spent are kept

- **The last usage-credits figure of each hour is kept permanently,** with its currency, beside
  the hourly quota summary ([storage](storage.md#the-retention-job)). It is the provider's own
  running figure for the month, not a sum Kvotar makes.
- **A month's spend is the last figure recorded in that calendar month** as the provider counts
  it. A month Kvotar did not watch to its end is partial and is labelled so. A month before the
  keeping began is unknown and shown as `—`, never as zero.
- **A cached figure is not kept as a reading.** Where the adapter filled the figure from its
  cache ([Claude account](claude-account.md)), the hour keeps nothing new.

## Past limit readings

### What is imported from Codex

- **Source.** Codex writes its limits on the token lines of its session logs: percent used,
  reset time and window width for the main window and, where present, the second one, and the
  plan. Kvotar already reads those lines for token counts
  ([local usage](local-usage.md#codex)); the import reads these fields too.
- **Once, at most 90 days back, and only for the time before Kvotar was watching.** The import
  runs once per install, after the launch backfill, behind a setting. It keeps readings older
  than the tool's first poll-side record and newer than 90 days before the import. Where Kvotar
  was watching, its own readings stand and nothing is imported.
- **An existing install runs it too,** at the first launch of the build that has it. An install
  that has watched a tool for 90 days or more imports nothing for it. A stretch inside the
  watched time when Kvotar was not running is not filled.
- **Stored apart.** Past readings go to their own permanent table and never into the tables that
  hold what Kvotar polled. Each row keeps the time on the line, the two windows as read, the
  plan, and the account where the file names one. Reason: History keeps two kinds of evidence
  with different reach apart ([History window](history.md#why-it-exists)); a third kind gets
  the same treatment.
- **No content is read.** The fields are numbers, a plan name and an account identifier. The
  rules on what is never decoded or stored are unchanged
  ([local usage](local-usage.md#what-is-never-decoded-or-stored)).
- **A reading whose reset keeps moving is dropped,** by the same test live Codex readings pass
  ([Codex account](codex-account.md)).
- **A percent above 100 is kept as read.** It counts as a run-out; only the drawing stops at
  100.
- **A model's own limit is kept apart from the account's,** by the limit's name on the line,
  also when both have the same width.
- **A window missing from a line is missing, not zero,** and a line with no account is kept with
  an empty account and enters no plan check.
- **Compressed logs are read like plain ones.** A log and its compressed copy are one file, and
  a line replayed into a forked session is one reading.

### What it feeds

- **The window fold reads past readings for the time before watching began,** so a new install
  shows earlier windows in Explore quota and counts them in the plan check. A window from Codex's
  logs is marked `From Codex's own records` wherever its detail shows.
- **Past readings come only from hours the developer was working,** or had the desktop app open.
  An idle stretch has none. A
  window is drawn from what was read and is marked partly seen by the fold's existing rule; no
  reading is invented between two sessions.
- **A past run-out is shown, not recorded as a stop.** A past window that reached 100 % is a
  run-out in Explore quota and in the plan check. It gets no row in the stop record and no
  answer, because Kvotar was not there.

### What is imported from the Claude desktop app

- **Source.** Where the Claude desktop app is installed and has been used, it keeps a file of its
  own limit readings: an instant, the organization the reading belongs to, and the percent used
  of the five-hour and the weekly limit. It keeps about a month of them, a reading every quarter
  of an hour while the app is open. Claude Code's session logs carry no percent used, no reset
  and no plan, so nothing is imported from them.
- **The same rules as for Codex:** once per install, also on an existing one, at most 90 days
  back, only for the time before Kvotar was watching, into the past-readings table with the
  source named, and nothing but numbers and the organization identifier read.
- **Only readings of the account Kvotar has proven are kept.** A reading whose organization is
  not the one of a known Claude account ([storage](storage.md#accounts)) is dropped.
- **The file gives no reset time and no plan.** A reading is placed in a window only where the
  window's bounds follow from resets Kvotar read itself; otherwise it is kept and placed in
  none. Every window drawn from these readings is partly seen. Such a window enters the plan
  check only where the plan of that time is known from Kvotar's own record.
- **Marked wherever its detail shows:** `From the Claude desktop app's records`.
- **Without the file,** wherever Claude's limit history starts later than its token history, the
  surface says: `Claude limit history starts <date>, when Kvotar began watching. Claude Code
  keeps no past limit readings.`

## The plan check

### Where it lives

A fifth mode of the History window, after Hard blocks: **`Plan check`**, subtitle `Check your
plan against your recorded limits`. One panel per tool; the provider control works as on the
other evidence modes. There is no notification, no popover line and no menu-bar sign for it.

Each panel answers two questions, side by side, from the developer's own record:
[Did limits get in the way?](#did-limits-get-in-the-way) and
[What did this plan cost?](#what-did-this-plan-cost) Neither waits for the other, and neither is
ranked above the other. A [comparison with another plan](#a-comparison-with-another-plan) is a
third, conditional part.

### The plan on record

- **The provider's plan fields are kept as read, with every reading.** The hourly quota summary
  and the stop row keep the plan word, the tier and seat fields where the provider sends them,
  which of Kvotar's sources gave them, and which limits came with that reading
  ([storage](storage.md#tables-by-purpose)). Today only a reduced plan word is kept, so two tiers
  the provider tells apart are stored as one.
- **The tier is unknown whenever the kept fields fit more than one row of the plan table.** A
  seat whose kind the fields do not state, a tier string with no multiplier, and a string the
  table has never seen are all unknown. So is an hour in which two sources named different
  plans: both names are kept, and neither is chosen.
- **An unknown tier shows the plan as the provider named it, and nothing priced.** No listed
  price, no break-even line and no comparison. The windows, the stops and the usage credits
  still show.
- **A plan observation dates what was read, not a contract.** The date a plan word first
  appeared is not shown as the day a subscription began.
- **A limit missing from one reading is not a change of plan.** The set of limits an account has
  changes only when the change holds, by the rule the plan change already follows
  ([History window](history.md#the-30-day-report)).

### The span

- **Up to 90 days, on the current plan and its current limits only.** The span starts at the
  latest of: 90 days ago, the first limit reading for the tool (polled or past), the last
  settled plan change ([History window](history.md#the-30-day-report)), and the last settled
  change in which limits the account has. The header names it:
  `Since <date> · <N> days on <Plan>`. Reason: the same plan word has come with different
  limits at different times, and windows from before such a change are not comparable.
- **Hours where the plan is unknown or disputed belong to no span.** Their windows are counted
  in the coverage line as not comparable and enter no line about a pattern.
- **This is not a period picker.** The other modes keep their 30 days. The plan check reads only
  permanent poll-side records, the stop record and past readings, so one header covers one
  reach.

### Coverage

- **One line says how much of the span was seen,** above both answers:
  `6 weekly windows: 4 seen to the end, 1 partly seen, 1 not seen.` It uses the window fold's
  own marks ([History window](history.md#the-quota-window-outcome-fold)).
- **Windows that were not seen stay in the count.** Leaving them out would make a thin record
  look complete.
- **What a reading proves is one-sided.** One reading at 100 % proves that window ran out. One
  reading at 90 % proves it reached at least 90 %. A low reading before a gap proves nothing
  about how high the window went, so a partly seen window counts toward a run-out or a
  near-limit figure it reached and toward no figure for staying low.
- **A past run-out from an imported reading counts as a run-out.** It never counts as a stop,
  and it says nothing about whether work was held up.

### Did limits get in the way

Facts, shown from the first day of the span. Each limit is reported on its own.

| Row | Content |
|---|---|
| Weekly windows | How many ran out, how many reached 90 % used (`10 % or less left`) without running out, and the highest percent used among those seen to the end |
| Short windows | The days on which the five-hour (or other short) limit stopped the tool, out of the days with any reading: `Five-hour limit: stopped on 3 of 21 days.` |
| Stops | The count of distinct stops and the answers by name, in the developer's own words: `You marked 2 stops Was blocked, 1 Waited; 1 not answered.` |
| Other limits | A model's own limit, a stop that continued on usage credits, and a Spend control stop are each counted apart and never added to the rows above |

- **A stop is counted once.** When the weekly and the short limit were spent together it is one
  stop, under the limit whose reset was latest ([state](state.md#blocks-are-episodes)).
- **An answer says what it says and no more.** `Waited` means nothing that had to be done was
  held up; `Switched tools` means work went on elsewhere; `Was blocked` means needed work was
  held up; no answer means only that the limit was spent.
- **Near the limit is shown as a count, never as a conclusion.** A week that ended at 95 % used
  may be a plan with room that was used well, or a developer who held back. The row says how
  many weeks came that close and, where the fold knows it, how long before the reset.
- **A line about a pattern waits for four comparable weekly windows:** windows of the span seen
  to the end. The one highlight is `10 % or less left in 3 of the last 4 weeks`, given when
  three of the last four comparable weekly windows reached 90 % used. Before the gate the rows
  above still show, and the highlight's place reads `A pattern needs 4 weeks seen to the end;
  <N> so far.`
- **Kvotar's own notifications are not evidence here.** Whether one fired depends on the
  switches, the caps and the pace rules ([notifications](notifications.md)), so the same use can
  produce different counts.
- **A larger plan is named only where the plan table shows it raises the limit that caused the
  stops.** It is named as a fact about that plan (`<Plan> has no five-hour limit.`), with its
  source, and never as an instruction.

### The held-back question

- **One optional question on the panel,** under the first answer, at any level of use:
  `In this period, did you put off work, or switch tools or models, to save your allowance?`
  with `Yes`, `No` and `Not sure`. It can be skipped and changed.
- **It is asked about the span on screen, when the developer is looking at it.** No
  notification, no card in the popover, no weekly prompt.
- **The answer is kept with the span it was given for,** the tool and account, and the instant.
  It is the developer's recollection and is shown as such: `You said you held back in this
  period.` With no answer, nothing is shown and nothing is assumed.
- **`Yes` withholds every comparison with a smaller plan** for that span.
- **It stays on the Mac,** under the same rule as the stop answers
  ([What stays on the Mac](#what-stays-on-the-mac)).

### What did this plan cost

| Row | Content |
|---|---|
| The plan | Its name and listed monthly price, with `Listed monthly price, before tax.`; for an unknown tier the provider's own name and `—` |
| Usage credits | Spent per calendar month, in the account's currency; `—` where unknown; a partial month labelled so |
| The next plan | Its listed price, the difference, and the break-even line below |

- **The break-even line states arithmetic, not an outcome.** With a plan at $20, usage credits
  of $95 in a month and the next plan at $100:
  `<Next plan> is listed at $80 more a month. It would have cost less only if it avoided more
  than $80 of the $95 in usage credits.` Kvotar never says the next plan would have covered the
  work.
- **Every figure names what it is.** The month, the currency, that the price is a listed price,
  and whether the credits figure is a charge, metered use or a promotional balance
  ([credits and monthly limits](credits-and-monthly-limits.md)).
- **A figure for the whole organization is never added to one seat's price.** Where usage
  credits are a pool the organization pays, the figure is shown apart with who pays it, and no
  break-even line is given.
- **No currency is converted.** Where the plan's price and the credits are in different
  currencies, both are shown and no break-even line is given.
- **A partial month, or a month with no kept figure, gets no break-even line.** Its parts are
  shown separately.

Unknown is `—`, known empty is `None` or `0`; the rules of
[display semantics](display-semantics.md#unknown-missing-and-stale) apply.

### The plan table

- **One bundled file is the only source of plans,** loaded at start like the price table
  ([estimated value](estimated-value.md#the-price-table)). No remote fetch. This page does not
  copy its figures.
- **A plan row** holds the provider fields that identify the plan (the plan word and, where the
  provider sends them, the tier and seat), the display name, the listed monthly price and
  currency, the dates between which that price and those limits applied, whether the developer
  or an administrator chooses it, the kinds of limit it has, and the models it includes without
  usage credits.
- **A comparison row** holds two plans of one provider, the window kind (short or weekly), the
  published ratio between their allowances, the address of the provider's page that states it,
  and the date it was checked.
- **A ratio is entered only where the provider publishes it for that window kind and both plans
  have that kind of limit.** Where the provider publishes nothing there is no row.
- **A price or a ratio that cannot be tied to the provider's own field values stays empty.** A
  plan whose price is empty is shown as an unknown tier is: named, not priced.
- **The table carries a version and a checked date,** shown in the History footer beside the
  price table's. A test fails when the date is more than 90 days old, as for prices.
- **A ratio is never turned into a size.** Copy may say that one plan allows a published multiple
  of another and name the source. It never states how much work an allowance is; that rule of
  the History window is unchanged.

### A comparison with another plan

- **The plan check never says a smaller plan would have been enough.** It may show a scaled
  line, one per window kind, and only when all of these hold: a comparison row for that window
  kind; four comparable windows of that kind in the span; no usage credits spent in the span;
  and the held-back question not answered `Yes`.
- **The scaled line** gives the highest percent used among windows seen to the end, and that
  figure multiplied by the published ratio:
  `Highest weekly use: 12 % on <Plan>. By <provider>'s published ratio that is about 60 % of
  <Smaller plan>'s weekly allowance.` followed by
  `Scaled from your own readings by <provider>'s published ratio (<date>).`
- **Where the smaller plan pays for a model from usage credits that this plan includes,** the
  line adds `<Model> is paid from usage credits on <Smaller plan>.` Local logs cannot show that
  the account never used that model elsewhere, so the caveat is always given.
- **Where the two plans do not have the same kinds of limit,** only the kinds both have get a
  line, and the panel says which limit the other plan adds or lacks.
- **A plan an administrator chooses** (a Team, Business or Enterprise seat) gets the same facts
  and lines, with one added line: `This seat is managed by your organization.`

### Voice

- **Data voice only.** The plan check states what was recorded. It gives no imperative, names no
  saving in a headline, and never says a provider changed an allowance.
- **Elsewhere counts.** The percentages are the provider's, so they include use Kvotar did not
  see locally. The plan check does not split them.

### What the plan check never does

- Give one overall verdict, or rank the two answers.
- Say that a plan fits, or that a smaller one would have.
- Advise across tools (close to the limit on one, idle on the other).
- Compare with a plan of another provider, or with paying by the token.
- Use the estimated token value as a cost. It may appear as the existing labelled figure and is
  never set against a plan's price.
- Fill a gap in the record with an assumption.

## How it lands

One issue, one branch, one pull request. The branch carries this page and the code, and merges
when both parts below are built, so the main branch never holds half of this work. A release
follows the merge. The main branch is merged into the branch while the work runs.

| Part | Contains | Pages it rewrites |
|---|---|---|
| **A. The stop record and the answer** | The stop table, the kept usage credits and the plan fields kept as read (one migration), the state engine's write, the popover card, Hard blocks reading the record, the answer on its rows and in the consequence card | This page (the first three parts); [state](state.md), [storage](storage.md), [popover](popover.md), [History window](history.md), [notifications](notifications.md) (the Known-gaps row on the switch) |
| **B. Past readings and the plan check** | The two imports and their table (one migration), the fold reading past readings, the plan table and its tests, the Plan check mode with its two answers, the coverage line and the held-back question | This page (the rest); [local usage](local-usage.md), [storage](storage.md), [History window](history.md), [estimated value](estimated-value.md) (the footer) |

A is built first, because B's facts table reads the stop record and the kept usage credits. The
record itself only grows from the day the release ships.

## Left out, on purpose

- **A report to anyone else.** Nothing here is sent or exported.
- **Pausing or stopping a session.** Kvotar still never acts on a session
  ([product scope](product-scope.md#what-kvotar-is-not)).
- **A notification from the plan check,** or a plan check that runs in the background and speaks
  up.
- **Importing Claude Code's refusal lines as past stops.** They exist only where a request was
  refused, a few days in several months, and carry no reading.
- **A period picker** for the other History modes.
- **Asking the developer for their real price or tier.** A developer could confirm both from
  their bill and unlock the priced rows for an unknown tier. Not in this work.

## Rejected alternatives

- **Keeping notification rows as the record of blocks,** with the answer attached to them. No
  migration for the record, but a stop is still lost while the switch is off, a Spend control
  stop is never recorded, and the rows are deleted after 90 days.
- **Answer buttons on the Over quota banner.** More answers collected, but the question arrives
  before the developer knows the answer, and it would end the one-action rule for notifications.
- **Deriving blocked time from the time to reset,** or guessing an answer from local activity.
  The first overstates it; the second claims to know what the developer did.
- **Writing past readings into the polled series.** One table would then hold two kinds of
  evidence, and every reader would have to tell them apart.
- **A plan check from money facts only.** It would say nothing about the limits, which are the
  reason most developers look.
- **A plan check that scales by an assumed ratio** where the provider publishes none.
- **One verdict per tool, the first rule that matches.** Simple to read, but a developer who was
  stopped and also overpaid in usage credits would see only one of the two, and the catch-all
  `This plan fits what was recorded` turned a thin record into a claim.
- **A verdict that a smaller plan would likely have fit.** Low readings do not show room to
  spare: the developer may have paced their work, a partly seen window can hide its peak, and
  the smaller plan may charge for a model this one includes.
- **A verdict `You use nearly all of this plan` at a fixed percent.** The count of weeks that
  came close says the same without drawing a conclusion from it.
- **Counting Kvotar's own low-quota notifications as evidence of holding back.** They depend on
  settings and pace rules, and a notification says nothing about work not done.
- **Asking the held-back question every week,** by a card or a notification. It interrupts, and
  it misses the developer who budgets by other means.
- **Stating that the next plan up would have cost less.** The price difference is known; whether
  the larger plan would have covered the work is not.

## Known gaps

Everything on this page is a gap until the branch merges.

| Gap | Today | Proposed |
|---|---|---|
| No independent record of stops | A block is an `over_quota` notification row; none is written with the group off, and Spend control never is | Part A (Decided 1) |
| Nobody is asked what happened | No answer exists | Part A (Decided 2) |
| Usage credits spent are not kept | The figure is in rows deleted after two hours | Part A (Decided 5) |
| Codex's past limit readings are not read | The parser takes token counts from those lines and ignores the limits beside them | Part B (Decided 4) |
| The Claude desktop app's past readings are not read | The file is not opened | Part B (Decided 4) |
| Placing a reading that has no reset time | No rule has been tried on real data | Before Part B is built, replay the placement over the maintainer's own file against the windows Kvotar recorded for the same days; if it cannot be placed reliably, the readings show as points and enter no window |
| No plan check, no plan table | History makes no claim about plans | Part B (Decided 3, 6, 7) |
| The plan is kept as a reduced word | The Claude adapter stores `max` for every tier whose name contains it and keeps no seat kind; an hour keeps one plan word | Part A keeps the provider's fields as read, with their source (Decided 8) |
| Two sources can name different plans | One of them is stored, and a run of such hours is recorded as plan changes | Part A keeps both names; the plan check treats those hours as unknown (Decided 8) |
| The thresholds are untested | Starting values | Before the branch merges, replay the pattern rules over the maintainer's own database and one fixture per line; report how often each line would have shown, and settle windows against 28 days (Questions for owner, item 1) |
| The published prices and ratios are unverified | The table does not exist | Part B fills it from the providers' pages on the day, with each address and date in the row; a row that cannot be tied to the provider's field values stays empty |

## Code and tests

None yet. Each part adds its symbols and tests here.
