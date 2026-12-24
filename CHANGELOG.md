# Changelog

User-facing changes per release. Build numbers are in brackets. Contributors are credited by name on
the line of their change. See [changes waiting for release](docs/changes/) for new entries.

## Unreleased

- Plan Check keeps a conflicting saved Codex report from adding an extra week when readings show
  the same allowance continued. Compare plans shows how many periods are available when the history
  is short and returns to the verdict when you change the range.
- Plan Check now counts the first reading of a new Codex week and keeps the last usable reading when a week disappears early.
- History opens where you clicked: under the Kvotar icon, or level with the Kvotar window it was
  opened from, at the size you left it. Going back to History while it is open brings it forward
  as it was, on the period you picked. ⌘W closes it and ⌘Q quits Kvotar, and Plan Check opened from
  History opens over it.

## [0.3.0 beta.19 (28)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.19) — 2026-12-23

- Plan Check no longer suggests a larger plan under a Keep heading: the tab offers Compare plans
  instead, and says why keeping your plan wins when a limit ran out once or a few times and you got
  through. Where a smaller plan can't be checked, the reason is one of the tab's lines.
- The Plan Check option to hide a suggestion is gone; a suggestion you hid before shows again.
- The Plan Check window opens taller, unless you resized it yourself.
- Compare plans keeps its header still while you drag, gives its verdict in one line with the rest
  under Details, and draws your recorded use on a fixed scale with the selected allowance as a moving
  track with a marked end that never hides use past it. Each limit has one name across the sheet,
  numbered where a model has two of the same. Codex windows that end on the same day are told apart,
  and the Codex plans next to yours are named under the slider.
- After you answer how often limits changed or delayed your work, Plan Check repeats it in the
  same words (`You said limits changed or delayed your work a few times.`).
- Estimated token value now uses the published API rates for Claude Opus 5.6 and Sonnet 5.6.
- The menu bar keeps colour for amber and red: a healthy tool's dot is drawn in the menu bar's own
  ink, a cached or missing reading is a hollow grey ring, and there is no blue. Each empty row has
  one mark in every style: `—` no window open, `––` no reading, `…` loading, and `est` is gone; an
  amber or red warning keeps its colour on these marks. A cached row also changes to `––` once its
  window has ended, unless a balance or a block outlives that window (a monthly balance keeps its
  percentage, a spent weekly stays red), and a reading Kvotar took back stays taken back when the
  bar is redrawn.
- History is now one page with a period switch (7 days, 30 days, 12 months): the limits each tool
  reached and the times it was unavailable, the work done with its estimated value and a square
  for each active day, for Claude and Codex side by side, and a link to Plan Check. The four modes
  and their charts are gone. `N more projects` on Today now opens the list in place.

## [0.3.0 beta.18 (27)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.18) — 2026-12-22

- Kvotar no longer warns of a usage jump when Codex briefly withdraws a weekly limit and brings
  it back, and a held jump warning reads `Usage jumped recently.` instead of `+0%`.
- Estimated token value prices `gpt-6.3-astra` at its published rates ($8.00 input, $0.40
  cached input, $40.00 output per million tokens) instead of the Codex fallback.
- A new Plan Check window has a page for each tool, and an Overview when you use both. From your
  recorded limits and your own answers, it recommends keeping your plan or considering a larger or
  smaller one, extra credits, or asking your company, with the readings behind it. `Compare plans`
  sets the plans side by side, and you can say who pays and the prices you pay. It sends nothing.
- The popover shows the Plan Check's recommendation in a row below the limits, with one reason
  under a suggestion to change plans, and the plan beside the quota title; without a
  recommendation the row names the plan. The whole row is one button that opens Plan Check on
  that tool's page; a Plan Check window already open or minimised is brought forward as it is. A
  suggestion can be hidden in the Plan Check window.
- An extended diagnostics file can now include your Plan check choices, and Kvotar asks once before
  it saves one.
