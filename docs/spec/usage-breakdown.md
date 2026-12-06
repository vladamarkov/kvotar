---
summary: The agreed rules for a popover section that is not built yet — `USAGE BREAKDOWN`, which replaces `LOCAL ACTIVITY · TODAY` — its period steps and which one opens, the two views (by product, from the provider; by project, from this Mac), where the Elsewhere estimate moves, what Kvotar saves of Claude's weekly split and of Codex's finished weeks, the one new provider request (Codex's weekly history) with its account binding, timing and refusals, the hover cards, and the hidden off switch.
read_when: Building or changing the Usage breakdown section, its period switch or its view switch; the period-aware local report by project; where the Elsewhere estimate is shown; decoding or saving Claude's `seven_day_breakdown`; the record of weekly windows and their two ends; the Codex weekly history read, its account binding, its timing, its refusal handling or its diagnostics routing; the section's hover cards; the `usage_breakdown_products_enabled` setting.
---

# Usage breakdown

## Questions for owner

1. **Copy drafted here, not yet approved.** The hover cards marked *draft* in
   [Hover cards](#hover-cards) were written for this page: the Codex wording of the monthly
   cards, the five-hour title card, the two shortened total cards, and the period-neutral
   wording of four existing cards. The cards not marked are the maintainer's wording.
2. **Names for Codex's products.** Codex's history gives each product a key and no display name
   (`cli`, `desktop_app`, `exec`, `work_desktop`, `work_mobile`, `work_web` so far). The draft
   table in [By product](#by-product) names the known keys. What should an unknown key show:
   the key as sent (the draft), or `Other`?
3. **A five-hour window that is not open.** The 5-hour step exists while the reading carries a
   five-hour window, started or not. With no five-hour window in the reading (a Claude account
   between sessions), this page gives no 5-hour step and opens on `Today`. Today's section
   instead recaps the last ended window ([local usage](local-usage.md#from-requests-to-figures)).
   Keep the recap as a 5-hour step, or drop it as drafted?
4. **Retention of the saved splits.** Drafted as permanent, like every table the retention job
   does not name ([storage](storage.md#permanent-means-permanent)): a few rows per week, no
   content. The section reads only the current and the previous week.
5. **When a Codex period is final.** Drafted: a period awaits revision while its
   `accounting_complete` flag is not true. One reply is the whole evidence (see
   [Known gaps](#known-gaps)).

## Decided

The maintainer ruled on items 1 to 12 on 2026-12-06 and on items 13 to 16 on 2026-12-07. **None
of it is built.** The code changes are the rows of *Known gaps*; they land on one branch, in the
steps of [How it lands](#how-it-lands).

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

## About this page

This page is the agreed specification for work that is **not built yet**. Until a step lands,
the pages it names describe what the app does; each carries a short pointer here. As each step
of [How it lands](#how-it-lands) is built, its pull request rewrites the pages named for it and
moves the matching rows out of *Known gaps*.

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
| **Weekly window** | The account's weekly allowance window: the secondary window, or a primary window a week wide ([quota readings](quota-readings.md#the-vocabulary)) |
| **Scheduled end** | The reset time the provider reported for a window |
| **Observed end** | The moment Kvotar first saw that window replaced by a later one |
| **Saved split** | The latest valid split Kvotar kept for one account and one weekly window |
| **Dated view** | A finished-week split that matches none of the account's windows, shown under its own date |

## The section

`USAGE BREAKDOWN · <PERIOD>` sits where `LOCAL ACTIVITY · TODAY` sits today, in both tabs, and is
always drawn. Top to bottom: the title, the period switch, the view switch where it applies, then
the rows of the chosen view.

**The steps come from the reading, never from the tab or the plan name:**

| Step | Exists when | Covers |
|---|---|---|
| `5-hour` | The reading carries a five-hour window, started or not | From the window's start to now |
| `Today` | Always | Local midnight to now ([local usage](local-usage.md#todays-local-report)) |
| `This week` | The reading carries a weekly window | From the weekly window's start to now |
| `Last week` | The reading carries a weekly window | The weekly window before it, to its observed end |
| `This month` | The reading carries a monthly limit ([credits](credits-and-monthly-limits.md#which-account-shows-what)) | From the cycle's start to now |

- **A Team seat with windows and a spend cap has no `This month` step.** Its cap is the
  organisation's usage credits, not a monthly quota; the credits card stays where it is.
- **The cycle's start** is the monthly limit's own: the next reset less one calendar month, in
  UTC (`MonthlyLimit.cycleStart`). The rolling 30-day value keeps its own span.
- **The title names the period** (`USAGE BREAKDOWN · THIS WEEK`), and adds the dates when a
  weekly window was shorter than seven days (`USAGE BREAKDOWN · LAST WEEK · 3–4 NOV`).

**Which step opens.** The section reads the limit the header chose
([account summary](account-summary.md#which-limit-is-the-hero)) and opens on its period:

| The header leads with | The section opens on |
|---|---|
| A five-hour window with a value | `5-hour` |
| A weekly window: a block on the weekly, or a Codex account whose only window is a week wide | `This week` |
| A monthly limit | `This month` |
| Anything else: the `——` placeholder, a window of another width | `Today` |

- **A Claude account with a weekly window and no five-hour window opens on `Today`.** The
  header keeps the empty five-hour slot and shows `——` there, so there is no period to follow;
  `This week` is one click away. Changing which limit leads the header is not part of this work.
- **The opening step is chosen on each open and at a tab switch.** A click on another step holds
  until then and changes nothing outside the section: not the header, the recommendation,
  `OTHER LIMITS` or the value section.

## Two views

- **`By product | By project`, drawn only in a period that has a split.** Other periods show the
  project view with no switch.
- **A period with a split opens on products.** A click on the switch is remembered across
  periods and tabs for the session, like the tab pick ([popover](popover.md#which-tab-opens)).
- **A dated view is by product only.** The link that opens it shows products and leaves the
  remembered choice alone.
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
- **`Last week` ends at the window's observed end.** Local work is never carried into the window
  that replaced it.
- **Projects are grouped by canonical folder before a name is shortened**
  ([local usage](local-usage.md#todays-local-report)). Sessions with no folder show as
  `(no project)`; the full path stays on hover.
- **The recency marker `◷` sits on the project with the newest request in the period,** only
  when that project is among the five shown. It never moves to another project.
- **The value section does not follow the period.** Its `Today`, `7-day` and `30-day` rows keep
  their own spans whatever step is selected. Today's value comes from the same report as
  today's projects; a report for another period must never feed it.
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
2. **The total:** `31% used` on the left, `of the weekly limit` on the right. A saved split
   reads `31% used · split as of Tue 10 Nov, 2:03 am`. A Codex finished week reads `15% used`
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
- **Codex's keys get display names here,** because its history sends none (Question 2, draft):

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
- **A saved split is labelled by when it was reported, never as the week's final figure.** The
  weekly meter can move after the last split arrived; the card gives the last meter reading
  before the week closed.

### When there is no split

One line above the project list says so. It never prints zeros.

| Case | Line |
|---|---|
| Claude, `This week`, the reading carries no split | `No product breakdown available for this week.` |
| Claude, `Last week`, nothing saved | `No saved breakdown for last week.` |
| Codex, `This week` | `OpenAI reports the split after the week ends.`, then a link to the last reported week when one is saved: `View week ending 11 Nov ›` |
| Codex, `Last week`, no report matches that window | `No breakdown for last week.`, then the same link when a report is saved |

- **A period that has a split shows no such line** when the reader chooses `By project`.
- **Nothing is backfilled.** Kvotar keeps a Claude split from the day the build that saves it
  first runs; an earlier week has none.
- **The Codex line states no delay.** How soon after a week OpenAI publishes is not measured
  (Known gaps).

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
- **Nothing else moves.** The state, the notifications, the forecast and the "since you last
  looked" snapshot (`off_machine_pct`) read the estimate as they do today.

## Weeks and their two ends

- **`This week` and `Last week` are the account's current and immediately preceding weekly
  windows, whatever their length.** Reason: providers end windows early
  ([quota readings](quota-readings.md#resets)). Calendar weeks were rejected.
- **A window has two ends.** The scheduled end is the reset the provider reported. The observed
  end is the moment Kvotar first saw a later weekly window. They differ when a window is ended
  early.
- **Kvotar keeps its own small record of each weekly window,** per account, for both tools: the
  scheduled reset, the width when reported, when the window was first and last seen, the last
  weekly meter reading with its time, and the observed end. It is written on every successful
  poll that carries a weekly window, with or without a split, with or without a five-hour
  window. Reason: today a weekly reading is stored only beside a five-hour reading
  ([storage](storage.md#tables-by-purpose)), and the detailed poll rows are deleted after two
  hours, so after a relaunch nothing else can say where last week ended or what its meter last
  read.
- **The record is read by exact owner** ([storage](storage.md#accounts)): one account's weeks
  are never shown for another, and rows from before accounts were tracked are not used.
- **An unknown stays unknown.** With no record of the previous window, `Last week` shows the
  no-record line and no project list. With a record but no last meter reading, the saved split's
  card drops that sentence.
- **A provider report is matched to a window** by all of: the proven account, the weekly
  allowance, the same width, and a scheduled reset within 60 seconds of exactly one recorded
  window ([quota readings](quota-readings.md#resets) owns the tolerance). The match uses the
  scheduled end; the project list uses the observed end.
- **A report that matches no recorded window gets a dated view,** `WEEK ENDING 11 NOV`, by
  product only, reached from the link in [When there is no split](#when-there-is-no-split). This
  covers an older week and a week that was cut short.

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
2. Its last ordinary reading in this launch succeeded.
3. The sign-in file is present and names a workspace, and that workspace is the reading's.
4. The request carries that workspace in `ChatGPT-Account-Id`.
5. The sign-in file's fingerprint is the same before the request and after the reply. The
   fingerprint stays in memory only.

- **A late result is discarded** when the account switched, the file changed, the user signed
  out, the poll loop was cancelled or the off switch was turned off while the request ran.
- **When the binding cannot be shown, the section shows projects.** No second request is made to
  establish an identity.
- **One working personal account says nothing about Business seats.** Nothing is assumed for a
  plan the reply was never seen on.

### When it is asked

- **At most one attempt per eligible account per 24 hours.** The attempt is recorded, with the
  account's key, before the request is sent, so a relaunch after a failure cannot repeat it.
- **Only while something is missing:** the previous weekly window has no saved report, or a
  saved period awaits revision.
- **Only after a successful ordinary reading,** scheduled by the poll coordinator. The ordinary
  reading comes first: the attempt is skipped while a hold is pending, while polls were refused
  recently, and after a failed poll ([polling](polling.md#the-hold)).
- **Opening the popover or changing the period reads what is saved.** Neither sends a request.

### Refusals

| Reply | What happens |
|---|---|
| 401 or 403 | This optional read stops for that sign-in. No immediate second attempt. The ordinary reading is not marked signed out |
| 404 | "No report for this account". Remembered for seven days |
| 429 | The ordinary reading on screen stays. The wait goes to Codex's shared polling policy, `Retry-After` honoured ([polling](polling.md#when-a-poll-is-refused-http-429)) |
| A timeout, a 5xx, a body that does not decode | The last good saved report stays |

A refusal of this read never freezes, ages or blanks the account's meter, and none of it reaches
user copy ([the copy rule](display-semantics.md#the-copy-rule-no-polling-words)).

### What is saved

Per account and period: the period's id, plan, start, end and window length; the total and each
`surface` row in basis points; the reply's `data_as_of` and its `approximate`,
`coverage_complete` and per-period `accounting_complete` flags; and the time Kvotar read it.

- **A newer reading of a period replaces the whole period in one transaction.** Newer means read
  later with a different total, row set or flag.
- **A period awaits revision while `accounting_complete` is not true** (Question 5).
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
the existing ones. *Draft* marks wording written for this page (Question 1). `[agent]` is
`Claude Code` or `Codex`; `[provider]` is `Anthropic` or `OpenAI`.

| On | Card |
|---|---|
| The title, on `Today` | **Usage breakdown.** Today shows [agent] activity recorded on this Mac since midnight. |
| The title, on `5-hour` (*draft*) | **Usage breakdown.** [provider] breaks usage down by product for the week only. For this period Kvotar shows what this Mac recorded. |
| The title, on `This month`, Claude | **Usage breakdown.** The account reports total spend for this billing cycle. Tokens and sessions show Claude Code work recorded on this Mac since the reset. Elsewhere is an estimate. |
| The title, on `This month`, Codex (*draft*) | **Usage breakdown.** The account reports total credits used in this billing cycle. Tokens and threads show Codex work recorded on this Mac since the reset. Elsewhere is an estimate. |
| The summary line (*draft*) | **On this Mac.** Read from [agent]'s own session files on this Mac. Counts tokens and sessions, not percent of the limit. Says nothing about other computers. |
| `PROJECTS · TOKENS`, and the `By project` button | **By project.** Tokens recorded on this Mac in this period, by project folder. Says nothing about other computers or about percent of the limit. |
| The Elsewhere row, a window estimate | **Elsewhere.** The account meter rose when Kvotar saw no [agent] activity on this Mac. It can miss usage elsewhere while you're coding here. *Estimate · of the 5-hour limit* |
| The Elsewhere row, `—` | **Elsewhere.** Kvotar doesn't have a current estimate for this window. |
| The Elsewhere row, monthly, Claude | **Elsewhere.** Kvotar counts a rise in spend here when it finds no local Claude Code usage it could price in the previous eight minutes. If Kvotar missed part of the cycle, it can't say where that money went. |
| The Elsewhere row, monthly, Codex (*draft*) | **Elsewhere.** Kvotar counts a rise in credits here when it finds no local Codex usage it could price in the previous eight minutes. If Kvotar missed part of the cycle, it can't say where those credits went. |
| The bar and total, a live split (*draft*) | **31% used.** How much of the weekly limit this account has used, as [provider] reported 2 minutes ago. Rows are rounded, so they may not add up to the total. |
| The bar and total, a saved split | **31% used.** Anthropic's split as of Tue 10 Nov, 2:03 am. Last meter reading before the week closed: 33% at 1:58 pm on Wed 11 Nov. Rows are rounded, so they may not add up to the total. |
| The bar and total, a Codex finished week (*draft*) | **15% used.** OpenAI's figures for the week ending 11 Nov, as of 12 Nov. OpenAI marks them approximate. Rows are rounded, so they may not add up to the total. |
| A coding-agent product row (`Claude Code`, `Codex CLI`, `Codex desktop`) | **Claude Code.** Reported by [provider]. Includes Claude Code on every computer signed in to this account. |
| A Claude `<1%` row | **Chats.** Anthropic reported 0% of the weekly limit and 2% of this week's usage. |
| A `— not reported` row | **Other.** [provider] sent no figure for this product. |

- **The saved-split card's last sentence is shorter than the mock-up's,** to stay within 45
  words; the first two sentences are the maintainer's.
- **The summary line's card** ends with the account-grouping sentence for an identified account
  ([explanations](explanations.md#cards-built-outside-the-table)) and carries the age of the
  newest local request in the selected period. The section draws no source line of its own.
- **Three existing cards lose "today"** (*draft*), since their rows now show on `5-hour` too:
  the local-apps card and the cache-hit card say "in this period"; the most-recent card reads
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
- neither tool draws a product view, a view switch, a no-split line or a dated-view link: the
  section shows projects in every period;
- Claude's split is still saved, and nothing saved is deleted.

Reason: the product views rest on undocumented provider fields and one new request. If either
misbehaves, a user or the maintainer can turn them off without a release.

## How it lands

One issue, one branch, one step per session. The branch merges when every step is built, so the
main branch never holds half of the section. The command-line tool stays read-only and its JSON
output does not change.

| Step | Delivers | Pages it rewrites |
|---|---|---|
| **A** | Stop decoding the unused `scope.surface` field of a scoped limit: an object there drops Claude's whole limits list today | [Claude account](claude-account.md) |
| **B** | Decode Claude's split on its own; the record of weekly windows for both tools; the saved split; one additive migration | [Claude account](claude-account.md), [storage](storage.md), [quota readings](quota-readings.md) |
| **C** | The local report by project for any period | [Local usage](local-usage.md) |
| **D** | The section: period switch, project view, the Elsewhere row moved out of the header | [popover](popover.md), [account summary](account-summary.md), [credits and monthly limits](credits-and-monthly-limits.md), [explanations](explanations.md), [display semantics](display-semantics.md), [product scope](product-scope.md), `PATTERNS.md` |
| **E** | Claude's product view, the view switch, the hover cards, the off switch | [explanations](explanations.md), [display semantics](display-semantics.md), [storage](storage.md) |
| **F** | The Codex history read and the finished-week view | [Codex account](codex-account.md), [polling](polling.md), [credentials](credentials.md), [diagnostics](diagnostics.md), [storage](storage.md), [decision 0006](../decisions/0006-accounts.md), `docs/credentials-and-privacy.md`, `docs/safety-checks.md`, `README.md` |

The user-facing network list in `docs/credentials-and-privacy.md` and `README.md` states what the
app does today, so it gains the new request only in step F, with the code.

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

Everything on this page is unbuilt. The code rows name the step that closes them; the evidence
rows are what is not known yet.

| Gap | Today | Proposed fix |
|---|---|---|
| The section does not exist | `LOCAL ACTIVITY · TODAY` shows today only; the Elsewhere estimate is the `Not seen locally` header fact | Steps C and D |
| An object in `scope.surface` drops Claude's limits list | The field is declared as text; one entry that fails to decode removes every scoped limit | Step A. The wider gap, any bad entry dropping the list, stays on [Claude account](claude-account.md#known-gaps) |
| Claude's split is not read | `seven_day_breakdown` is ignored | Step B (saved), step E (shown) |
| A weekly window is not recorded on its own | The weekly is stored only beside a five-hour reading; detailed polls last two hours | Step B |
| The local report covers one day | `DailyLocalReport` reads local midnight to now | Step C |
| Codex's weekly history is not read | No such request | Step F |
| The Codex network test pins one address | `NoRefreshNetworkSeamTests` asserts every Codex web request goes to the usage address | Step F keeps that assertion for ordinary polls and adds a separate test for an eligible history request |
| How soon OpenAI publishes a finished week | One reply was read 4.9 days after its data date; that is an age, not a delay | Read again on a later day, with the maintainer's go |
| Claude's split around a weekly reset | Not observed | Read it off the saved splits once step B has run across a reset |
| Team and Business seats | Not observed on either provider | A tester's capture; until then the section shows what the reading carries |
| What `Chats`, `Code` and `Other` each include | Not known | A small natural-use test |
| A weekly meter that drops with no reset | Seen once on Claude, 50 points, cause unknown | Separate from this work; it also touches forecast and notifications |
| When a Codex period is final | One reply; both periods had `accounting_complete` true | Question 5 |

## Code and tests

None yet. Each step adds its own. Where the work will sit:

- Claude's split and step A: `Packages/ClaudeAdapter` (`ClaudeResponses`, `ClaudeAccountAdapter`).
- The weekly-window record and the saved splits: `Packages/KvotarCore/Sources/KvotarCore/Storage`.
- The period-aware report: `Packages/KvotarCore/Sources/KvotarCore/Attribution`
  (`DailyLocalReport`, `DailyLocalReportReader`), `SQLiteStore+DailyLocal.swift`.
- The section: `Packages/KvotarUI/Sources/KvotarUI/Model` (`LocalActivitySection`,
  `DisplayFormatter+LocalActivity`, `ExplanationRegistry`),
  `Views/Sections/LocalActivitySectionView.swift`.
- The history read: `Packages/CodexAdapter` (`CodexWhamHTTPClient`, `CodexAccountAdapter`),
  `App/PollCoordinator.swift`.
