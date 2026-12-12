---
summary: The agreed rules for the popover's `USAGE BREAKDOWN` section, which replaced `LOCAL ACTIVITY · TODAY` (built: the project view, Claude's product view, Codex's weekly history read and its finished-week view) — its period steps and which one opens, the two views (by product, from the provider; by project, from this Mac), where the Elsewhere estimate moves, what Kvotar saves of Claude's weekly split and of Codex's finished weeks, the one new provider request (Codex's weekly history) with its account binding, timing and refusals, the hover cards, and the hidden off switch.
read_when: Building or changing the Usage breakdown section, its period switch or its view switch; the period-aware local report by project; where the Elsewhere estimate is shown; decoding or saving Claude's `seven_day_breakdown`; the record of weekly windows and their two ends; the Codex weekly history read, its account binding, its timing, its refusal handling or its diagnostics routing; the section's hover cards; the `usage_breakdown_products_enabled` setting.
---

# Usage breakdown

## Questions for owner

None.

## Decided

The maintainer ruled on items 1 to 12 on 2026-12-06, on items 13 to 22 on 2026-12-07, and on
item 32 on 2026-12-08. **All seven steps, A to G, are built,** on one branch, in the steps of
[How it lands](#how-it-lands).

1. **The section is titled `Usage breakdown` and leads with the product.** It replaces
   `LOCAL ACTIVITY · TODAY`. A layout in two sub-sections, "On this Mac" and "Other activity",
   was dropped.
2. **The header says nothing about where usage came from.** The `Not seen locally` header fact
   goes, on windowed and monthly heroes alike; its estimate moves into the section as the
   `Elsewhere` row. Reason: the line took room in the header and gave little.
3. **No new unit.** Percent of the limit, tokens, and money or credits. An invented "points"
   unit was rejected.
4. **Whole percents** for the total and the product rows, OpenAI's figures included. Burn rates
   keep their decimals.
5. **A period step exists only if the account has that window.**
6. **The section opens on the period of the limit the header leads with.** Choosing another
   period changes only the section.
7. **The popover shows rows only.** Explanations, sources and the rounding note live in hover
   cards.
8. **The Elsewhere row names its unit on the row:** `Elsewhere` · `≈4% of limit (est.)`.
9. **Two views, `By product | By project`.** Nothing is collapsible.
10. **Estimated value stays a separate section.**
11. **The first version** has: Claude by product and by project; Codex by project in every
    period, and by product for a finished week. It has no month view except on an account with
    a real monthly limit, no split of Codex's current week, and no Claude launcher rows. Codex's
    app rows stay.
12. **Codex's history is bound to an account by a narrow exception**
    ([Whose history it is](#whose-history-it-is)). Its reply names no user and no workspace.
13. **One hidden off switch covers both providers' product views**
    ([The off switch](#the-off-switch)).
14. **The section title carries a hover card,** as the one exception to "section titles are
    never explainable" ([explanations](explanations.md#where-each-element-is-drawn)). Reason:
    the summary line below it already has its own card.
15. **Codex's history replies stay out of extended diagnostics capture** in the first version
    ([Diagnostics](#diagnostics)).
16. **The top five projects show in every period,** `Today` included.
17. **The hover wording in [Hover cards](#hover-cards) is approved,** in plain words, the same in
    both tabs. The monthly title card and the monthly Elsewhere card replace the longer wording
    of 2026-12-06.
18. **Codex's products get the names in [By product](#by-product).** A key with no name there is
    shown as sent. Reason: under `Other`, two new products would merge into one row.
19. **No 5-hour step without a five-hour window in the reading.** A Claude account between
    sessions opens on `Today`; the recap of the last ended window
    ([local usage](local-usage.md#from-requests-to-figures)) is not carried over. Reason: one
    rule for every step, and no step whose period is already over.
20. **Saved splits and saved Codex weeks are kept permanently,** like every table the retention
    job does not name ([storage](storage.md#permanent-means-permanent)): a few rows per week, no
    content.
21. **A Codex period can be replaced until its `accounting_complete` flag is true.** After that
    Kvotar stops asking for it and never replaces it. One reply is the whole evidence (Known
    gaps).
22. **A period the reader chose is remembered per tab for the session,** like the view choice.
23. **With no adjoining record of the previous window, `Last week` is the seven days before
    `This week` starts, and its title shows the dates** (maintainer, 2026-12-07). Reason: an
    empty step for the first week after an update tells the reader nothing, and the local
    requests are already stored.
24. **The age on the live total's card keeps the approved wording,** "Reported by Anthropic 2
    minutes ago.", spelled out, not the short `2m ago` form (maintainer, 2026-12-07).
25. **Ages and the saved line use Anthropic's own time,** the split's `as_of`. When Anthropic
    sent no time, the age is left out; the time Kvotar received the reply is never shown in its
    place (maintainer, 2026-12-07).
26. **A `Claude Code` row opens the card that explains the value on screen:** the `<1%` card or
    the not-reported card when its value is one of those, the "every computer" card only beside
    an ordinary value (maintainer, 2026-12-07).
27. **The off switch is turned off and on with one `sqlite3` line,** documented on this page
    only, with its audit row, and rehearsed on a synthetic database. A running app picks the
    change up at its next poll or when the popover opens (maintainer, 2026-12-07;
    [The off switch](#the-off-switch)).
28. **Codex's current week has no product line** (maintainer, 2026-12-07). On the Codex tab
    `This week` shows projects only, for every account: no line, no link, no switch. Reason:
    nothing can be shown there until the week ends.
29. **A view switch segment's click has one job, switching the view** (maintainer,
    2026-12-07). A click on `By project` or `By product` only selects the view and pins
    nothing; the `By project` and `By product` cards show on hover only. Pinning on rows, the total, the bar and
    the heading is unchanged. Reason: in the real popover a click that also opened a card read
    as two actions for one click.
30. **One clock style per screen** (maintainer, 2026-12-07). The product view's times, the
    total line (`split as of Mon 7 Dec, 8:43 pm`) and every time in the cards E-27 to E-30
    (`Tue 10 Nov, 2:03 am`, `1:58 pm on Wed 11 Nov`), use the popover's clock (`Fmt.clock`),
    not the Mac's 12/24-hour setting. Reason: `20:43` under a header that says `8:43 pm` read
    as two clocks. Following the Mac's setting everywhere stays the
    [display semantics](display-semantics.md#known-gaps) gap for its Decided 1.
31. **The dated view and its link are dropped** (maintainer, 2026-12-07). On the Codex tab
    `This week` shows projects only, and a saved report that matches no recorded window is kept
    and not shown. Reason: the link served a rare case at the cost of a whole screen; it can come
    back as its own item. Decided 11 stays true.
32. **Codex's `Last week` is the previous week as OpenAI defines it** (maintainer,
    2026-12-08): the newest finished week Kvotar knows of, from its own record of weekly
    windows or from OpenAI's saved report, even when a gap separates it from `This week`.
    Its projects are counted over that week's own dates, and the view switch appears when
    OpenAI's saved report covers it. With neither a record nor a report of it, the assumed
    seven days stay. Claude is unchanged. Reason: a Codex week starts at the first use
    after the previous one ends, so its weeks rarely adjoin; under the adjoining rule the
    finished-week view practically never appeared, the assumed dates named a week OpenAI
    never had, and the history request was asked for every day. This replaces, for Codex,
    the adjoining rule in [Weeks and their two ends](#weeks-and-their-two-ends), Decided 23,
    and the clause of Decided 31 that a report matching no recorded window is not shown.

Defaults taken while building step E, where the rules above were silent:

- **A setting read that fails hides the product views** until the next read that succeeds,
  whatever the last value was. Absent is on, the literal `false` is off, every other value is
  on. One value for the whole app, applied to both tabs at once; products are resolved whatever
  it is, so turning it on needs no new reading.
- **While a reading's spans are unknown or expired** the section shows its loading line and no
  view switch.
- **Codex's `Last week` no-split line lands in step E, with no link,** and Codex's cards for a
  coding-agent row and a `— not reported` row are written; step F draws them.
- **Chip and bar colours follow the row's position** in a fixed palette with none of the status
  colours.
- **Superseded by Decided 29: the `By project` button kept click-to-pin.** Its click now only
  selects; its card peeks on hover.
- **A split with no provider time** reads `46% used · saved split`, and its card drops the
  "as of" sentence; the live card drops its "Reported … ago" sentence.
- **Rows with no weekly total keep the rows, the bar and the switch;** the total line and its
  card, which both state the total, are left out. No total is computed.
- **A missing figure and an unusable one stay distinct.** Missing reads `— not reported` with
  its card; a figure that is not finite or is negative reads `—` with no card and no bar
  segment. Any other figure is printed as sent, however large; the bar is clamped to itself.
- **A Claude figure above zero that rounds to zero** reads `<1%` without the `<1%` card, whose
  sentence is only for a reported zero beside a usage share above zero.
- **An ambiguous reset or a failed lookup** draws no product view and no no-split line; only a
  failed read is tried again, at the next read request.

Defaults taken while building step F, where the rules above were silent:

- **Without a binding, Codex products stay hidden,** also when weeks are saved for that account:
  a reading the adapter did not prove in this launch, and every reading restored at launch,
  shows `Last week` as projects with no switch and no line, until a proven reading publishes.
- **A saved week is shown from the next published reading.** A history save never reaches the
  reading on screen: a product retry is not started, or is dropped, once a history outcome is
  being written or was written since that reading was published. Since step G this holds for
  Codex's `Last week` as a whole: its dates, projects and figures change together, with the
  next published reading.
- **A Codex week whose total is missing, or with no `surface` group,** reads
  `No breakdown for last week.`, with no rows and no switch (`ProductSplit.codexLastWeek`).
- **The Codex total's dates are dates only:** `week ending 11 Nov`, `with data up to 12 Nov`
  (`d MMM`, the Mac's time zone). Only the shown values carry no time of day, so Decided 30
  does not apply.
- **A history 429 with a zero or absent `Retry-After`** waits 120 seconds plus a jitter of up to
  5 seconds, with the refused-recently floor and no stored hold; a non-zero value takes the
  shared policy's own wait and hold, from the refusal's time. Either wait replaces the ordinary
  poll's time, also when it ends sooner.
- **A refusal kept from before a relaunch** counts sign-in changes from the launch: a change
  Kvotar sees while running lifts it, one made while Kvotar was closed does not. Only the
  reading that proved the account can lift it: the change count is captured with that reading
  and carried in its binding (`CodexHistoryProof`), so a step that waits while another sign-in
  is proven lifts nothing.
- **The stored attempt time and the "no report" expiry are rounded up** to the next whole
  second, so neither limit ends early.
- **The request has a hard deadline:** the earlier of 10 seconds and the ordinary poll's due
  time. A poll already due sends nothing, and the day's attempt stays spent.

Provisional until the maintainer's look at the running app (coordinator ruling, 2026-12-07):

- **An age under one minute** on the live total's card reads in seconds ("Reported by Anthropic
  30 seconds ago."), as the summary card's age line does.
- **A usage share above zero that rounds to zero** reads `<1%` in the `<1%` card.
- **The view switch's VoiceOver label** is `View`, like the period switch's `Period`.

## About this page

This page is the agreed specification for work that is **built**: all six steps of
[How it lands](#how-it-lands). Each step rewrote the pages named for it, with the code, and
moved its rows out of *Known gaps*.

Every figure, date and project name in the examples is invented.

What this page does **not** own:

| Topic | Page |
|---|---|
| The popover frame and where the section sits in the section order | [popover](popover.md#section-order) |
| Which limit leads the header, and the header's other fact, `Quota burn` | [account summary](account-summary.md#which-limit-is-the-hero) |
| Percent left versus used, rounding, placeholders, the copy rule | [Display semantics](display-semantics.md) |
| Hover-card behaviour: peek, pin, placement, the 45-word limit | [explanations](explanations.md#the-gesture-grammar) |
| What a window, a reset and an early reset are | [Quota readings](quota-readings.md#the-vocabulary) |
| Reading session logs, counting tokens, which account a session belongs to, how the Elsewhere estimate is computed | [Local usage](local-usage.md) |
| The monthly split behind the monthly Elsewhere amount | [Credits and monthly limits](credits-and-monthly-limits.md#the-monthly-attribution-split) |
| The estimated value section | [Estimated value](estimated-value.md) |
| Claude's and Codex's ordinary readings | [Claude account](claude-account.md), [Codex account](codex-account.md) |
| Cadence, holds and refusals of the ordinary poll | [Polling](polling.md) |
| Tables, migrations, the settings table | [Storage](storage.md) |

## Terms used here

| Term | Meaning |
|---|---|
| **Period** | One step of the section's switch: `5-hour`, `Today`, `This week`, `Last week`, `This month` |
| **Split** | A provider's own division of a weekly limit's use by product |
| **Product** | One row of a split, as the provider names it: `Claude Code`, `Cowork`, `Chats`; Codex's `cli`, `work_web` and others |
| **Weekly window** | The account's window that is a week wide by its reported width, in either slot; a secondary window that reports no width counts as a week, the fallback on [quota readings](quota-readings.md#the-vocabulary). A window of any other width is not weekly |
| **Scheduled end** | The reset time the provider reported for a window |
| **Observed end** | The moment Kvotar first saw that window replaced, when that was before its scheduled end. A window never seen cut short ended at its scheduled end |
| **Saved split** | The latest valid split Kvotar kept for one account and one weekly window |

## The section

`USAGE BREAKDOWN · <PERIOD>` sits where `LOCAL ACTIVITY · TODAY` used to, in both tabs, and is
always drawn. Top to bottom: the title, the period switch, the view switch where it applies, then
the rows of the chosen view.

**The steps come from the reading, never from the tab or the plan name:**

| Step | Exists when | Covers |
|---|---|---|
| `5-hour` | The reading carries a five-hour window, started or not: a primary that reports a five-hour width. A primary with no reported width is not one (the header names it `Window`) | From the window's start to now. A window that has not started has no start: nothing is queried, and the view shows the nothing-recorded line with no Elsewhere row |
| `Today` | Always | Local midnight to now ([local usage](local-usage.md#todays-local-report)) |
| `This week` | The reading carries a weekly window | From the weekly window's start to now |
| `Last week` | The reading carries a weekly window | The weekly window before it, from its start to its end; with no adjoining record of it, the seven days that end where `This week` starts ([Weeks and their two ends](#weeks-and-their-two-ends)); Codex: the newest finished week Kvotar knows of (Decided 32) |
| `This month` | The reading carries a monthly limit ([credits](credits-and-monthly-limits.md#which-account-shows-what)) | From the cycle's start to now |

- **A Team seat with windows and a spend cap has no `This month` step.** Its cap is the
  organisation's usage credits, not a monthly quota; the credits card stays where it is.
- **The cycle's start** is the monthly limit's own: the next reset less one calendar month, in
  UTC (`MonthlyLimit.cycleStart`). The rolling 30-day value keeps its own span.
- **The title names the period** (`USAGE BREAKDOWN · THIS WEEK`), and adds the dates when a
  weekly window was shorter than seven days (`USAGE BREAKDOWN · LAST WEEK · 3–4 NOV`). An
  assumed `Last week` always shows its dates, in the same format
  (`USAGE BREAKDOWN · LAST WEEK · 27 NOV–4 DEC`), the last date being the last day inside it:
  no record says the provider's window ran there. A Codex `Last week` that ends more than 60
  seconds before `This week` starts also shows its dates
  (`USAGE BREAKDOWN · LAST WEEK · 25 NOV–2 DEC`): a gap lies between the two weeks
  (Decided 32). Every Codex `Last week` that shows dates, adjoining or not and whether or not
  `This week`'s start is known, finds its last date as an assumed week does: the title's last
  date is the last day the week counts a request on. The product line's `week ending` is the
  provider's end date as it stands, so for a week that ends exactly at local midnight the
  title ends on the day before while `week ending` names the midnight's day. The dates come from the account's windows, so
  they stay when the local read fails. They are drawn quieter than the name: after it, with the
  ` · ` before them, a little smaller, in regular weight and the muted text colour, on the same
  baseline; the name keeps the title's style. VoiceOver reads the whole title, dates included.
  The formatter supplies the name and the dates apart (`LocalActivitySection.titleName`,
  `titleDates`), so the view builds no copy.
- **The steps follow the windows the header draws**, after a window past its reset is dropped
  ([quota readings](quota-readings.md)): once the five-hour window has reset the `5-hour` step
  goes, on the next render, until a reading brings the new window.
- **A week-wide primary with no usable reset**, and no started weekly beside it, keeps both week
  steps; their figures are unavailable, since nothing establishes either week's bounds.
- **Every reading on screen carries its own spans.** Each new reading (a poll, a launch
  restore) has every period's span resolved for that reading alone, with its own poll time and
  the record as it is after that poll's write attempt, and reaches the screen with them. A span
  resolved for another reading is never used, even when the two readings have identical values.
  When one of the reading's windows passes its reset, its spans are resolved again, from that
  reading's own values, never from a poll still on its way to the screen. The outcome stays
  what the resolver found: a span (an assumed `Last week` included), not started, bounds nobody
  can know, or a failed lookup (unavailable figures). A failed lookup is not retried on its own: it is retried at the
  next read request (a poll, a pick, a refresh), and the period is read again only once its
  span is known. Codex's `Last week` is one unit, its span and its products (Decided 32): a
  windows-only refresh reads no saved week, so it keeps the pair the reading holds when the
  refresh is delivered, until the weekly window expires; a failed lookup is recovered by the
  product retry at the next read request, which hands span and products over together.
- **A redraw belongs to the reading it was made for.** A redraw from the reading on screen (a
  local change, a failed poll's stale card) that finds another reading on screen when it is
  ready is dropped: an older reading never comes back over a newer one, and never with the
  newer one's spans. Every redraw is drawn at the time it reaches the screen, so one prepared
  before midnight shows no figures of the day before.
- **A report is drawn only for the span the reading on screen resolved to:** the same start,
  and for `Last week` the same end; an open period's end may advance. Until the reading's spans
  are known the step shows the loading line. `Today`'s report is drawn only on its own local
  day, and a failure observed on another day reads as loading until today's first read lands.
- **With no reader, figures are unavailable.** When the database could not be opened there is
  nothing to read local requests from: `Today` and every period with a span show
  `Local activity unavailable` (a dated week keeps its dates), never a loading line that no read
  will end. (test `PollCoordinatorAccountSwitchTests.testWithNoStoreAKnownPeriodIsUnavailableNotLoading`)
- **A pick the reading stops offering is dropped,** and the section opens on the opening rule
  from then on, even when the step comes back. An expanded `N more projects` closes when the
  period changes, and is closed when the reader comes back to it.

**Which step opens.** The section reads the limit the header chose
([account summary](account-summary.md#which-limit-is-the-hero)) and opens on its period:

| The header leads with | The section opens on |
|---|---|
| A five-hour window with a value | `5-hour` |
| A weekly window: a block on the weekly, or a primary window a week wide (a Codex account whose only window is weekly) | `This week` |
| A monthly limit | `This month` |
| Anything else: the `——` placeholder in the lead, a window of another width | `Today` |

- **A Claude account with a weekly window and no five-hour window opens on `Today` while the
  empty five-hour slot leads the header.** The header shows `——` there, so there is no period to
  follow; `This week` is one click away. A weekly block or a monthly limit that leads the header
  still wins, as the table says. Changing which limit leads the header is not part of this work.
- **A click on another step changes only the section:** not the header, the recommendation,
  `OTHER LIMITS` or the value section.
- **A chosen step is remembered per tab for the session,** like the view choice. It gives way to
  the opening rule when the app is relaunched or the step no longer exists.

## Two views

- **`By product | By project`, drawn only in a period that has a split.** Other periods show the
  project view with no switch.
- **A period with a split opens on products.** A click on the switch is remembered across
  periods and tabs for the session, like the tab pick ([popover](popover.md#which-tab-opens)).
  It is not kept across a relaunch.
- **A click on either segment only selects its view; it pins nothing** (Decided 29). Resting
  on `By project` peeks its card (the `By project` card in [Hover cards](#hover-cards)) at the
  button's own site; resting on `By product` peeks its card (E-31) the same way.
- **With the off switch off** there is no switch and the project view is drawn in every period
  ([The off switch](#the-off-switch)).
- **Whether a period has a split is decided by what was received or saved** for that account and
  window, never by the plan name.

## By project

What this Mac recorded in the period, for the live account
([local usage](local-usage.md#sessions-by-account)). Top to bottom:

1. **The summary line:** `On this Mac` on the left, `1.2M tokens · 3 sessions` on the right
   (Codex: `threads`). On `This month`, a muted line under it says since when:
   `since the limit reset on 1 Nov`.
2. **On `5-hour` and `Today` only:** Codex's app rows when two or more apps were used
   (`Desktop`, `CLI`, `IDE extension`, `Unknown app`), then `Recent local rate` and `Cache hit`.
   Claude has no app rows.
3. **`PROJECTS · TOKENS`,** then the five projects with the most tokens, largest first.
4. **Model rows** under each project, on `5-hour` and `Today` only.
5. **`N more projects`** when projects are hidden. On `Today` it is the existing link to History
   for that day ([popover](popover.md#links-to-history)). In every other period it expands the
   list in place, because History's project view takes a single day.
6. **The [Elsewhere row](#the-elsewhere-row),** in the period it measures.

Rules:

- **One query shape for every period:** the stored requests of the sessions the live account
  reads, from the period's start (included) to its end (excluded). A period that is still open
  ends now.
- **`Last week` runs from the window's start to its end:** the observed end when the window was
  cut short, the scheduled end otherwise. Local work is never carried into the window that
  replaced it. An assumed `Last week` runs from seven days before `This week`'s start (included)
  to that start (excluded), so a request at `This week`'s start counts in `This week` only. It is
  drawn like any long period: projects only, the top five, and `N more projects` in place.
- **Projects are grouped by canonical folder before a name is shortened**
  ([local usage](local-usage.md#todays-local-report)). Work in a git worktree counts under the
  repository it was made from, with no word on screen saying so
  ([local usage](local-usage.md#worktrees)). Sessions with no folder show as
  `(no project)`; the full path stays on hover.
- **The recency marker `◷` sits on the project with the newest request in the period,** only
  when that project is among the five shown. It never moves to another project.
- **The value section does not follow the period.** Its `Today`, `7-day` and `30-day` rows keep
  their own spans whatever step is selected. Today's value comes from the same report as
  today's projects; a report for another period, or of another day, must never feed it.
- **Local report states stay distinct,** on the summary line:

  | Situation | Line |
  |---|---|
  | No report yet | `Loading local activity…` |
  | A successful read that found nothing | `No local activity observed today`; other periods: `No local activity observed in this period` |
  | The read failed, nothing kept | `Local activity unavailable` |
  | The read failed, earlier numbers kept | `As of 9:47 pm · couldn’t refresh`, under the kept totals |

  Earlier numbers are kept only for the same account and the same period. A failed read of one
  period never shows another period's numbers.

## By product

The provider's own figures for the whole account, every computer. Top to bottom:

1. **A bar** against the whole weekly limit, one segment per product, drawn to scale.
2. **The total:** `46% used` on the left, `of the weekly limit` on the right. A saved split
   reads `46% used · split as of Tue 10 Nov, 2:03 am`. A Codex finished week reads `22% used`
   and `week ending 11 Nov`.
3. **A column heading,** `Product` and `Weekly limit used`, then one row per product: a colour
   chip, the name, a whole percent.

Rules:

- **Three cases stay distinct:**

  | Row shows | Means |
  |---|---|
  | `0%` | The provider reported zero |
  | `<1%` | A figure was rounded away |
  | `— not reported` | The provider sent no figure for this product |

- **Two kinds of `<1%`.** Claude: 0 % of the limit beside a non-zero share of the week's usage;
  the row's card gives both. Codex: one small positive figure.
- **Rows may not add up to the total.** Each row is rounded on its own. The provider's total is
  kept, and the total's card says so.
- **A product too small to see has no bar segment.** No minimum width is invented.
- **Rows are an open list.** Whatever products arrive are shown, in the provider's order, by the
  provider's display name. A new product needs no release.
- **Codex's keys get display names here,** because its history sends none:

  | Key | Name |
  |---|---|
  | `cli` | `Codex CLI` |
  | `desktop_app` | `Codex desktop` |
  | `exec` | `Codex exec` |
  | `work_web` | `Work web` |
  | `work_desktop` | `Work desktop` |
  | `work_mobile` | `Work mobile` |
  | anything else | The key as sent |

- **"Used" needs no exception.** The total and the column heading both say *used*, which
  [display semantics](display-semantics.md#one-convention-the-number-says-what-is-left) allows
  where the string itself says so. A product row is a share of consumption, not a gauge, so its
  card carries no `N% left · N% used` bridge line.
- **Claude's `This week` shows the live split, or the saved one for the same window** when the
  reading carries none. Codex's `This week` has no product view (Decided 28); its `Last week`
  shows the finished week OpenAI reported for the week `Last week` names (Decided 32), found by
  [Weeks and their two ends](#weeks-and-their-two-ends), only for a reading proven in this
  launch.
- **A saved split is labelled by when it was reported, never as the week's final figure.** The
  weekly meter can move after the last split arrived. For a closed week, the card gives the last
  meter reading before it closed, and leaves that sentence out when no last reading is known.
- **Every Claude time is Anthropic's own,** the split's `as_of`: the saved line, the saved card and the
  age on the live card. With no `as_of`, the saved total reads `46% used · saved split` and the
  cards leave out the sentence that would name the time. The time Kvotar received the reply is
  never shown. The times use the popover's own clock style (Decided 30).
- **The total is the provider's weekly percent,** from the reading for a live split and from
  the saved split's own reply for a saved one, never a sum of rows. A Claude split that came
  with no weekly percent keeps its rows, its bar and the switch, with no total line and no total
  card. Codex's total is OpenAI's `used_basis_points` over 100, and its end is OpenAI's own
  `ends_at`; a Codex week with no total has no rows and no switch, only
  `No breakdown for last week.` ([When there is no split](#when-there-is-no-split)).
- **Each row's value comes from its own input:** no figure reads `— not reported`; a figure
  that is not finite or is negative reads `—`, with no card and no bar segment; a figure that
  rounds to zero reads `<1%` when it or the row's usage share is above zero, `0%` otherwise;
  any other figure reads its whole percent, however large. The bar is clamped to its own width.
- **The name is the provider's display name,** else its key as sent; Codex's keys take the
  names in the table above. Codex's row figures are basis points over 100, through the same
  value rules.

### When there is no split

One line above the project list says so. It never prints zeros.

| Case | Line |
|---|---|
| Claude, `This week`, no split in the reading and none saved for this window | `No product breakdown available for this week.` |
| Claude, `Last week`, nothing saved | `No saved breakdown for last week.` |
| Codex, `Last week`, a recorded week that no report matches | `No breakdown for last week.`, with no link |
| Codex, `Last week`, the matched week has no total or no `surface` group | `No breakdown for last week.`, with no link |

- **A period that has a split shows no such line** when the reader chooses `By project`.
- **The line is for a known week with no split only.** A split that could not be read, a reset
  that matches two recorded windows, or a week whose bounds are unknown draws the project view
  with no line and no switch. A read that failed is tried again once at the next read request (a
  period pick that requests a report, the popover opening, a wake, a calendar change), never on
  its own.
- **A failed or ambiguous lookup wins over what was shown.** When the reading on screen is
  resolved again (its five-hour window expired) and the weekly lookup fails or finds two
  windows, the week drops whatever split or no-split line it showed, even one resting on the
  same evidence, and shows projects only. (`ProductSplit.overridesHeld`;
  `PollCoordinatorProductViewTests.testAFailedLookupAtARefreshClearsALiveSplit`,
  `testAFailedLookupAtARefreshClearsANoSplitLine`)
- **One week's failure is that week's alone.** When only the query for the previous record,
  or for that week's rows, fails, `This week` keeps its bounds and its split and `Last week`
  alone shows projects with no products, retried at the next request. The account's other
  recorded starts are read only for a split that supplies its own start, by the writer and the
  display alike; a split with no start never depends on them. When that query fails for a
  supplied start, the reading's own split cannot be judged, so `This week` claims no products;
  both weeks keep their bounds.
  (`ProductSplitResolutionTests.testAFailedPreviousRecordQueryLeavesThisWeekStanding`,
  `testAFailedOtherStartsQueryClaimsNoLiveSplitWithASuppliedStart`,
  `testASplitWithNoStartNeverReadsTheOtherStarts`;
  `PollCoordinatorProductViewTests.testOneWeeksFailedRowsLeaveTheOtherWeekDrawn`)
- **A reading is judged by the poll time it was written with.** An account's first reading is
  written when the account arrives; the published reading carries that same instant, so the
  display accepts a split exactly when the writer saved it.
  (`PollCoordinatorProductViewTests.testAnArrivingAccountsSplitIsJudgedByItsWriteTime`)
- **Codex's `This week` has no line** (Decided 28): projects only, no link, no switch.
- **Codex's `Last week` line has no link** (Decided 31).
- **An assumed `Last week` has no product view.** The product view for `Last week` needs a real
  saved record of that window; a week assumed with no adjoining record (Codex: with no known
  previous week, or one whose saved report has no usable dates)
  ([Weeks and their two ends](#weeks-and-their-two-ends)) shows projects only.
- **Nothing is backfilled.** Kvotar keeps a Claude split from the day the build that saves it
  first runs; an earlier week has none.
- **Codex's `Last week` without a binding** shows projects, no line and no switch: a reading
  restored at launch, or one the adapter did not prove.

## The Elsewhere row

The [Elsewhere estimate](local-usage.md#the-elsewhere-estimate) leaves the header and becomes one
row at the foot of the project view: a hatched chip, `Elsewhere`, and the value.

| Estimate | Shown in | Value |
|---|---|---|
| The window estimate, when the window it measures is five hours wide | `5-hour` | `≈4% of limit (est.)`; `<1% of limit (est.)` when it rounds to zero |
| The window estimate, when the window it measures is a week wide | `This week` | The same |
| The monthly Elsewhere amount | `This month` | `≈$12.40 (est.)`; `≈120 credits (est.)` |

- **Shown only in the period of the window it measures.** The estimate measures the primary
  window. On an account with a five-hour and a weekly window it is a five-hour figure and never
  appears under `This week`. A window of another width has no step, so no row.
- **The display rules carry over** from the header fact
  ([account summary](account-summary.md#header-facts)): absent at a measured zero or where it
  does not apply, `—` when unknown or stale, the small-positive form above.
- **No estimate is replayed across a meter drop.** A weekly meter can fall inside one window
  with no reset. The estimate keeps the rule it has: rises only, against the highest reading so
  far.
- **The move is display only.** Every other reader keeps its inputs: the state and the
  notifications read meter changes and local idleness, the forecast reads the primary window's
  samples, and the "since you last looked" snapshot keeps its stored `off_machine_pct`.

## Weeks and their two ends

- **`This week` and `Last week` are the account's current and immediately preceding weekly
  windows, whatever their length.** Reason: providers end windows early
  ([quota readings](quota-readings.md#resets)). Calendar weeks were rejected.
- **A window has two ends.** The scheduled end is the reset the provider reported. The observed
  end exists only when the window was cut short: Kvotar read a later weekly window more than
  60 seconds before the scheduled end. It is the time of that reading. A window that drops out
  of the reading and returns under the same reset was not ended. This is the rule History
  already uses ([History window](history.md#the-quota-window-outcome-fold)).
- **A window's end** is its observed end when it has one, its scheduled end otherwise. Reason:
  a Mac that slept through an ordinary reset first sees the next window days later; that
  sighting says nothing about when the old one ended.
- **A window's start** is the provider's own start where it sends one, otherwise the scheduled
  reset less the width, with seven days for a secondary window that reports none. A window the
  provider has not started yet is not recorded until it starts. A Claude split that the same
  store read refuses (its start is another recorded window's, say) supplies no start: with no
  record of the window yet, `This week` starts at the reset less the width, and an assumed
  `Last week` ends there
  (`ProductSplitResolutionTests.testAFailedFirstWriteStillRefusesAStoredWeeksStart`).
- **Claude: `Last week` is the newest recorded window before the current one, when the two
  adjoin:** its scheduled end is not earlier than the current window's start, within 60
  seconds.
- **Codex: `Last week` is the newest finished week Kvotar knows of** (Decided 32), chosen from
  one store read of the account's records and saved weeks, whatever the gap before `This week`
  (`CodexWeekMatch.lastWeek`):
  - **Candidates.** A record other than the current one that has finished (an observed end, or
    a scheduled reset that has passed and is not after `This week`'s start: exact adjacency
    counts, a reset even a second into `This week` does not, so no request counts in both
    weeks) and whose scheduled reset is more than 60 seconds before the current window's. A
    saved week that is a week wide, ends at most 60 seconds after `This week`'s start, and
    matches no record; one that matches a candidate record is that record's week, and one that
    matches the current record, or any record of the current reset, is this week's. A saved
    week whose only match is a record of an earlier week (its reset more than 60 seconds before
    the reading's own reset) that has not finished (its replacement's write was lost, so no end was
    observed) is taken on its own dates, so that record never hides OpenAI's report of the
    week; two saved weeks matching that one record are ambiguous.
  - **The newest by end wins:** a record's end (observed, else scheduled), a saved week's own
    `ends_at`.
  - **Ambiguity counts only at the winner:** another candidate ending within 60 seconds of it,
    or two saved weeks matching the winning record, gives the assumed week, projects only, and
    nothing asked. An older tie below a clear winner does not matter.
  - **Bounds.** A record's own, with its matched saved week. A saved week alone: its start to
    its end, the end clamped to `This week`'s start, so a request in the overlap counts in
    `This week` only. A saved week with no start, or with a start not before that clamped end,
    gives the assumed seven days with no products, but it is a known week: a complete one
    closes the history gate. A week cut short ends at OpenAI's end, and its title shows the
    dates.
  - **The record is read for dates whether or not the reading is bound;** products need a
    binding.
- **With no adjoining record (Codex: no known previous week, or one with no usable dates),
  `Last week` is assumed:** the seven days that end where
  `This week` starts, `[start − 7 days, start)`, where `start` is the one `This week` uses for
  that reading (the record's start when there is a record, the live start otherwise). Seven days
  is 7 × 86,400 seconds, the same arithmetic as a window's width, not calendar days. This covers
  the first week after an update, a Mac that was off for weeks, and an account that is not
  identified. Only a lookup that succeeds and finds no record assumes the week; a lookup that
  fails gives unavailable figures. Once the previous window is recorded, its recorded bounds
  replace the assumption, and a report read for the assumed week is drawn under the recorded
  one only when the two name the same window.
- **Kvotar keeps its own small record of each weekly window,** per account, for both tools: the
  scheduled reset, the start and the width when known, when the window was first and last seen,
  the last weekly meter reading with its time, and the observed end. It is written on every
  successful poll that carries a weekly window, with or without a split, whatever the primary
  window holds. Reason: today the permanent series keeps a weekly reading only on a poll whose
  primary window has a value and a reset, and only the newest detailed poll row outlives two
  hours ([storage](storage.md#tables-by-purpose)). A weekly window with no such primary beside
  it, a Claude account between five-hour sessions, leaves nothing lasting.
- **The record is read by exact owner** ([storage](storage.md#accounts)): one account's weeks
  are never shown for another, and rows from before accounts were tracked are not used.
- **An account that is not identified gets no saved history.** Several unnamed sign-ins share
  one key ([decision 0006](../decisions/0006-accounts.md)), so nothing is recorded or saved
  under it, and nothing saved is shown for it. It sees `This week` from the live reading only,
  an assumed `Last week`, and no `Last week` split.
- **An unknown stays unknown.** A weekly window with no usable reset gives both weeks
  unavailable figures, and a failed lookup the unavailable line, never an assumed week. With a
  record but no last meter reading, the saved split's card drops that sentence.
- **A provider report is matched to a window** by all of: the proven account, the weekly
  allowance, the same width, and a scheduled reset within 60 seconds of exactly one recorded
  window ([quota readings](quota-readings.md#resets) owns the tolerance). The match uses the
  scheduled end; the project list uses the window's end.
- **Claude's weeks have no saved report. A Codex report shown on its own is the newest finished
  week** (Decided 32); any other report that matches no recorded window, or an older one, is
  kept and not shown.

## Claude's saved split

Claude's ordinary usage reply already carries the split: `seven_day_breakdown`, with `as_of`,
`window_started_at` and one row per product (`key`, `display_name`, `percent`,
`percent_of_limit`). No new request is made.

- **Decoded on its own.** A missing or odd `seven_day_breakdown` never fails the poll and never
  touches the windows. Each row decodes on its own; a bad row is dropped, not the list. Every
  field is optional: the provider documents none of it.
- **Both percentages are kept per product:** `percent_of_limit`, the points of the weekly limit,
  and `percent`, the share of the week's usage. Reason: the second is what tells a reported zero
  from a rounded-away one. An older reply shape carried the share alone; such a split has no
  figure for the limit and reads `— not reported` on every row.
- **What is saved,** per account and weekly window: each row's key, display name and two
  percentages; the provider's `window_started_at` and `as_of`; the time Kvotar read it; and the
  weekly used percent from the same reply.
- **The latest valid split replaces the saved one in one transaction.** A split is valid when it
  has at least one row and belongs to the window the same reply reports.
- **A reply without a split keeps the last good one.** It is never overwritten by nothing or by
  zeros.
- **A split never crosses into the next window.** After a reset the new window starts with no
  split until one arrives for it.
- **Saving does not depend on the off switch.** It costs no request, and a week saved while the
  switch was off can be shown when it is on again.

## Codex's weekly history

The one new provider request: `GET https://chatgpt.com/backend-api/wham/usage/plan_limit_history?days=7`,
sent like the web fallback ([Codex account](codex-account.md#the-web-fallback)): the access
token read fresh from `~/.codex/auth.json`, `ChatGPT-Account-Id`, `User-Agent: Kvotar/<version>`,
no cookies, nothing cached. No token is refreshed and no file is written
([AGENTS.md](../../AGENTS.md#the-four-safety-rules)).

The reply lists finished weekly periods. Each has an id, the plan, a start, an end, the window's
length, the total in basis points, and groups of rows by dimension. Kvotar reads the `surface`
group and the total. The other dimensions are not read.

### Whose history it is

The reply names no user and no workspace, so it cannot prove its own owner the way an ordinary
web reply must ([decision 0006](../decisions/0006-accounts.md)). **The exception, and its whole
extent:** a history reply is accepted for an account only when all of these hold.

1. The live Codex account is identified, not the "account not identified" mode.
2. An ordinary reading in this launch succeeded and proved that account, with a sign-in file
   that names a workspace, the reading's own.
3. The request is built from that reading: its account key, its workspace in
   `ChatGPT-Account-Id`, and the sign-in file's fingerprint as it was when the reading was
   proved. The fingerprint stays in memory only.
4. The fingerprint is unchanged when the request is sent and when the reply arrives, and the
   live account's key is still the one the request was built for.
5. The sign-in file is a regular file, not a link, in a Codex home folder that is not a link
   either; a sign-in reached through a link gets no binding, so no history request at all, and
   no user copy says so. The file is where it was when its token was read, checked again inside
   the write that accepts the reply: its device, inode, size, modification and change time (by
   the descriptor its bytes came from, and by `lstat` of the path, which must agree), and the
   Codex home folder's device and inode. The home folder's timestamps are not compared: Codex
   writes other files there all the time, and a new file there must not discard a valid reply
   after the day's attempt is spent. A switch there and back, by rename or in place, fails this
   check even when the bytes are the same again; an identity that cannot be read discards the
   reply. A whole Codex home moved away and back with its files untouched passes: the file is
   the same file, so the data is that account's. The plain-file rule is checked again right
   before the attempt is reserved and once more inside the reserving transaction, before the
   attempt is written, so a link installed after the reading, or while the reservation waits
   for the database, spends nothing.
   Folders above the Codex home are not checked.

Reason for 3: a second person signing in to the same workspace changes the file, not the
workspace. A check of the workspace alone would save their history under the first person.

- **A reply is discarded** when the account switched, also there and back; when the file
  changed; when the user signed out; when the poll loop was cancelled; and when the off switch
  was turned off while the request ran.
- **When the binding cannot be shown, the section shows projects.** No second request is made to
  establish an identity.
- **One working personal account says nothing about Business seats.** Nothing is assumed for a
  plan the reply was never seen on.

### When it is asked

- **At most one attempt per eligible account per 24 hours.** The attempt is recorded, with the
  account's key, before the request is sent, so a relaunch after a failure cannot repeat it.
- **Only while something is missing,** judged on the same choice of `Last week` the screen
  makes ([Weeks and their two ends](#weeks-and-their-two-ends)), in this order: an unfinished
  saved period that ended at most seven days ago and is near two recorded windows closes the
  gate; an ambiguous choice closes it; any other unfinished saved period that ended at most
  seven days ago asks; then `Last week` itself: a complete report closes the gate, a missing or
  unfinished one asks until seven days after the week's chosen end (the record's when it is
  recorded), and no longer. Nothing known at all asks. `This week`'s start is the screen's: the
  recorded start first, the live reading's only without a record. The reading is taken as the
  screen takes it: a weekly window whose reset passed more than 60 seconds ago is dropped, so it
  asks for nothing and the day's attempt stays unspent. A closed gate logs
  `Codex history not asked` with its own reason: `nothing_missing` only for a saved complete
  week, `aged_out`, `ambiguous`, `evidence_unread` or `no_weekly_window` otherwise.
- **Only after a successful ordinary reading,** scheduled by the poll coordinator. The ordinary
  reading comes first: the attempt is skipped on a busy cycle (the first successful poll of a
  launch, a poll that activated an account, a poll whose wait the reset-boundary check
  replaced), while a hold is pending, while polls were refused recently, and after a failed
  poll ([polling](polling.md#the-hold)). The hold and the refused flag are sampled before the
  poll.
- **It runs inside the wait after that poll** and never moves the next poll's time, except by a
  429's own wait, which then replaces it. Its deadline is the earlier of 10 seconds and that
  time, and the poll's time ends the step even while it waits on the store: an attempt already
  reserved stays, and anything later changes nothing. The accepting transaction carries that
  time and refuses to commit after it. The ordinary Codex poll is guarded at its own start: it
  waits out a hold and a history 429's wait, both published as soon as the 429 is accepted and
  before any bookkeeping is written, and handed to the running wait at once, whichever path woke
  the loop; a history write still in flight holds it only while that write can still land. A
  Re-check still goes through a hold, as for any hold. A Re-check, a wake, an alignment poll, the
  tripwire, a stop or an account switch cancels it, and cancelling it revokes its ticket, so a
  write still queued for it changes nothing.
- **Opening the popover or changing the period reads what is saved.** Neither sends a request.

### Refusals

| Reply | What happens |
|---|---|
| 401 or 403 | This optional read stops for that sign-in. No immediate second attempt. The ordinary reading is not marked signed out |
| 404 | "No report for this account". Remembered for seven days |
| 429 | The ordinary reading on screen stays. A non-zero `Retry-After` starts Codex's shared wait and hold at the refusal ([polling](polling.md#when-a-poll-is-refused-http-429)), and the accepting write saves the hold's deadline itself, so a quit before the health row keeps it; zero or none waits 120 seconds plus up to 5 seconds of jitter, with the refused-recently floor and no stored hold. A health row with endpoint `wham_plan_limit_history` and no headers or body records it |
| A timeout, a 5xx, a body that does not decode | The last good saved report stays |

A refusal of this read never changes the account's meter: the last ordinary reading keeps its
value and its time, and its freshness runs as it always does
([quota readings](quota-readings.md#fresh-and-stale-readings)). None of it reaches user copy ([the copy rule](display-semantics.md#the-copy-rule-no-polling-words)).

### What is saved

Per account and period: the period's id, plan, start, end and window length; the total and each
`surface` row in basis points; the reply's `data_as_of` and its `approximate`,
`coverage_complete` and per-period `accounting_complete` flags; and the time Kvotar read it.

- **A period saved with `accounting_complete` true is never replaced,** also when a later reply
  returns it again with other figures.
- **An unfinished period is replaced only by a newer reading, whole, in one transaction.** Newer
  means a later `data_as_of`, or the same `data_as_of` read later. A reply that arrives late
  with older data changes nothing.
- **A period awaits revision while `accounting_complete` is not true.**
- **A missing total or a missing `surface` group is "unavailable", never zero.** The period then
  has no product view.

### Diagnostics

Codex's history replies are **not** kept by extended diagnostics capture in the first version
([diagnostics](diagnostics.md#what-is-captured)). Today the capturing wrapper labels every Codex
web reply as ordinary usage, and the sanitizer would let a bare period id through. So the
history request goes past the capturing wrapper, and a refused history request stores no reply
body in the refusal record either.

## Hover cards

The section follows the existing behaviour: rest to peek, click to pin, at most 45 words, one
column per tool ([explanations](explanations.md#hover-cards)). New elements are appended after
the existing ones. `[agent]` is
`Claude Code` or `Codex`; `[provider]` is `Anthropic` or `OpenAI`.

| On | Card |
|---|---|
| The title, on `Today` | **Usage breakdown.** Today shows [agent] activity recorded on this Mac since midnight. |
| The title, on `5-hour` | **Usage breakdown.** [provider] splits usage by product for the week only. Here you see what this Mac recorded. |
| The title, on `This month`, Claude | **Usage breakdown.** Money spent in this billing cycle, from your account. Tokens and sessions are Claude Code work on this Mac since the reset. Elsewhere is an estimate. |
| The title, on `This month`, Codex | **Usage breakdown.** Credits used in this billing cycle, from your account. Tokens and threads are Codex work on this Mac since the reset. Elsewhere is an estimate. |
| The summary line | **On this Mac.** [agent] work on this Mac, read from its session files. Shows tokens and sessions, not percent of the limit. Other computers are not included. (Codex: `threads` for `sessions`.) |
| `PROJECTS · TOKENS`, and the `By project` button | **By project.** Tokens recorded on this Mac in this period, by project folder. Says nothing about other computers or about percent of the limit. |
| The `By product` button (Claude) | **By product.** Anthropic's split of the weekly limit: each row is a percent of the whole limit, across every computer and app signed in to this account. |
| The `By product` button (Codex) | **By product.** OpenAI's report for a finished week: each row is a percent of that week's limit, across every computer signed in to this account. |
| The Elsewhere row, a window estimate | **Elsewhere.** The account meter rose when Kvotar saw no [agent] activity on this Mac. It can miss usage elsewhere while you're coding here. *Estimate · of the 5-hour limit* (on `This week`: *of the weekly limit*) |
| The Elsewhere row, `—` | **Elsewhere.** Kvotar doesn't have a current estimate for this window. |
| The Elsewhere row, monthly, Claude | **Elsewhere.** Money spent while Kvotar saw no Claude Code work on this Mac in the last eight minutes. If Kvotar missed part of the cycle, that part is not counted here. |
| The Elsewhere row, monthly, Codex | **Elsewhere.** Credits used while Kvotar saw no Codex work on this Mac in the last eight minutes. If Kvotar missed part of the cycle, that part is not counted here. |
| The bar and total, a live split | **46% used.** How much of the weekly limit this account has used. Reported by Anthropic 2 minutes ago. Rows are rounded, so they may not add up. |
| The bar and total, a saved split, the week still open | **46% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Rows are rounded, so they may not add up to the total. |
| The bar and total, a saved split, a closed week | **46% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Last meter reading before the week closed: 48% at 1:58 pm on Wed 11 Nov. Rows are rounded, so they may not add up to the total. |
| The bar and total, a Codex finished week | **22% used.** OpenAI's numbers for the week ending 11 Nov, with data up to 12 Nov. OpenAI calls them approximate. Rows are rounded, so they may not add up. |
| A coding-agent product row (`Claude Code`; `Codex CLI`, `Codex desktop`, `Codex exec`) | **[product].** Reported by [provider]. Includes [product] on every computer signed in to this account. |
| A Claude `<1%` row | **Chats.** Anthropic reported 0% of the weekly limit and 2% of this week's usage. |
| A `— not reported` row | **Other.** [provider] sent no figure for this product. |

- **Ages and the saved card's time are Anthropic's own** (the split's `as_of`): "Reported by
  Anthropic 2 minutes ago." counts from it, spelled out (`1 minute ago`, `3 hours ago`). With no
  `as_of` the sentence is left out; the time Kvotar received the reply is never shown.
- **A `Claude Code` row opens the card of the value it shows:** the `<1%` card for a reported
  0 % beside a usage share, the not-reported card for `— not reported`, and the "every computer"
  card only beside an ordinary value, a whole percent. A `<1%` for a positive fraction Anthropic
  reported is not an ordinary value: that row has no card. Other product rows with an ordinary
  value have no card.
- **A product name is literal text in its card**, exactly as the provider sent it, whatever it
  contains (`Studio *Beta*`, `Studio &amp; Co`, `Studio <1@a.test>`): the name is never parsed
  as Markdown.
- **A pinned row's card belongs to its product.** Another product taking the same place, even
  with the same card, releases the pin. Diagnostics record the row by its place only.
- **The bar and the total are two places of one card,** and product rows are told apart by
  position, so two rows with the same card keep separate places.
- **The title has a card on every period** (item 14, hands-on review, 2026-12-09). `Today`,
  `5-hour` and `This month` keep their fixed cards; a week's card (`E-25·week`, `ExplanationRegistry.breakdownWeekCard`) says what the week is with its dates — `This week` the account's current weekly quota cycle up to its reset, `Last week` the previous cycle (Codex: the latest finished week Kvotar knows of), an assumed `Last week` said to be assumed — then what each drawn view counts, the selected view first: Claude's `By product` as a percent of the whole weekly limit across every computer and app, Codex's as OpenAI's report for that finished week in percent of that week's limit, and `By project` as tokens recorded on this Mac. With no view switch it names no provider split.
- **The popover title row carries a week's dates** (item 14, hands-on review): on one line with
  the title, its help button and the chevron, open or closed, so the period switch never moves.
  `This week` runs from its resolved start through the weekly quota's known reset (not the read
  instant, not Monday–Sunday); `Last week` is its span as resolved — ordinary, short, gapped or
  assumed. The last date is the end's local day, the day before when the end is exactly midnight.
  Compact (`Dec 10–17`, `Nov 28–Dec 4`), spoken in full (`December 10 to December 17`); no dates
  while the bounds are unknown (`breakdownHeaderDates`, `LocalActivitySection.headerDates`). The
  History panel title keeps its own `titleDates` rule.
- **The Codex total's card is built from stored fields:** "with data up to" is the reply's
  `data_as_of`, and the "approximate" sentence shows only when the reply's `approximate` flag is
  set. Kvotar does not know when OpenAI published a week.
- **Which existing element each row keeps** ([explanations](explanations.md#where-each-element-is-drawn)):

  | Element | Row |
  |---|---|
  | E-06 | Codex's app rows |
  | E-07 | The Elsewhere row, a window estimate, with its `—` form |
  | E-11 | `Cache hit` |
  | E-19 | The Elsewhere row, monthly |
  | E-23 | The summary line |
  | E-24 | The recency marker `◷` on a project |

  Every other row in the table above is a new element.
- **The summary line's card** ends with the account-grouping sentence for an identified account
  ([explanations](explanations.md#cards-built-outside-the-table)) and carries the age of the
  newest local request in the selected period, before that sentence. The section draws no source
  line of its own.
- **Three existing cards lose "today"**, since their rows now show on `5-hour` too:
  the local-apps card and the cache-hit card say "in this period". The Codex local-apps card
  would pass 45 words, so it reads "**Local apps.** Which Codex apps on this Mac used the quota
  in this period: the desktop app, the CLI, the editor extension. An app's figure includes its
  helper threads. *Unknown app* is one this Mac hasn't seen before. ◷ marks the most recent."
  The most-recent card reads
  "This project has the newest logged activity in this period. It doesn't mean the project is
  open or anything is running now.", which also settles
  [explanations, Decided 3](explanations.md#decided).
- **The old Elsewhere texts are retired with the header fact.** The `Not seen locally` card and
  the unused windowed and monthly `Elsewhere` table cells give way to the cards above, in the
  registry and its fixture, byte for byte like every card. The `Quota burn` half of
  [explanations, Decided 1](explanations.md#decided) stays owed.
- **The diagnostics snapshot records the new tagged elements** like the others, and still no
  project name or path ([diagnostics](diagnostics.md#save-diagnostics)).

## The off switch

One hidden setting, `usage_breakdown_products_enabled`, in the settings table
([storage](storage.md#the-settings-table)). An absent row means on; `false` means off. It has no
menu item in the first version.

Off means:

- no Codex history request is scheduled, and a reply already on its way is discarded;
- neither tool draws a product view, a view switch or a no-split line: the
  section shows projects in every period;
- Claude's split is still saved, and nothing saved is deleted.

Reason: the product views rest on undocumented provider fields and one new request. If either
misbehaves, a user or the maintainer can turn them off without a release.

**How to turn it off and on.** The setting has no menu item, so it is changed with one `sqlite3`
line in Terminal. This is the one agreed way around the app's own settings write: each line
writes the setting and its `settings_changes` audit row in one transaction, as the app does, and
writes nothing when the setting already has that value. Off:

```sh
sqlite3 ~/Library/Application\ Support/Kvotar/kvotar.db "BEGIN IMMEDIATE; INSERT INTO settings_changes (changed_at, key, old_value, new_value) SELECT strftime('%s','now'), 'usage_breakdown_products_enabled', (SELECT value FROM settings WHERE key = 'usage_breakdown_products_enabled'), 'false' WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key = 'usage_breakdown_products_enabled' AND value IS 'false'); INSERT OR REPLACE INTO settings (key, value, updated_at) SELECT 'usage_breakdown_products_enabled', 'false', strftime('%s','now') WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key = 'usage_breakdown_products_enabled' AND value IS 'false'); COMMIT;"
```

On again (any value other than `false` is on; the line writes `true`):

```sh
sqlite3 ~/Library/Application\ Support/Kvotar/kvotar.db "BEGIN IMMEDIATE; INSERT INTO settings_changes (changed_at, key, old_value, new_value) SELECT strftime('%s','now'), 'usage_breakdown_products_enabled', (SELECT value FROM settings WHERE key = 'usage_breakdown_products_enabled'), 'true' WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key = 'usage_breakdown_products_enabled' AND value IS 'true'); INSERT OR REPLACE INTO settings (key, value, updated_at) SELECT 'usage_breakdown_products_enabled', 'true', strftime('%s','now') WHERE NOT EXISTS (SELECT 1 FROM settings WHERE key = 'usage_breakdown_products_enabled' AND value IS 'true'); COMMIT;"
```

- Off leaves the row `usage_breakdown_products_enabled` = `false` and one audit row, from the old value (none when
  the row was absent) to `false`. On leaves `true` and one audit row from `false` to `true`.
- A running app picks the change up at its next poll of either tool, when the popover is opened,
  at a period pick that requests a report, a wake, a calendar change, or the midnight read; no
  relaunch is needed. Picking `Today` makes no report request, so it does not read the setting. A setting that cannot be read hides the product views until the
  next read that succeeds.
- If `sqlite3` answers that the database is locked, the app was writing at that moment and
  nothing was changed: run the line again.
- The lines are rehearsed on a synthetic database by
  `ProductSplitResolutionTests.testTheDocumentedOffAndOnLinesWork`.

## How it lands

No issue: this is the maintainer's own work, and this page is the agreement. One branch, one
step per session, one pull request to the main branch when every step is built, so the main
branch never holds half of the section. This work adds no command and no write to the
command-line tool, and its JSON output does not change.

| Step | Delivers | Pages it rewrites |
|---|---|---|
| **A** | The unused `scope.surface` field of a scoped limit is no longer decoded, so an object there no longer drops Claude's whole limits list | [Claude account](claude-account.md) |
| **B** | Built: Claude's split decoded on its own; the record of weekly windows for both tools; the saved split; one additive migration, `v29_weekly_windows_and_claude_split` | [Claude account](claude-account.md), [storage](storage.md), [quota readings](quota-readings.md) |
| **C** | Built: the local report by project for any period, the period rule, the five-project selection and the rule for keeping a report after a failed read; nothing on screen changes | [Local usage](local-usage.md) |
| **D** | Built: the section, its period switch and the project view in every period; the Elsewhere row moved out of the header | [popover](popover.md), [account summary](account-summary.md), [credits and monthly limits](credits-and-monthly-limits.md), [explanations](explanations.md), [display semantics](display-semantics.md), [product scope](product-scope.md), `PATTERNS.md` |
| **E** | Built: Claude's product view, the view switch, the no-split lines, the hover cards, the off switch | [explanations](explanations.md), [display semantics](display-semantics.md), [storage](storage.md) |
| **F** | Built: the Codex history read and the finished-week view | [Codex account](codex-account.md), [polling](polling.md), [credentials](credentials.md), [diagnostics](diagnostics.md), [storage](storage.md), [decision 0006](../decisions/0006-accounts.md), `docs/credentials-and-privacy.md`, `docs/safety-checks.md`, `README.md` |
| **G** | Built: Codex's `Last week` is the newest finished week Kvotar knows of (Decided 32), for the screen and the history gate alike; no migration | This page, [local usage](local-usage.md) |

The user-facing network list in `docs/credentials-and-privacy.md` and `README.md` states what the
app does today, so it gained the new request in step F, with the code.

## Left out, on purpose

- **A month view for an account with no monthly limit.**
- **A split of Codex's current week.** The provider's daily figures were tested for it. Weekly
  totals tracked, but the per-product shares were off by up to 15 points against the provider's
  own finished-week split, and no weighting closed the gap.
- **A five-hour split.** Claude's per-session split is not served on the route Kvotar may use,
  and Codex reports weeks only.
- **Claude launcher rows** (terminal, desktop app, SDK).
- **Telling two computers apart.** `Claude Code` from the provider covers every computer on the
  account; nothing separates them.
- **Codex's other dimensions** (model, thread source, turn trigger).

## Rejected alternatives

- **A line in the header about where usage came from.** Too much room for too little.
- **Two sub-sections, "On this Mac" and "Other activity".** It led with where Kvotar looked, not
  with what the reader asked.
- **A "points" unit** for percent of the limit.
- **Calendar weeks.** They disagree with the account's own windows, which providers also cut
  short.
- **Collapsible groups.** One more thing to operate in a 340 pt popover.
- **Folding the value rows into the section.**
- **Explanatory lines and source tags inside the popover.** They moved to hover cards.
- **Presenting a saved split's total as the week's final total.** The meter can move after the
  last split.
- **Reading the provider's web pages with a browser sign-in** for the per-session split. No
  cookies or session keys ([credentials](credentials.md#what-is-never-done)).
- **A second identity request to bind Codex's history.** The binding in
  [Whose history it is](#whose-history-it-is) costs no request.

## Known gaps

Every step is built. The evidence rows are what is not known yet.

| Gap | Today | Proposed fix |
|---|---|---|
| One real Codex history read | The maintainer's authorised live read on 2026-12-07 returned 200 and saved two periods, and the meter did not change. Under the adjoining rule `Last week` showed the assumed week; since step G it is OpenAI's own previous week, from that saved reply, which has been checked on fixtures with the real gapped shape only. The reply's period id field (`id`, else `period_id`) and its time format are still read leniently | Look at the running build: `Last week` should be 25 Nov 15:41 → 2 Dec 15:41 with the product switch, and no request on later eligible cycles |
| The seven-day cutoff read before the attempt is spent | The history check takes the time once, before it reads the store; if `Last week` ages out in the seconds between that check and the day's attempt being reserved, one request can still go out for a week that has just turned seven days old | None planned: it is late, not wrong, and a recheck would add shared timing state |
| An old complete week can persist for the whole current window | If the Mac missed the week after it (no record) and only an older report is saved, the newest known week is the older one; if it is complete the gate is closed and nothing discovers the newer week until this week ends. Its title shows its dates, so it never passes as the week just before this one | A discovery request with its own cadence, as its own item |
| A refusal lifted only by a change seen while running | A 401 or 403 stops the read for that account until Kvotar, while running, sees the sign-in file change and then proves the account, also when the refusal was kept from before a relaunch; a sign-in changed while Kvotar was closed is not seen | None planned; Codex's own token renewal is such a change |
| A linked sign-in gets no history | When `~/.codex/auth.json` or the Codex home folder is a link, its continuity cannot be checked by `stat`, so that account's finished weeks are never read | None planned; Codex writes a plain file |
| The history refusal record end to end | The coordinator test checks a history 429's health row by its endpoint only; its empty header and body fields, and the refusal in an exported fixture, are not checked through the app | A test over the actual history row and a fixture export |
| An unfinished saved week through a failed request | The store test of a timeout and a bad body starts from a complete saved week; an unfinished one through a timeout, a 5xx and a bad body is not tested | A store test from an unfinished week |
| Replacing one period reads every saved week | The accepting write loads all of an account's saved weeks and rows to find the one period it replaces, so its cost grows with the kept history | A lookup by period id |
| An ordinary read loads every saved Codex week | Each weekly reading of an identified Codex account loads all of that account's saved weeks, their product rows and its recorded weekly windows, also with product views off; the history check reads them once more before the day's attempt. The cost grows with the kept history; no latency was measured | Read only the weeks near the window being matched |
| An accepted hold whose commit stalls past the poll's time | The accepting write checks the poll's time just before it commits. If the commit itself stalls past that time, the ordinary poll stops waiting and one ordinary request can go out during a hold that was just accepted. This is rare | None planned: it comes from the history request sharing the ordinary poll's timing, and a simpler design would remove it |
| The accepting write crossing its deadline mid-transaction | The store test covers a write that starts late; the rollback for one that starts in time and crosses the deadline while it runs is not exercised | A fixture that blocks inside the transaction |
| A rename of the very same file back | The rename test writes a fresh copy of A's bytes; moving the original file aside and renaming that same inode back is not exercised (it would keep its identity, and its bytes are A's) | A fixture that renames the same inode back |
| The loop's busy rule is tested indirectly | Most coordinator tests drive one cycle through a test entry that takes the busy flag from the caller. The real-loop tests pass through the first-success exclusion (the first poll sends no request), but the activation and reset-boundary exclusions are checked only by reading the code | A real-loop test for each |
| A saved week waits for the next reading | A week saved by the history request shows from the next published reading, not on the reading already on screen | None planned; the next poll publishes it |
| A history 429 counts on the shared ladder | A refusal of the history request raises Codex's shared refused-recently rung, which also slows the ordinary poll until it decays | None planned; it is the agreed shared wait |
| How soon OpenAI publishes a finished week | One reply was read 4.9 days after its data date; that is an age, not a delay | Read again on a later day, with the maintainer's go |
| Claude's split around a weekly reset | Not observed | Read it off the saved splits once step B has run across a reset |
| Team and Business seats | Not observed on either provider | A tester's capture; until then the section shows what the reading carries |
| What `Chats`, `Code` and `Other` each include | Not known | A small natural-use test |
| A weekly meter that drops with no reset | Seen once on Claude, 50 points, cause unknown | Separate from this work; it also touches forecast and notifications |
| An early end seen late | An early end is the time of the poll that saw the next window. If the Mac was asleep, that is later than the real end, though never past the scheduled end | None planned; the project list for that week may include a little of the next window's work |
| When a Codex period is final | One reply; both periods had `accounting_complete` true | Read again on a later day, with the maintainer's go |
| The clock set back across an expiry | Once a window has expired and the reading's spans were resolved again, setting the system clock back before that expiry can show the window's step again while its span still says the figures are unavailable: the spans' validity has only an upper bound, and a clock change asks for reports with the spans held | None planned; the next successful poll resolves the reading's spans afresh |
| A short `Last week` ending just after midnight | When a short recorded Claude `Last week` ends a fraction of a second after local midnight (say 00:00:00.5), a request at 00:00:00 belongs to it, but the title takes one whole second off the end and prints the day before as the last date | None planned; the query and the totals include the request, only the title's date range is one day short |
| A poll's stored week shown under the previous reading | If a poll updates the stored week while the previous reading is still on screen, an expiry or lookup retry can briefly show the updated week's projects under the previous reading, until the poll reaches the screen | None planned; the next read corrects it |
| A recovered weekly lookup keeps the held report | When a weekly lookup recovers, a report already held for the same window can keep its previous totals, loading line or unavailable status | None planned; the next read corrects it |
| A new reading expiring during the previous reading's lookup | If a new reading expires while the previous reading's span lookup is still running, its selected period can stay on the loading line | None planned; the next read corrects it |
| An assumed `Last week` after an early end | Claude, and Codex with no known previous week: when the provider ended the previous window early, the real window started less than seven days before `This week`, so the assumed week also takes in the end of the window before it | None planned; the recorded bounds are used once an adjoining previous record exists |
| An assumed `Last week` before a window that starts at first use | Codex with no known previous week (Decided 32): a window that starts at the first request after a quiet spell leaves a gap after the previous window; the assumed week covers that gap and, by its length, the end of an earlier window. After a quiet spell of eight days or more, the whole assumed week falls in the gap and overlaps no earlier window | None planned; the recorded bounds are used once an adjoining previous record exists |
| Today's failure stamped just before midnight with no database | With the database unavailable, if local midnight falls between stamping Today's failure and drawing it, Today can briefly show the loading line | None planned; the midnight refresh restores the unavailable line |
| The product figures rest on undocumented fields | Claude's `seven_day_breakdown` is not a documented field; its shape or meaning can change without notice | The off switch ([The off switch](#the-off-switch)) |
| A split around a reset for an account that is not identified | Such an account has no record to check a split against, so a split still describing the old week could show under `This week` until the provider's next reply | None planned until a reset is observed (see "Claude's split around a weekly reset") |
| The view switch at a window expiry | When a window expires, the switch and the product view disappear until the reading's spans are resolved again | None planned; the resolution follows at once |
| A setting change waits for a read | The off switch takes effect at the next poll of either tool, when the popover opens, or at the next period pick that requests a report, wake, calendar change or midnight read; nothing watches the database | None planned; no relaunch is needed |
| The off switch is a raw `sqlite3` line | The setting has no menu item; the documented line is the one agreed way around the app's audited settings write, and writes its own audit row | A menu item or a command, as a backlog item if wanted |
| A product retry and a span refresh at one popover open | When reopening the popover starts both a successful product retry and a span refresh for the same reading, the refresh can put its earlier empty result back, leaving projects visible until the next external read (`App/PollCoordinator.swift`, `retryProductsIfNeeded` and `refreshReadingSpans`). Codex's `Last week` is not affected: the refresh takes the pair the reading holds when it is delivered (step G) | None planned in step E; the next read request resolves it |
| A setting change drawn one step late | If the hidden setting changes between polls, an open or a completed poll can briefly draw with the previous setting before the asynchronous setting read updates both tabs (`App/PollCoordinator.swift`, `refreshProductsSetting`) | None planned in step E; the read that follows draws both tabs right |
| A week whose products stopped fitting at a refresh | When a refresh of the reading's spans finds a week's evidence changed (another account, window, or recorded status), that week shows projects only. Codex's `Last week` is not affected: a refresh keeps the pair the reading holds (Decided 32) | The next read request or poll resolves it again |
| The incoming reading drawn before its spans | At launch or just after an account switch, a local activity update can briefly draw the incoming quota reading before its period spans arrive; the selected window shows the loading line until the poll hands its spans over | None planned; the next read corrects it |

## Code and tests

Step A: `Packages/ClaudeAdapter/Sources/ClaudeAdapter/ClaudeResponses.swift`
(`LimitEntry.Scope` no longer declares `surface`); test
`ClaudeAccountAdapterTests.testObjectInScopeSurfaceKeepsScopedLimits`, fixture
`usage_scoped_limits_surface_object.json`.

Step B:

- Claude's split: `Packages/ClaudeAdapter/Sources/ClaudeAdapter/ClaudeResponses.swift`
  (`SevenDayBreakdown`), `ClaudeAccountAdapter.swift` (`weeklySplit(from:)`); the reading's
  `QuotaSnapshot.weeklySplit`, `WeeklySplit` and `QuotaSnapshot.weeklyWindow` in
  `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift`. Tests in
  `ClaudeAccountAdapterTests` (`testBreakdown…`, `testABadRowIsDroppedAndTheGoodOnesKept`,
  `testBadSplitNeverFailsOrRollsBackThePollWrite`), fixtures `usage_seven_day_breakdown*.json`;
  `QuotaSnapshotWeeklySplitTests`.
- The record of weekly windows and the saved split: migration
  `v29_weekly_windows_and_claude_split`, tables `weekly_windows`, `claude_weekly_split_rows` and
  `weekly_window_polls` ([storage](storage.md#tables-by-purpose)); written inside `writePoll`'s transaction and read by
  `weeklyWindow(tool:account:resetNear:)`, `weeklyWindowOfLatestPoll(tool:account:)`,
  `previousWeeklyWindow(tool:account:before:)` and `savedWeeklySplit(tool:account:window:)` in
  `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+WeeklyWindows.swift`. Tests in
  `SQLiteStoreWeeklyWindowsTests`.
- After a relaunch, the current window comes from `weeklyWindowOfLatestPoll`, not from a lookup
  by the restored reading's reset. The restored reading carries only Claude's de-jittered weekly
  reset, and that reset can match another recorded window than the one the poll was written to.
  Every poll that resolved to a window is linked to it (`weekly_window_polls`, one row per poll),
  so the reader returns the record that the account's latest poll resolved to. The latest poll is
  the row the launch restore reads, by the same order: time, then id. The reader returns none
  when that poll recorded no weekly window or its reset was ambiguous. A link per poll, not one per
  window, holds when a clock moved back and the restore's order differs from the order of
  sightings, and after retention, which keeps the highest id. A link goes with its poll row.
  (Tests `ClaudeAccountAdapterTests.testLatestPollsWeeklyWindowSurvivesARelaunch`,
  `SQLiteStoreWeeklyWindowsTests.testLatestPollsWindowIsRecoveredExactlyIncludingNone`,
  `testLatestPollsWindowSurvivesABackwardClockAndRetention`)
- How the code applies "belongs to the window the same reply reports": the window is resolved
  from the weekly reading alone, never from the split. A split is not saved when no row names a
  product; when its `window_started_at` is within 60 seconds of another recorded window's start
  of the same account (and not of this window's accepted start); when that start is more than
  60 seconds after the poll or not before the reset; or when its `as_of` is more than 60 seconds
  before the window's start (the split's own start, else the start already accepted for the
  window, else the reset less the width). Otherwise it is saved, also with no start or no as-of;
  the reset less the width is a fallback, never a bound on a supplied start.
- Grouping a window's jittering resets: a reset joins a record when it is within 60 seconds of
  the record's resets and the record's span stays within 120 seconds, the rule of History's
  window fold. A reset that matches two records records nothing for that poll. The resets
  grouped are the ones the provider reported, not Claude's de-jittered value.
- Which window a reading's week is: the primary when it is a week wide and has a reset;
  otherwise the secondary when it is a week wide or reports no width and has a reset. A
  week-wide primary that has not started does not hide a started weekly secondary.
- The previous window was cut short when the resolved window's latest reset, after this
  reading, is more than 60 seconds past the previous window's latest reset, and the poll was
  more than 60 seconds before the previous window's scheduled reset and not before its last
  sighting. The resolved window's latest reset counts, not this reading's: a reading can rejoin
  a window below its maximum.

Step C:

- The period rule: `LocalReportPeriod.interval(now:calendar:fiveHourStart:currentWeekStart:previousWeek:monthStart:)`
  in `Packages/KvotarCore/Sources/KvotarCore/Attribution/LocalReportPeriod.swift`, pure over the
  starts the caller supplies. `This week` takes the current record's start, or, with no record,
  `QuotaSnapshot.liveWeeklyStart(polledAt:)`; `Last week` takes `previousWeeklyWindow`'s start
  and end (with none, the resolver assumes the seven days before `This week`'s start). An end
  before its start gives an empty span. (tests `LocalReportPeriodTests`)
- The live reading's weekly start applies the checks a split can pass on its own: a row naming
  a product, a start at most 60 seconds after that reading's poll and before the reset, and an
  `as_of` not more than 60 seconds before that start. The record's writer applies the same
  whole-second checks (`WeeklySplit.suppliedStartFits`, `WeeklySplit.isStale`); the check
  against another recorded window stays with the writer.
- The report for a period: `DailyLocalReportReader.report(tool:period:interval:readAt:account:owner:)`
  and `AttributionEngine.periodReport(for:period:interval:now:)`, the same read and fold as
  today's report, with each bound rounded up to the stored whole second except for `Today`,
  which keeps its own cutoff whichever entry point asks
  ([local usage](local-usage.md#todays-local-report)); `DailyLocalReport.identity` and `readAt`; the five project rows,
  `DailyLocalReport.periodSelection(limit:)`. (tests `LocalPeriodReportTests`,
  `AttributionEngineTests.testPeriodReportReadsOnlyTheLiveAccountsSessions`)
- Keeping a report after a failed read: `LocalReportRetention.retained(_:for:)` with
  `AttributionEngine.periodIdentity(for:period:start:)`. (tests `LocalReportRetentionTests`)

Step D:

- The steps and the opening step: `UsageBreakdownPeriods` in
  `Packages/KvotarUI/Sources/KvotarUI/Model/UsageBreakdownPeriods.swift`, pure over the reading
  the header draws and the header's `AccountLimitSelection`. A primary with no reported width is
  never given a `5-hour` step: the step, the five-hour span and an estimate against the
  five-hour limit all need the width in the reading. (tests `UsageBreakdownPeriodsTests`,
  including the real Team and weekly-only Codex shapes)
- Which span a period reads for the reading on screen: `LocalReportPeriod.span(snapshot:polledAt:restored:account:store:now:calendar:)`
  and `LocalPeriodSpan` / `LocalPeriodReportState` in
  `Packages/KvotarCore/Sources/KvotarCore/Attribution/LocalPeriodSpan.swift`. A live reading finds
  its week by its own reset, a restored one through `weeklyWindowOfLatestPoll`; a failed lookup is
  `lookupFailed`, never "nothing recorded" and never bounds nobody can know. A successful lookup
  that finds no adjoining record (and an account that is not identified) gives `Last week` as
  `LocalPeriodSpan.assumed`: the seven days before `This week`'s start, drawn and compared like
  any span (`sameWindow` compares the bounds), and always dated in the title
  (`DisplayFormatter.shortWeekDates(period:assumed:span:)`). Expired windows are degraded first, as the header's
  selection degrades them. A week's bound comes from the record's exact values
  (`WeeklyWindowRecord.periodStart`, `periodEnd`: the supplied start, else the latest reported
  reset less the width, each with its fraction), so a week read from the record and one read
  from the live reading count the same requests; the reader then rounds the bound up, as every
  period bound. Belonging, freshness, reset matching and the adjoining-week check keep the
  whole-second values. Two readings of one reset in the same whole second keep the larger exact
  value, so the exact reset never moves back. A row with no exact value keeps its whole-second start, which can be up
  to one second earlier than the provider's own when that carried a fraction. (tests
  `LocalPeriodSpanTests`, `LocalPeriodReportTests.testAFractionalProviderStartCountsFromTheNextWholeSecond`,
  `testAMissingStartWithAFractionalResetCountsTheSameThroughRecordAndReading`,
  `testAnExactLegacyStartKeepsTheRequestAtItsSecond`,
  `testASameSecondResetWithoutTheFractionKeepsTheOpenWeeksStart`,
  `testASameSecondResetWithoutTheFractionKeepsTheFinishedWeeksEnd`;
  `SQLiteStoreWeeklyWindowsTests`, the fractional-start cases and
  `testASameSecondResetKeepsTheLargerExactValue`; for the assumed week
  `LocalPeriodSpanTests.testLastWeekIsTheAdjoiningRecordAndAssumedWithoutOne`,
  `testAnIdentifiedAccountWithNoRecordAssumesTheWeekBeforeThisWeek`,
  `testAnUnidentifiedAccountUsesTheReadingAndAssumesLastWeek`;
  `DisplayFormatterLocalActivityTests.testAnAssumedLastWeekDrawsProjectsAndAlwaysShowsItsDates`;
  `PollCoordinatorAccountSwitchTests.testAnAssumedLastWeekReadsTheSevenDaysBeforeThisWeek`,
  `testAHeldAssumedWeekIsNotDrawnUnderADifferentRecordedWeek`,
  `testAHeldAssumedWeekStaysDrawnUnderARecordedWeekWithTheSameBounds`)
- A reading's spans: `ReadingSpans` (the coordinator's number for the reading, every period's
  `LocalPeriodSpan`, and `validUntil`, the first window expiry) from `LocalReportPeriod.spans`
  and `QuotaSnapshot.windowsValidUntil`; resolved by `PollCoordinator.resolveSpans(for:)` after
  the poll's write attempt and before `AppViewModel.apply` / `applyCached`, which take them with
  the reading, and the reading is recorded as published (`PollCoordinator.published`: number,
  snapshot, poll time, restore status) in the same step. `PollCoordinator.refreshReadingSpans`
  resolves them again from the published reading's own inputs, for the reading number it is
  given: when they expire (`AppViewModel.onReadingSpansExpired`, carrying that number) or a read
  request finds them unknown or the shown period's lookup failed; the result is handed over only
  while that reading is still published, and the shown period is read again only when no report
  is held for its new window and its lookup no longer fails. A cached redraw
  (`evaluateStaleness`, `reevaluateFromCache`) captures the published reading and draws only
  while it is still published and the snapshot drawn is its own
  (`PollCoordinator.redrawStillBound`); every hand-over to the view model renders at
  `PollCoordinator.clock` at that moment, while engine calculations keep the evaluation's time.
  A new poll handed over without its spans draws no period report. Which held report is drawn: `PeriodReports`
  (entries and the reading's spans), `PeriodReportEntry` (state and the span read) and
  `PeriodReports.drawable`. (tests
  `AppViewModelUsageBreakdownTests.testIdenticalReadingsWithDifferentSpansNeverShareADrawnReport`,
  `testExpiredSpansDrawNothingAndAreAskedForAgainOnce`,
  `testAnEndedWeeksReportIsNotDrawnUnderTheNextWeek`; `DisplayFormatterLocalActivityTests.testYesterdaysFailureReadsAsLoadingAfterMidnight`;
  `PollCoordinatorAccountSwitchTests.testALocalRedrawHeldAcrossTheNextReadingWithItsReportHeldIsDropped`,
  `testALocalRedrawHeldAcrossTheNextReadingWithItsReportPendingIsDropped`,
  `testAnExpiryWhileTheNextPollIsInProgressResolvesTheReadingOnScreen`,
  `testAFailingLookupIsRetriedOnlyOnTheNextReadRequest`,
  `testAFailedPollsStaleRedrawHeldAcrossMidnightDrawsNoYesterday`,
  `testALocalDeltasStaleRedrawHeldAcrossMidnightDrawsNoYesterday`)
- The section's render data and its copy: `LocalActivitySection`,
  `DisplayFormatter+LocalActivity.swift` (`localActivitySection`, `elsewhereRow`,
  `shortWeekDates`, `monthSinceLine`, `newestRequestLive`); the cards in `ExplanationRegistry`
  (E-25 `breakdownTitle`, E-26 `byProject`, `breakdownTitleCard`); the view
  `Views/Sections/LocalActivitySectionView.swift`, which draws the rows
  `LocalActivitySection.visibleRows(projectsExpanded:)` decides, with the in-place expansion held
  by `AppViewModel.expandProjects` / `projectsExpanded`. (tests `DisplayFormatterLocalActivityTests`,
  `DisplayFormatterElsewhereRowTests`, `UsageBreakdownOverflowTests`, `ExplanationRegistryTests`)
- The period pick, per tab for the session, and the period reports: `AppViewModel.selectPeriod`,
  `shownPeriod`, `applyPeriodReport`, `onRequestPeriodReport`; the diagnostics snapshot records
  the title, the projects heading and the Elsewhere row under constant sites. (tests
  `AppViewModelUsageBreakdownTests`, `AppViewModelExplanationSnapshotTests.testALongPeriodRecordsOnlyWhatItDraws`)
- The reads: `PollCoordinator.refreshPeriodReport` / `finishPeriodRefresh`, run when a period is
  picked and at every daily refresh; a failed read keeps an earlier report only for the same
  identity, today's included (`LocalReportRetention`), and a period's only when the span it was
  read for names the window asked for (for `Last week`, the same end), keeping that span. A read
  reads the span the reading on screen resolved its period to (`AppViewModel.currentSpan`);
  while that is unknown, the reading's spans are resolved first. A finished read is handed over
  only when the span it was read for names the same window as the span the reading on screen
  resolves to at the moment of the hand-over; otherwise it is dropped and read again. A request for the same window during a read does not discard it: the
  result is handed over, then the coalesced read runs. The view is rendered at the hand-over's
  time (`PollCoordinator.clock`), never the read's, and a today read that crosses midnight is
  dropped and read again. (tests in `PollCoordinatorAccountSwitchTests`, among them
  `testARequestForTheSameWindowStillPublishesThenReadsAgain`,
  `testAReadOfAWeekThatEndedMeanwhileIsNeverHandedOver`,
  `testTheHandOverDecidesOnTheReadingAsItIsAfterTheRecheck`,
  `testAWeeklyReadReleasedAfterTheFiveHourExpiredLeavesItGone`,
  `testATodayReadHeldAcrossMidnightIsNotHandedOver`,
  `testASuppliedStartAcceptedOnlyAtTheLaterPollNeverDrawsTheFallbackWeek`,
  `testAResetlessFiveHourGoingToTenPercentIsUnavailableNotEmpty`,
  `testAFailedWriteThenASuccessfulRetryNeverDrawsTheWeekendProject` and
  `testAFridayReadPendingAcrossTheRetryIsNeverHandedOver`)

Step E:

- The setting: `UsageBreakdownSettings` (`productsEnabledKey`, `isEnabled(_:)`) in
  `Packages/KvotarCore/Sources/KvotarCore/Attribution/UsageBreakdownSettings.swift`; read by
  `PollCoordinator.refreshProductsSetting` at launch (`restorePersistedSnapshots`), after every
  poll and at every read request (`noteReadRequest`), handed to
  `AppViewModel.setProductsEnabled`. (tests `ProductSplitResolutionTests.testTheSettingsValues`,
  `testTheDocumentedOffAndOnLinesWork`; `PollCoordinatorProductViewTests.testTheSettingOffHidesProductsOnBothTabsAndStillSaves`,
  `testTheSettingIsReadAtEveryReadRequestAndAFailedReadHides`, `testTheSettingIsReadAtLaunch`;
  `AppViewModelUsageBreakdownTests.testOneSwitchForBothTabs`)
- One rule for saving and drawing: `WeeklySplit.validity(reset:acceptedStart:fallbackStart:otherStarts:polledAt:)`
  with its named result, called by the writer (`validSplitRows`) and by the display.
- One read: `SQLiteStore.weeklyProductEvidence(tool:account:reading:restored:polledAt:includeRows:)`
  returns, in one read transaction, the current window's lookup (`WeeklyWindowLookup`: found,
  none, ambiguous), the adjoining previous record, each one's saved split (`SavedSplitRead`, per
  week, so one week's failed read leaves the other) and whether the reading's own split fits.
  (tests `ProductSplitResolutionTests`)
- Which split each week has: `ProductSplit` (`live`, `saved`, `none`, `assumedWeek`,
  `unavailable` with its reason) and `ProductResult` with its `ProductEvidence` (account, window,
  recorded or assumed), resolved by `ProductSplit.resolve` and
  `LocalReportPeriod.resolveReading(...)` with the reading's week spans from the same read, kept
  in `ReadingSpans.products` and drawn through `PeriodReports.currentProducts`. A refresh of the
  spans (`PollCoordinator.refreshSpansOnly`) reads no split row and keeps a week's products only
  while their evidence is unchanged. A failed read is tried again by
  `PollCoordinator.retryProductsIfNeeded` at the popover opening, a period pick that requests a
  report, a wake or a calendar change, deferred while a poll of the tool has begun its write and not published or finished,
  and dropped at delivery if the reading or account changed or a poll wrote meanwhile
  (`AppViewModel.applyProducts`). (tests `PollCoordinatorProductViewTests`)
- The render data: `DisplayFormatter+ProductView.swift` (`productParts`, `productView`,
  `productRow`, `noSplitLine`, `Fmt.spelledAge`, `Fmt.dayAndClock`); `LocalActivitySection.View`,
  `ProductView`, `ProductRow`, `ProductSegment` and the new `VisibleRow` cases; the cards E-27 to
  E-30 in `ExplanationRegistry` (`productCard`); `Theme.productPalette`. The view choice:
  `AppViewModel.pickedView`, `selectView`; the `By project` card is hover-only
  (`explainable(…, pinsOnClick: false)`). The diagnostics snapshot records a
  product element by its ID and constant site only. (tests `DisplayFormatterProductViewTests`,
  `AppViewModelUsageBreakdownTests`, `AppViewModelExplanationSnapshotTests.testAProductViewRecordsItsElementsWithoutNamesOrFigures`,
  `ExplanationRegistryTests`, `ThemeContrastTests.testProductColoursReadAsGraphics`,
  `testNoProductColourIsAStatusColour`; previews and composition frames in
  `Previews/ProductViewPreviews.swift`)

Step F:

- The request: `CodexWhamHTTPClient.fetchPlanLimitHistory(binding:)` and `historyURL`, on its own
  fetcher (`CodexURLSessionFetcher.noRedirects()`, never wrapped by the capturing fetcher),
  composed for the app by `CodexAdapterComposition.webClient`; the lenient decode
  `CodexPlanLimitHistory`; one read of the sign-in file for the token, its fingerprint and its
  identity (`CodexAuthFileReader.signInRead()`, `CodexSignInIdentity`, `identityNow()`). Tests
  `CodexHistoryRequestTests` (the formed request under the real fetcher, a 302 never followed,
  the statuses, the decode, the binding, a switch there and back by rename and in place, an
  unrelated file in the Codex home that changes nothing, a linked file or home that gets no
  binding (`testALinkedSignInGetsNoBinding`), nothing captured; fixture
  `plan_limit_history_personal.json`).
- The binding: `CodexAccountAdapter` keeps `CodexHistoryBinding` in memory, set by an
  identified reading of a file that names a workspace (the web path only when
  `CodexWhamResult.sentFingerprint` equals the adapter's reads), cleared when a poll starts;
  `CodexHistoryReading` is what the coordinator sees (`historyBindingSerial(for:)`,
  `fetchWeeklyHistory(serial:)`, `signInChanges()`).
- What is saved: migration `v30_codex_week_reports`; `SQLiteStore+CodexWeeks.swift`
  (`beginHistoryAttempt`, `acceptHistory` with its `CodexHistoryTicket` and
  `CodexHistoryRevocation`, `codexWeekReports`, `clearHistoryRefusal`); `CodexWeekReport`,
  `CodexHistoryOutcome`. Tests `SQLiteStoreCodexWeeksTests`.
- Matching and the gate: `CodexWeekMatch.report(for:among:records:)`, `missing(...)` (since
  step G `need(...)`, below),
  `CodexHistoryGate`; `ProductSplit.codexWeek` and `ProductSplit.codexLastWeek`, resolved for a
  bound reading only (`LocalReportPeriod.resolveReading(…, codexBound:)`). Tests
  `CodexWeekMatchTests` (among them `testAnAmbiguousMatchAsksForNothingEvenWhenUnfinished`),
  `ProductSplitResolutionTests`, `SQLiteStoreCodexWeeksTests.testFractionalTimesNeverShortenALimit`.
- The schedule: `PollCoordinator.runHistoryStep` inside the sleeper slot
  (`sleepRespectingHold(…, before:)`, bounded by the poll's time in `runBounded`; the ticket
  revoked on cancellation), `historyNumber`, the retry guards in `retryProductsIfNeeded`,
  `historyRateLimited`. Tests `PollCoordinatorCodexHistoryTests` (among them
  `testCancellingTheSlotAfterDeliveryChangesNothing`, and through the real loop
  `testTheLoopTakesAHistoryRefusalsOwnDeadline`, `testTheLoopIsNotHeldByADelayedReservation`,
  `testTheLoopKeepsItsTimeThroughAnEightSecondSuccess`,
  `testTheLoopDoesNotPollThroughAHoldWhoseBookkeepingIsBlocked`;
  `testAQueuedWriteAfterThePollsTimeIsRefusedByTheDatabase`,
  `testAStepWaitingWhileAnotherSignInIsProvenLiftsNothing`,
  `testALinkInstalledAfterThePollGetsNoReservation`,
  `testALinkInstalledWhileTheReservationWaitsSpendsNothing`,
  `testTheLoopIsNotHeldByAWriteThatCanNoLongerLand`,
  `testAnAcceptedWaitReachesTheSleeperBeforeItsBookkeeping`,
  `testARefusalIsLiftedByASwitchSeenAfterARelaunch`,
  `testNothingMissingSendsNothingAndReservesNothing`, `testARefusedHistoryLeavesTheMeterAndItsAge`,
  `testAnEarlyResetWeekIsMatchedOnceAndNotAskedAgain`,
  `testARetryPausedAcrossAHistoryCommitIsDropped`,
  `testAnAcceptedRefusalLetsTheRepairedReadRecover`,
  `testAFiveHourExpiryAfterAHistoryCommitKeepsWhatTheReadingHeld`),
  `PollCoordinatorProductViewTests.testTheSettingOffHidesProductsOnBothTabsAndStillSaves`,
  `testAnUnboundCodexReadingShowsNoLastWeekLine`.
- The render: `DisplayFormatter+ProductView.swift` (`productName(key:tool:)`, the Codex total,
  `isCodingAgent` for Codex), E-27·codexWeek in `ExplanationRegistry`. Tests
  `DisplayFormatterProductViewTests` (the Codex cases), the matched Codex `Last week` preview
  (`ProductViewPreviewFixture.codex`, also in the composition snapshots),
  `AppViewModelExplanationSnapshotTests.testACodexWeekRecordsItsElementsWithoutNamesOrFigures`,
  `ExplanationRegistryTests`.

Step G:

- The choice: `CodexWeekMatch.lastWeek(current:readingReset:records:reports:thisWeekStart:now:)`
  returns `LastWeekChoice` (`week(LastWeek)` with its bounds, record, saved week and end,
  `none`, `ambiguous`); `CodexWeekMatch.need(choice:reports:records:now:)` says why the gate is
  open or closed (`Need.logReason`). `LocalReportPeriod.codexLastWeek(snapshot:polledAt:evidence:now:)`
  builds the choice from one evidence read, for the spans (`weekSpan`), the products
  (`ProductSplit.resolve(…, codexLast:)`, `ProductEvidence.Window.report` for a week known only
  from OpenAI) and the coordinator's `historyMissing`. `LocalReportPeriod.span(…)` for the two
  weeks goes through `resolveReading`, so there is one week rule. Tests
  `CodexWeekMatchTests.testLastWeekIsTheNewestFinishedWeek`,
  `testAnUnfinishedRecordIsNotAPreviousWeek`, `testAmbiguityCountsOnlyAtTheWinner`,
  `testANewestReportWithNoStartIsAssumedButKnown`, `testAReportsDatesMustFitAfterClamping`,
  `testWhatIsMissingAcrossAGap`, `testWhatIsMissing`,
  `testAReportMatchingTheCurrentResetIsNeverLastWeekEvenUnlinked`,
  `testTwoReportsOfOneUnfinishedRecordAreAmbiguous`;
  `ProductSplitResolutionTests.testAGappedCodexWeekIsOpenAIsWeek`,
  `testAGappedCodexWeekNeedsNoCurrentRecord`, `testAnUnfinishedRecordNeverDisplacesAFinishedWeek`,
  `testACodexWeekCutShortEndsAtOpenAIsEnd`, `testAGappedClaudeWeekStaysAssumed`,
  `testASavedReportWhoseDatesRunBackwardsIsKnownButAssumed`,
  `testASavedReportInsideThisWeeksFirstMinuteIsThisWeeks`,
  `testAReplacedPeriodsSingleReportIsLastWeekWithNoOlderWeek`,
  `testTwoReportsOfAReplacedPeriodAreAmbiguous`;
  `LocalPeriodReportTests.testACodexReportEndingInsideThisWeekIsClampedSoARequestCountsOnce`,
  `testACodexRecordEndingInsideThisWeekNeverCountsARequestTwice`.
- One unit on screen: `PollCoordinator.keepingCodexLastWeek` at a windows-only refresh, the
  retry handing the span over with the products (`AppViewModel.applyProducts(…, spans:)`).
  Tests `PollCoordinatorCodexHistoryTests.testAFirstSaveUnderAnAssumedWeekShowsWithTheNextReading`,
  `testARevisedWeekKeepsItsDatesProjectsAndFiguresUntilTheNextReading`,
  `testAFailedCodexLastWeekLookupRecoversAsOneUnit`.
- The gate on the real shape: `PollCoordinatorCodexHistoryTests.testAGappedPreviousWeekShowsOpenAIsWeekAndAsksNothingMore`,
  `testAMissingReportIsAskedForOnTheFirstLaterCycle`,
  `testAMissingReportIsAskedForOnTheSecondLaterCycle`,
  `testWithNoCurrentRecordACompleteRecordedWeekAsksNothing`,
  `testTwoReportOnlyWinnersWithinAMinuteAskNothing`,
  `testTwoReportsMatchingTheWinningRecordAskNothing`.
- The title: `DisplayFormatter.shortWeekDates(period:assumed:span:tool:thisWeekStart:)`, passed
  `This week`'s start for Codex only. Test
  `DisplayFormatterLocalActivityTests.testAGappedCodexLastWeekShowsItsDates`.