- History's Hard blocks now lists every time a limit stopped a tool, also with Over quota
  notifications off and for Spend control, and says how long access was closed where Kvotar saw
  it (`closed about 2h`, `still closed`, `length unknown`). A spent limit that work went on past,
  paid for by usage credits, is listed but not counted.
- History no longer counts a reading taken just after a weekly or 5-hour reset, which can still
  show the old window at 100%, so a past week it showed as reaching 100% that way now shows its
  real peak, and a block it began names no limit.
- History's Explore quota now shows what was recorded before Kvotar began watching an account,
  read once and marked with where it came from: Codex's earlier limit windows, from its own
  records, and the Claude desktop app's earlier readings, as dots. Where Claude has no such
  records but older Claude Code work, it says when its limit history starts.
- Resuming or forking an old session no longer records a limit it hit days ago as if it were hit
  now, or makes Kvotar read your quota early.
- **Quit Kvotar** and ⌘Q work while Compare plans or another Plan Check panel is open. An unfinished
  form in it is not kept.

## [0.3.0 beta.16 (25)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.16) — 2026-12-18

- The menu bar can draw each tool as Pace Bars or Pace Rings: the quota left against the time
  left before its reset, plain while calm, with the time or limit beside it when not. Pick it under
  `Menu bar display` → `Style`; Text stays the default, and `Both (stacked)` is now `Both`.
  (Nikola Zivanovic)
- When no row in the menu bar has a countdown, for example before any window has started, the
  item no longer keeps an empty column for one; it takes the room back when a countdown appears.
  (Nikola Zivanovic)
- Opening Kvotar from Finder or Spotlight, or choosing **Open in Window**, no longer quits the app
  a couple of seconds later. A build made with Xcode 27.3 did that whenever the window's content
  came to a fraction of a point in height.
  (Nikola Zivanovic)
- Codex sessions that Codex has compressed (older than a week) now count in local usage; long-period
  figures can rise once after this update. A past session whose compressed file names another
  account now counts for that account, so it can leave the first account's figures.
- A notification and the popover now show the same `% left` for a limit; the notification could
  read one percent higher.

## [0.3.0 beta.15 (24)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.15) — 2026-12-11

- Resting the pointer on `By product` in `Usage breakdown` shows a card saying what the product
  split counts, like the one on `By project`.
- The Claude and Codex popovers have a compact layout. The limit the menu bar warns about leads,
  with its reset date and time left once; every other limit, including each Fable or Spark
  window, is a row that says how much is `left` and stays visible with everything else closed. A
  model allowance is quiet while healthy, amber from 85% used and red only when used up.
  `Usage breakdown` opens by default; `Estimated token value` (local usage at published API rates,
  in USD), token details, forecast details and inactive usage credits start closed, and a prepaid
  balance stays readable on the closed credits row.
- `Usage breakdown` shows a week's dates at the end of its title row (`This week` through the
  weekly reset, `Last week` as recorded or assumed) and has a help button on every period that
  says what the selected view counts. Estimated runways in the popover round to their precision:
  minutes under 6 hours, whole hours to 2 days, then a date (`around Dec 12`). A calm week whose
  recent usage projects an early stop shows the percentage and `Resets Dec 16`, with the projection
  in Forecast details instead of a green `Won't make it`.
- While usage credits are paying, the popover leads with the amount used this month, the cap and
  who pays, and the menu bar shows the currency symbol in place of the percentage (`CL € ↻38h00m`)
  instead of adding it at the end. The percentage returns as soon as credits stop paying.
- The popover's local activity card is now `Usage breakdown`, with a period switch (`5-hour`,
  `Today`, `This week`, `Last week`, `This month`, as your account has them) showing this Mac's top
  five projects for that period. The estimate of usage from elsewhere moved from the header into
  the card, as an `Elsewhere` row under the period it measures. On Claude's `This week` and
  `Last week` the card opens on Anthropic's own split of the weekly limit by product, with a
  `By product | By project` switch to go back to this Mac's projects.
