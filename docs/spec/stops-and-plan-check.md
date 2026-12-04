---
summary: The agreed rules for three things that are not built yet — Kvotar's own record of each time a limit stopped a tool, with the developer's one-tap answer about what happened next; the one-time import of the past limit readings Codex keeps in its own session logs; and the plan check, which sets the recorded run-outs and usage credits against the provider's other plans.
read_when: Building or changing the stop record, the answer card in the popover or the answer on a Hard blocks row, the keeping of usage credits spent, the import of Codex's past limit readings, the bundled plan table, the Plan check mode of the History window, or any copy that compares one plan with another.
---

# Stops, past readings and the plan check

## Questions for owner

1. **The plan check's thresholds are starting values.** Four completed weeks before a verdict, two
   run-out weeks in four for *too small*, 80 % as the scaled ceiling for *a smaller plan would
   likely have fit* ([The verdicts](#the-verdicts)). Confirm or change them after the replay named
   in *Known gaps*, before the branch merges.
2. **Does a diagnostics bundle carry the stop record and its answers?** This page says no until
   ruled ([What stays on the Mac](#what-stays-on-the-mac)). A bundle with them would help a tester
   report a wrong stop; the answer is the developer's own statement about their work.

## Decided

The maintainer ruled on these on 2026-12-04. **None of it is built.** The code changes are the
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
   worded as likely, only where the provider publishes how the two plans compare.
4. **Codex's past limit readings are imported once from its own session logs.** Claude Code's
   logs hold no limit readings, and the page says so rather than showing an empty chart.
5. **Usage credits spent are kept.** Today the figure lives only in rows deleted after two hours
   ([storage](storage.md#tables-by-purpose)). The plan check needs it by calendar month.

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
| **Past reading** | A limit reading Codex wrote into its own session log before Kvotar was watching |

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
| Plan | The plan on the account when the stop began |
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

## Codex's past limit readings

### What is imported

- **Source.** Codex writes its limits on the token lines of its session logs: percent used,
  reset time and window width for the main window and, where present, the second one, and the
  plan. Kvotar already reads those lines for token counts
  ([local usage](local-usage.md#codex)); the import reads these fields too.
- **Once, at most 90 days back, and only for the time before Kvotar was watching.** The import
  runs once per install, after the launch backfill, behind a setting. It keeps readings older
  than the tool's first poll-side record and newer than 90 days before the import. Where Kvotar
  was watching, its own readings stand and nothing is imported.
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

### What it feeds

- **The window fold reads past readings for the time before watching began,** so a new install
  shows Codex's earlier windows in Explore quota and counts them in the plan check. Such a window
  is marked `From Codex's own records` wherever its detail shows.
- **Past readings come only from hours the developer was working.** An idle stretch has none. A
  window is drawn from what was read and is marked partly seen by the fold's existing rule; no
  reading is invented between two sessions.
- **A past run-out is shown, not recorded as a stop.** A past window that reached 100 % is a
  run-out in Explore quota and in the plan check. It gets no row in the stop record and no
  answer, because Kvotar was not there.

### Claude

Nothing is imported for Claude. Claude Code's session logs carry no percent used, no reset and no
plan. Wherever Claude's limit history starts later than its token history, the surface says:
`Claude limit history starts <date>, when Kvotar began watching. Claude Code keeps no past limit
readings.`

## The plan check

### Where it lives

A fifth mode of the History window, after Hard blocks: **`Plan check`**, subtitle `Check your
plan against your recorded limits`. One panel per tool; the provider control works as on the
other evidence modes. There is no notification, no popover line and no menu-bar sign for it.

### The span

- **Up to 90 days, on the current plan only.** The span starts at the latest of: 90 days ago,
  the first limit reading for the tool (polled or past), and the last settled plan change
  ([History window](history.md#the-30-day-report)). The header names it:
  `Since <date> · <N> days on <Plan>`.
- **This is not a period picker.** The other modes keep their 30 days. The plan check reads only
  permanent poll-side records, the stop record and past readings, so one header covers one
  reach.

### What it always shows

Facts from the developer's own record, per tool, with no claim attached:

| Row | Content |
|---|---|
| Weekly windows | How many completed, how many ran out, and the highest percent used among those that did not |
| Short windows | The same three figures for the five-hour (or other short) window |
| Stops | The count, and the answers by name |
| Usage credits | Spent per calendar month, in the account's currency; `—` where unknown |
| The plan | Its name and listed monthly price, with `Listed monthly price, before tax.` |

Unknown is `—`, known empty is `None` or `0`; the rules of
[display semantics](display-semantics.md#unknown-missing-and-stale) apply.

### The plan table

- **One bundled file is the only source of plans,** loaded at start like the price table
  ([estimated value](estimated-value.md#the-price-table)). No remote fetch. This page does not
  copy its figures.
- **A plan row** holds the plan string as the provider reports it, the display name, the listed
  monthly price and currency, whether the developer or an administrator chooses it, and the
  models it includes without usage credits.
- **A comparison row** holds two plans of one provider, the window kind (short or weekly), the
  published ratio between their allowances, the address of the provider's page that states it,
  and the date it was checked.
- **A ratio is entered only where the provider publishes it for that window kind and both plans
  include the same models.** Where the provider publishes nothing, or one plan pays for a model
  from usage credits that the other includes, there is no row and the scaled reading says
  nothing about that pair.
- **The table carries a version and a checked date,** shown in the History footer beside the
  price table's. A test fails when the date is more than 90 days old, as for prices.
- **A ratio is never turned into a size.** Copy may say that one plan allows a published multiple
  of another and name the source. It never states how much work an allowance is; that rule of
  the History window is unchanged.

### The verdicts

One verdict per tool, the first that matches. The thresholds are starting values (Questions for
owner, item 1).

| Verdict | Shown when | Kind |
|---|---|---|
| `Not enough history yet` | Fewer than four completed weekly windows in the span (for an account with no weekly limit: fewer than 28 days) | — |
| `No comparison for this plan` | The plan is not in the table, or has no neighbour in it | — |
| `The next plan up would have cost less` | In two of the last three complete calendar months, the plan's price plus usage credits spent was more than the next plan's price, both in one currency | Money fact |
| `This plan is too small for your weeks` | The weekly window ran out in two or more of the last four completed weeks | Fact |
| `A smaller plan would likely have fit` | A comparison row exists for every window kind the account has, and in every completed window of the span the percent used, multiplied by the ratio to the next plan down, stays under 80 %, with no usage credits spent | Scaled reading |
| `This plan fits what was recorded` | None of the above | Fact |

- **Each verdict shows its evidence beside it:** the months and amounts, the weeks, or the ratio
  with its source and checked date. A scaled reading always carries the word `likely` and the
  line `Scaled from your own readings by <provider>'s published ratio (<date>).`
- **No currency is converted.** Where the plan's price and the credits are in different
  currencies, both figures are shown and the money verdict is not given.
- **A plan an administrator chooses** (a Team, Business or Enterprise seat) gets the same facts
  and verdicts, with one added line: `This seat is managed by your organization.`
- **Data voice only.** The plan check states what was recorded and what it implies. It gives no
  imperative, names no saving in a headline, and never says a provider changed an allowance.
- **Elsewhere counts.** The percentages are the provider's, so they include use Kvotar did not
  see locally. The plan check does not split them.

### What the plan check never does

- Advise across tools (close to the limit on one, idle on the other).
- Compare with a plan of another provider, or with paying by the token.
- Use the estimated token value as a cost. It may appear as the existing labelled figure and is
  never set against a plan's price.
- Speak before its gate, or fill a gap in the record with an assumption.

## How it lands

One issue, one branch, one pull request. The branch carries this page and the code, and merges
when both parts below are built, so the main branch never holds half of this work. A release
follows the merge. The main branch is merged into the branch while the work runs.

| Part | Contains | Pages it rewrites |
|---|---|---|
| **A. The stop record and the answer** | The stop table and the kept usage credits (one migration), the state engine's write, the popover card, Hard blocks reading the record, the answer on its rows and in the consequence card | This page (the first three parts); [state](state.md), [storage](storage.md), [popover](popover.md), [History window](history.md), [notifications](notifications.md) (the Known-gaps row on the switch) |
| **B. Past readings and the plan check** | The import and its table (one migration), the fold reading past readings, the plan table and its tests, the Plan check mode | This page (the rest); [local usage](local-usage.md), [storage](storage.md), [History window](history.md), [estimated value](estimated-value.md) (the footer) |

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
- **A plan check from money facts only.** It could never say that a smaller plan would have
  been enough.
- **A plan check that scales by an assumed ratio** where the provider publishes none.

## Known gaps

Everything on this page is a gap until the branch merges.

| Gap | Today | Proposed |
|---|---|---|
| No independent record of stops | A block is an `over_quota` notification row; none is written with the group off, and Spend control never is | Part A (Decided 1) |
| Nobody is asked what happened | No answer exists | Part A (Decided 2) |
| Usage credits spent are not kept | The figure is in rows deleted after two hours | Part A (Decided 5) |
| Codex's past limit readings are not read | The parser takes token counts from those lines and ignores the limits beside them | Part B (Decided 4) |
| No plan check, no plan table | History makes no claim about plans | Part B (Decided 3) |
| The thresholds are untested | Starting values | Before the branch merges, replay the verdict rules over the maintainer's own database and one fixture per verdict; report how often each verdict would have shown and changed (Questions for owner, item 1) |
| The published ratios are unverified | The table does not exist | Part B fills it from the providers' pages on the day, with each address and date in the row |

## Code and tests

None yet. Each part adds its symbols and tests here.