- Agent work in a git worktree now counts under the repository it was made from in the
  `Usage breakdown` projects and in History, for Claude Code and Codex. Claude's own worktrees
  (`<repo>/.claude/worktrees/…`), past ones included, join their repository's row. A worktree in
  `/private/tmp` that a session is working in right now is recognised by reading the one-line
  `.git` file in that folder; nothing outside `/private/tmp` is opened, so no permission prompt
  appears.
- On Codex's `Last week`, the card can now show OpenAI's own split of that finished week by
  product (`Codex CLI`, `Codex desktop`, `Work web` and others). Kvotar asks
  `chatgpt.com` for it at most once a day, after a successful reading.
- A weekly limit running ahead of its week now stays in the menu bar as amber `wk30%` beside the
  5-hour percentage, in place of the reset countdown, until it is back on pace; it pulses briefly
  when the warning starts instead of flashing a reminder every minute. A weekly turns red, and
  sends *weekly nearly spent*, only when 10% or less is left and the pace would use it up before
  the reset, so 9% left a few hours before the reset no longer alarms. Both Claude and Codex.
- The popover now opens on the limit the menu bar is warning about: while the weekly shows amber
  `wk30%` or red `⚠wk 9%`, the weekly leads with its own verdict, such as `At this week’s pace, it
  will run out before reset.`, and the 5-hour window moves to a row whose colour says whether it
  will last until its reset. A spent weekly reads `Weekly quota exhausted.` with the time until it
  resets. `⚠wk` is drawn in red, and a short runway such as `◔~20m` in its dot's colour.
- A Codex plan with only a weekly limit now follows the same weekly rule: amber when it runs ahead
  of its week, red at 10% or less left with the pace against it, and no longer warns about bad
  timing at 85%.
- When the reading is old, the popover says `Last reading at 9:15 pm.` with a grey `Last known`
  figure instead of a forecast, and the weekly row shows the time of its last reading.
- *Weekly nearly spent* says `Your 5-hour window is fine.` only when the 5-hour window will in fact
  last until its reset.
- A Codex weekly limit that has not started yet now says `not started` in the popover instead of
  a reset date that moved forward on every reading, and no week is recorded until it really starts.
- The first-run notification screen now says what the Over quota and Window reset notices actually
  do: *When you hit a limit. Says when it resets.* and *When the main window resets. A heads-up
  shortly before if it turned red.*

## [0.3.0 beta.14 (23)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.14) — 2026-12-06

- Kvotar follows a Claude account switch, such as moving to another organisation under the same
  login, without a restart. The popover says `Claude account changed` with the new account's email
  and plan, History marks the switch, and no notification is sent for it. A Claude app reconnect
  that leads to the switch shows as one change.
- Each Claude account keeps its own quota history, forecast, notifications and local activity, and
  picks them up again when you switch back. Local activity is counted under the account each Claude
  Code session names. Quota history recorded before this version, and past sessions that name no
  account, are shown under the first account Kvotar identifies. Switching between Claude accounts
  has been checked only with test data.
- The local activity card on the Claude tab ends with `Activity is grouped by Claude account.`
- After this update the Claude forecast starts again from new readings. A block, a limit warning
  or a notice that a window resets soon, already sent before the update, is not sent again.
- At the first launch after this update, local activity shows as loading, and History waits, until
  Kvotar has finished reading which account each past session belongs to.
- If Claude's profile cannot be read for your sign-in, Kvotar keeps showing the Claude reading as
  one unnamed account instead of none.

## [0.3.0 beta.13 (22)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.13) — 2026-12-06

- Kvotar follows a Codex account switch, such as moving between a personal and a Business
  workspace in the Codex app, without a restart. The popover says `Codex account changed` with the
  new account's email and plan, History marks the switch, and no notification is sent for it.
- Each Codex account keeps its own quota history, forecast, notifications and local activity, and
  picks them up again when you switch back. Local activity is counted under the account that
  started each session when the session names an account, also for past sessions. Quota history recorded before this version, and
  past sessions that name no account, are shown under the first account Kvotar identifies.
  Switching between two different email logins is supported but has been checked only with test
  data.
- Codex's `team` plan is shown as Business.
- After you sign out of Codex and sign in again, Kvotar reads the new sign-in on its next reading
  instead of falling back to a slower one until it is restarted.

## [0.3.0 beta.12 (21)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.12) — 2026-12-02

- Connect the Claude app to read account quota when no Claude Code credential exists. Only the
  Connect or Retry click may ask macOS for Keychain access; background activity stays silent.
- Kvotar finds Codex inside the current ChatGPT app again, for people who have only the desktop
  app.
- Estimated values use current prices: Claude Fable 5.2, Claude Haiku 5.5, GPT-6.2 Astra and three
  other new models are priced exactly, older and retired models found in past sessions are priced
  exactly instead of at a general rate, and GPT-5.6 Sol and Claude Sonnet 5.5 cache reads follow
  their current published rates.
- The History window's charts were redrawn. On Explore quota, dates sit along the axis at the
  weekly resets, the card appears as soon as the pointer moves over the chart, the weekly limit
  has its own chart above the strip with each week drawn from the readings Kvotar recorded, and
  selecting a short window lays out its day by the hour under the strip. Partly seen windows are
  faded, the legend is gone, the sentence counts only windows seen to the end, and a window's
  detail opens under its own chart.
- On Hard blocks, each provider's block dots sit in their own labelled band under that provider's
  bars, only blocks on windows of six hours or less are drawn, the coverage note says blocks are
  recorded only while Notify me ▸ Over quota is on, a note that finds no pattern is plain text
  instead of an amber card, and an incident links to its window on Explore quota when that window
  is on the chart.
- On Explore usage, a day with no work draws nothing in the day strip, each provider's lane prints
  its busiest day's figure at the top, and the 30-day breakdown on All groups each provider's
  projects and largest work, Claude then Codex.
- On Weekly recap, the `This week` table spans the reading column, and the oldest, partly covered
  week says which of its days are inside the last 30 days.

## [0.3.0 beta.11 (20)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.11) — 2026-10-08

- Kvotar can be installed with Homebrew: `brew install --cask vladamarkov/tap/kvotar`.
- A session is listed under the folder it started in, and every folder is its own project row.
  Before, one old session launched from a parent folder such as `~/Documents` could absorb every
  repository beneath it.

## [0.3.0 beta.10 (19)](https://github.com/vladamarkov/kvotar/releases/tag/v0.3.0-beta.10) — 2026-10-05

- Source published under the Apache License 2.0.
- On an account with only a weekly limit, the "nearly spent" notice arrives with the red state, at
  15 % left.
- The "menu bar item may be hidden" notice is only sent in the first minute after launch.
- The first-run Privacy screen names the calls the app makes: the quota checks to Anthropic and
  OpenAI, and the daily update check.
- The dialog that turns on extended diagnostics says the saved copy of the database is not redacted.
- The support address in the About panel and in saved diagnostics is on kvotar.com.
- A restarted Codex connection is no longer failed by the old one closing.

## 0.3.0 beta.9 (18) — 2026-10-01

- The account's weekly limit warns on the way down: at half left, a quarter left, 10 % left and spent. The
  two early notices come only when you are running ahead of pace, are silent, and give a daily
  budget.
- On an account with only a weekly limit, "nearly spent" comes at 10 % left instead of 15 %.
- Notices that say you are about to be stopped, or just were, play the system sound; the rest stay
  silent.
- **Notify me** says when macOS shows notifications as banners that hide after a few seconds.
- A "quota exceeded" notice no longer lingers after its window has reset.
- The "menu bar item may be hidden" notice no longer appears for a sleeping display, a locked screen
  or a full-screen app.
- The weekly recap in History states its numbers: change against the previous week, tokens,
  estimated value, active days, and how much of each weekly limit was used.
- Claude's five-hour forecast is steadier: the burn rate mixes the last 18 minutes with the last
  hour.
- New models priced for the estimated token value.

## 0.3.0 beta.8 (17) — 2026-09-21

- A blocked header states its reset once, and the block message counts in hours and names the
  limit.
- Claude Team: when the provider switches the credits meter off after the cap, the organization's
  card stays and shows no made-up zero.

## 0.3.0 beta.7 (16) — 2026-09-21

- Claude Team accounts: the "monthly spend limit" is read as organization-paid usage credits, not as
  a limit of its own. The app says when credits are paying and when the cap is spent.
- Money is shown in the currency your provider bills in. Estimated token values stay in US dollars.
- Codex's local databases are read again when Codex is closed.

## 0.3.0 beta.6 (15) — 2026-09-17

- A nearly spent weekly or monthly limit stays in the menu bar, with what is left and when it
  resets.
- The amber reminder fades out over time and stops once you open the popover.
- When macOS hides the menu-bar item, opening Kvotar again shows a window with the same content.
  **Open in Window** is in the right-click menu.
- A five-hour window that has not started shows no verdict. Per-model limits are recorded on every
  check.

## 0.3.0 beta.5 (14) — 2026-09-15

- Weekly and monthly limits that are running out early are shown in their own colour, with a
  sentence naming the limit.
- A notification before a long limit is spent, not after.
- A long block is announced once, however long it lasts.
- Codex usage today is split by app (Desktop, command line).
- Fast-burn warnings are measured between two real readings.

## 0.3.0 beta.4 (13) — 2026-09-11

- The popover names which limit the big number belongs to, and lists every other limit once.
- Today's local work is ranked by project and model.
- The popover fits the screen, with new colours in light and dark.
- History opens on a weekly recap, with new **Explore quota** and **Explore usage** views.
- Codex no longer goes blank on an exhausted account when one reply field changes shape.
- The live Codex connection works again (the app finds Codex where it is installed now).

## 0.3.0 beta.3 (12) — 2026-09-08

- Work in a resumed Codex thread is counted again, and dropped work is recovered.
- Codex work in an editor extension counts as local from the moment it starts.
- Team-plan accounts are no longer locked out for an hour: the app skips a credits check those
  accounts are not entitled to, and honours the provider's requested wait.
- Usage is checked every two minutes instead of every minute, the pace the provider answers
  reliably.
- More models are in the price table. Captured provider replies in diagnostics have account and
  organization UUIDs redacted.

## 0.3.0 beta.2 (11) — 2026-09-07

First public build. (beta.1, build 10, was not released.)

- The Claude tab keeps your last numbers with **Reconnecting…** while the provider asks it to wait,
  instead of going blank.
- Extended diagnostics are off unless you turn them on, for at most 24 hours.
- The app no longer asks Claude Code to refresh an expired sign-in; it tells you the sign-in expired.

## 0.2.0 prealpha.5 (9) — 2026-09-02

- "Off-machine" is now "Elsewhere".
- History rebuilt into three views: Summary, Explore usage, Hard blocks.
- A session started from a parent folder no longer swallows the projects under it.
- One tool in the menu bar renders as a single compact row.

## 0.2.0 prealpha.4 (8) — 2026-08-31

- The app updates itself: a daily check, and nothing installs without a click.
- **Notify me** shows when notifications are off in System Settings.
- Diagnostics: the tool-version probe keeps only a version line, and email and name are redacted
  from captured replies.

## 0.2.0 prealpha.1–3 (5–7) — 2026-08-24 to 2026-08-26

- Renamed to Kvotar; data from the app's earlier name is copied across on first launch, and the old
  copy is left untouched.
- The menu bar and the popover's quota figures show what is left, not what is used.
- A History window with 30 days of your own usage, and what each limit hit cost.
- Hover cards explain every figure; a line on opening says what changed since you last looked.
- Burn rate on weekly and monthly windows is shown per hour against the window's pace.
- Pricing fixes: one-hour cache writes, per-model pricing, duplicates counted once.
