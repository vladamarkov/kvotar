---
summary: The current rules for the History window — how it opens and lives, the typed arrivals from other surfaces, its four modes (Weekly recap, Explore quota, Explore usage, Hard blocks) with their copy and evidence rules, the 30-day report it reads and whose account it shows, and the quota-window outcome fold that History and the forecast's shadow tables share.
read_when: Changing HistoryWindowController, HistoryViewModel, HistoryDestination, HistoryExperience, HistoryDisplay (any HistoryDisplay*.swift file), HistoryWeeks, the views under Views/History; HistoryReport, HistoryReportReader, QuotaWindowOutcomes, QuotaWindowOutcome, WeeklyLimitOutcome, or the History reads in SQLiteStore+History.swift (limitHits, watchingSince, the hourly reads); what a Hard blocks row is made of; the work-per-1% display gate (windowChangeSummary, qualifyingCycles); or any History copy.
---

# History window

## Questions for owner

1. **What should count as a recorded block?** Ruled on 2026-12-04; see *Decided*, item 2. The
   item keeps its number because other pages point at it.
2. **Whole dollars in the recap and in the work-per-1% row.** The recap rounds an Est. token
   value of $10 or more to whole dollars (`$40`, `Together about $40`), and the allowance panel's
   figure row reads `$<low> – $<high> of work per 1%` in whole dollars. Neither form is on
   [display semantics](display-semantics.md#rounding-and-number-forms), which lists only
   `$12.00`. Record both forms there, or change the code to `$12.00` everywhere? (One of the five
   open term differences; not settled here.)

## Decided

The maintainer ruled on this on 2026-10-04; the code follows it since the History chart
redesign (#25).

1. **Rewrite the out-of-date weekly-exhaustion coverage copy.** The Hard blocks coverage note
   said *Weekly-only exhaustion may not appear*. That was true when the state engine read only
   the five-hour window; it now enters Over quota on a spent weekly too
   ([state](state.md#the-states)), so a spent weekly reaches the same notification path. The
   clause is gone and the `ToolReport.limitBlocks` doc no longer says such a block "cannot" be
   recorded. (Whether a weekly block shows the right reset is a separate, unverified gap; see
   *Known gaps*.)

The maintainer ruled on this on 2026-12-04. Hard blocks follows its first half (the record of
stops, Part A of [stops, past readings and the plan check](stops-and-plan-check.md#how-it-lands));
the Plan check window is built (step 3) and reached through a link in step 4.

2. **Kvotar keeps its own record of stops, and a plan check is in scope.** A block is recorded
   whenever a tool enters Over quota **or** Spend control, in a record no notification switch
   touches; *Hard blocks* reads it ([Hard blocks read the stop record](#hard-blocks-read-the-stop-record)). A separate
   *Plan check* window (not a mode of this one; ruled 2026-12-12) gives one conclusion per tool from
   the developer's own record and suggests at most one next step; it reopens the plan-right-sizing entry
   under *Rejected alternatives*. The
   rules are on [stops, past readings and the plan check](stops-and-plan-check.md).

## About this page

This page is the specification for the History window. It replaces the private UI Spec Part 3 §6
(History window, §6.0 to §6.5) and the approved History contract summary at the top of that
document; the private History decision records still in force (the weekly recap and Explore quota
record, the recap-says-the-numbers record, the limit hits and account changes record with its open
question and its parked period picker, the still-valid parts of the three-mode History experience
record, and the honesty rules of the first History dashboard record); the display gate of the
private quota-change evidence record; and the History parts of the private Implementation
Baseline §15.2 (Navigation and sizing) and §17.1 (the reader notes on `state_transitions` and
`quota_series`). Those are kept as history. Change this page in the same commit as the code it
describes.

IDs such as REV-nn, D-nn or STEP_nnn in code comments are private record IDs;
[REFERENCES.md](../REFERENCES.md) explains them. The rules here stand without them.

Words used here: a **quota window** is the five-hour or weekly (or other provider-reported)
refill period ([quota readings](quota-readings.md#limits-and-windows)). The **History window** is
the standalone window this page describes; it is not the app window
([app lifecycle](app-lifecycle.md#when-the-app-window-opens-and-closes)). *Local activity*,
*Elsewhere* and *Est. token value* are as defined in
[product scope](product-scope.md#terms-a-newcomer-needs).

What this page does **not** own:

| Topic | Page |
|---|---|
| The **History…** menu item | [Menu actions](menu-actions.md#item-details) |
| The popover's `History · last 30 days` footer link and the `N more projects ›` row | [popover](popover.md) |
| Closing the popover or the app window before History opens | [App lifecycle](app-lifecycle.md#when-the-app-window-opens-and-closes) |
| The `% used` exception for the quota chart, colours (`HistoryTheme`), unknown and known-empty wording, number forms | [Display semantics](display-semantics.md) |
| Which state a reading is in, critical states, Over quota and Spend control | [State](state.md) |
| Whether an `over_quota` row is written (group switch, caps, block episodes) | [notifications](notifications.md) |
| Token counting, `DisplayedTokens`, project grouping (`ProjectGrouping`), local days | [Local usage](local-usage.md) |
| Prices, the fallback price and the meaning of `≈`, the not-a-bill line | [Estimated value](estimated-value.md) |
| The work-per-1% series and its math | [Capacity learning](capacity-learning.md#the-work-per-1-series) |
| What the shadow tables do with the fold's windows | [Forecast](forecast.md#shadow-outputs) |
| Tables, what writes them and how long they are kept | [Storage](storage.md#tables-by-purpose) |
| Hover-card timings and grammar shared with the day strip | [explanations](explanations.md) |

## Why it exists

The popover answers "am I safe right now". History answers what happened over the last 30 days:
what mattered last week, how the provider's quota windows ended, where local work went, and what
happened when access stopped. It reads two kinds of evidence with different reach, and keeps them
apart: the local token records, which are permanent and backfilled, and the poll-side records,
which exist only from the day Kvotar started watching.

## Opening and living

- **One window per process, created on first open.** `AppDelegate` builds one
  `HistoryWindowController` at launch; the `NSWindow` itself is made on the first `show`.
  Every later open brings the same window forward. (`App/HistoryWindowController.swift`:
  `show`, `makeWindow`; `App/AppDelegate.swift`, the History block of the launch wiring)
- **Chrome.** Titled `History`; titled, closable, minimisable and resizable; default content size
  860 × 640 pt, minimum content size 560 × 420 pt; centred on first open, then its frame is remembered under
  the autosave name `Kvotar.History`. Why the default width: wide enough for the two-column
  layouts to appear on first open; the minimum still lays out in one column. (`makeWindow`;
  `HistoryView` repeats the minimum)
- **Kvotar stays an accessory app.** The controller never changes the activation policy; it calls
  `NSApp.activate(ignoringOtherApps:)` and makes the window key. Reason: a regular policy would
  grow a Dock icon and an app menu for a window that needs neither. (type comment, `show`)
- **Closing hides it.** `isReleasedWhenClosed` is false, so the next `show` reuses the same
  window with a fresh report. Reason: releasing on close would leave the controller holding a
  freed window. Polling is unaffected.
- **An account change empties it.** When a tool's live account changes, or is first proven, what
  is shown was read for the previous account, so it goes at once (`HistoryViewModel.accountChanged`)
  instead of staying up while the next load runs, and nothing of it comes back: a load that began
  before the change is dropped when it ends, and the load after the change runs. If that load
  returns nothing, the window stays empty until a later load returns a report. Mode, provider and
  selections are the reader's place and stay. An open window loads again; a closed one loads at
  its next open. It also loads again when the one-time session-owner
  pass finishes ([local usage](local-usage.md#sessions-by-account)), and when a past-readings
  import wrote its rows, which the Plan check reads at once
  ([stops and plan check](stops-and-plan-check.md)). (`HistoryWindowController.accountChanged`;
  tests `HistoryViewModelReloadAfterChangeTests.testAccountChangeClearsTheExperienceAndANilLoadKeepsNothing`,
  `testAccountChangeWhileClosedClearsWithoutLoading`, `testSameAccountRefreshNeverBlanks`,
  `testAsResultReadyAsBClearsNeverReappears`,
  `PollCoordinatorAccountSwitchTests.testOpenHistoryRefreshesAtFirstProofAndSwitch`)
- **Every open reloads, and so does every focus.** `show` resets the view (`prepareForOpen`), then
  reloads. `windowDidBecomeKey` only reloads. Reason: a first-launch window fills in as the launch
  backfill lands rows, and re-focusing an open window must keep the reader's place and any
  destination it was sent to. (`show`, `windowDidBecomeKey`)
- **Loading never blanks the window.** A reload already running absorbs a second request. A
  reload that returns no report keeps the previous screen. Before the first report the body reads
  `Reading local records…` while loading and `No local records yet.` otherwise; the report is
  missing only when the app has no database. A small progress spinner sits in the header while
  loading. (`HistoryViewModel.reload`; `HistoryView.body`; `PollCoordinator.historyReport`;
  test `HistoryViewModelSelectionTests.testReloadWithANilReportKeepsThePriorExperience`)
- **One pricing path.** The report is built through the attribution engine's own pricing engine,
  so History and the popover cannot disagree about a dollar
  ([estimated value](estimated-value.md#spans-and-where-each-figure-shows);
  `AttributionEngine.historyReport`).
- **Keys.** Esc drops a day, hour or quota hover card (`HistoryView`, `onExitCommand`;
  `HistoryViewModel.releaseDayPeek`). The quota chart takes ← and → (see *Explore quota*). The controller installs no ⌘W or ⌘Q handling (see Known
  gaps).

## Arriving with a destination

Two doors open the window in its **ordinary opening**: the **History…** item of the right-click
menu (or its `⋯` twin in the app window) and the popover's footer link. Both pass no destination. Ordinary opening means: Weekly recap, the newest
completed week, every mode's provider control reset to `All`, no scope banner, no pinned quota
window, no hover card. (`HistoryViewModel.prepareForOpen`;
`MenuBarController.onOpenHistory`, `AppViewModel.openHistory`; tests
`HistoryViewModelDestinationTests.testNoDestinationKeepsTheOrdinaryOpening`,
`HistoryViewModelNavigationTests.testOpeningResetsEveryModesProvider`)

A link that needs more passes a typed `HistoryDestination`: a mode, an optional provider, an
optional scope (a local day, or a completed Monday–Sunday week), an optional focus, and an
optional banner string. Nothing is a URL and nothing is parsed on arrival. Reason: a string the
receiver parses can drift from the link that built it. (`Model/HistoryDestination.swift`)

| Producer | Destination | On arrival |
|---|---|---|
| Popover `N more projects ›` | Explore usage, that provider, the local day the section described, a `projects` focus, no banner | That day is selected; the day's project rows are what the popover's overflow pointed at |
| A recap evidence link | The mode holding the evidence, the provider where the fact is one provider's, the exact week, a banner | The banner shows; the mode still shows all 30 days |
| A quota window's `Recorded block` link | Hard blocks, that provider, a banner naming the window | The banner shows; no week is scoped |
| A hard block row's `Quota window` link | Explore quota, that provider, a `quotaWindow` focus naming the window by its id, a banner naming the block | The banner shows; that window is selected and its detail pinned; no week is scoped |

- **The day is captured at click time and matched by calendar day.** A midnight between the
  click and the load cannot move the target, and the oldest column, which starts mid-day, still
  matches. A day the page does not have falls back to the page's own default.
  (`HistoryDestination.projects`, `AppViewModel.openProjectHistory`,
  `HistoryViewModel.selectedEntry`; tests
  `HistoryViewModelDestinationTests.testTheDayIsMatchedByCalendarDayNotByInstant`,
  `testAForeignDateFallsBackToTheInitialSelection`, `testProviderIsAppliedBeforeTheDay`)
- **The provider is set before the day**, because changing the provider clears the day selection.
- **Weekly recap is never a link target.** A recap link always points out of the recap at the
  evidence behind a claim.
- **Inside the window, links navigate without reopening.** `navigate(to:)` applies the
  destination and remembers the recap week the reader was on. (test
  `HistoryViewModelNavigationTests.testAnEvidenceLinkOpensItsModeWithARemovableBanner`)
- **The banner** reads `From weekly recap · <provider> · <span>` (provider only when the link
  has one), `From quota window · <provider> · <span>` or `From hard block · <provider> · <date>,
  <time>`. It is built beside the link, so the two
  cannot drift. It carries `Back to weekly recap`, which returns to the recap week the link came
  from, and a clear button (`Clear scope`), which drops the banner and keeps the provider.
  (`HistoryDisplay.recapLink`, `quotaBlockLink`, `blockWindowLink`; `ScopeBannerView`;
  `HistoryViewModel.clearScope`, `backToWeeklyRecap`; test
  `testBackToWeeklyRecapReturnsToTheWeekTheLinkCameFrom`)
- **A window focus pins that window.** The destination names it by `QuotaWindowOutcome.id`
  (provider, reset and width), the id a click selects, so nothing is parsed on arrival. The pin
  is applied after the mode and the provider, whose setters drop it; a reload that no longer
  holds the window drops it silently, and clearing the scope drops it too. The reader's own
  selection then replaces it. (`HistoryDestination.quotaWindow`, `quotaWindowID`;
  `HistoryViewModel.navigate`, `prepareForOpen`; tests
  `HistoryViewModelNavigationTests.testABlockRowsLinkPinsItsWindowOnExploreQuota`,
  `HistoryViewModelDestinationTests.testAQuotaWindowDestinationArrivesPinned`)
- **A scope moves attention; it never re-bases a figure.** A week scope dims quota points outside
  the week and pins the first window inside it, selects the newest active day of that week on
  Explore usage, and highlights event rows inside the week. Every sentence still describes all
  30 days. A scope without a week narrows nothing. The reader's own selection beats the scope.
  (`resolvedQuotaPoint`, `selectedEntry`; tests `testAScopedWeekPinsTheFirstQuotaWindowInsideIt`,
  `testAScopedWeekSelectsADayInsideItOnExploreUsage`, `testAScopeWithoutAWeekNarrowsNothing`,
  `testTheReadersOwnSelectionOutranksTheScope`)
- **An ordinary open after a destination resets it.** (test
  `HistoryViewModelDestinationTests.testAnOrdinaryOpenAfterADestinationResetsIt`)

## Four modes, one report

- **Modes, in order:** `Weekly recap | Explore quota | Explore usage | Hard blocks`, as an
  underline tab row under the title. Weekly recap is the ordinary-open default. Each mode has a
  fixed subtitle under the title (`Weekly recaps and the evidence behind them`, `Explore
  provider-reported quota history`, `Explore recorded local activity`, `Investigate recorded
  interruptions`), and the three evidence modes add a grounding sentence under the mode name.
  (`HistoryExperience.Mode`: `label`, `windowSubtitle`, `evidenceSubtitle`; test
  `HistoryExperienceContractTests.testModeLabelsAreTheDecidedNames`)
- **A provider control on the evidence modes only.** `All | Claude | Codex` (`All`, then one per
  tool in report order), one selection **per mode**: choosing Codex while investigating a block
  does not re-scope Explore usage. Weekly recap has no provider control; it is cross-provider by
  construction, its payload lives once at the root. (`HistoryViewModel.provider`; tests
  `HistoryViewModelNavigationTests.testEachEvidenceModeKeepsItsOwnProvider`,
  `HistoryExperienceContractTests.testRecapIsCrossProviderAndLivesAtTheRoot`)
- **Switching is instant and stored nowhere.** One report builds every mode × provider payload
  up front (`HistoryDisplay.experience`), so a control change reads memory, never the database.
  Changing the provider clears the day and point selection; changing the mode releases a pinned
  quota window; either change drops any hover card and scrolls to the top. Nothing is persisted across opens.
  (`HistoryViewModel`; `HistoryView.content`; tests
  `HistoryViewModelSelectionTests.testProviderChangeClearsTheDaySelectionAndModeChangeKeepsIt`,
  `HistoryViewModelNavigationTests.testChangingModeOrProviderReleasesThePinnedWindow`)
- **SwiftUI computes nothing.** Every string, grouping, total, empty state, chart fraction and
  destination comes typed from `HistoryExperience`; a view multiplies a supplied 0–1 fraction by
  a size and nothing more. Reason: the window cannot then format a figure differently from the
  model its tests pin. (`HistoryExperience` type comment)
- **Header.** Title `History`; the evidence modes carry the eyebrow
  `Last 30 days · <start> – <end>`. (`HistoryScreen.Header`)
- **Footer, always:** `Local Claude Code and Codex records on this Mac · evidence horizons vary ·
  prices v<version> (<date>)`; `prices v<version>` when the table has no date, and no prices
  part when no table stamp loaded.
  (`HistoryDisplay.experienceFooter`; tests `testFooterNamesTheRecordsTheHorizonsAndThePrices`,
  `testFooterWithoutAPricingStampOmitsTheSegment`)
- **Not-a-bill line.** Wherever an Est. token value is visible, `Priced at published API rates
  for each model. Not a bill.` sits with it (`HistoryDisplay.pricingNote`, `recapNotABill`;
  [estimated value](estimated-value.md#the-value-note)).
- **Empty.** When no tool has local work, watching history, account changes, blocks or a
  work-per-1% series, the body reads `No local Claude Code or Codex activity in the last 30
  days yet.`; the mode tabs stay, the provider control is not shown. A tool watched but locally idle is **not** empty: its quota
  and block evidence still show. (`HistoryDisplay.isBlank`, `emptyReportMessage`; tests
  `testEmptyReportKeepsControlsAndSaysSoOnce`, `testAWatchedButIdleToolIsNotBlank`)

### Rules every mode keeps

- **`All` is not a third provider.** No token, session or model figure is ever summed across
  Claude and Codex; the render model has no field for a combined token total. Sessions and
  threads keep their own nouns. A combined Est. token value may appear once, subordinate, only
  when both providers have work. When only one provider has work, `All` drops the provider tags.
  Reason: the two tools count tokens differently
  ([local usage](local-usage.md#counting-tokens)). (tests
  `HistoryExperienceContractTests.testNoCombinedTokenFigureAppearsAnywhereOnAll`,
  `HistoryExperienceExploreTests.testProviderTotalsAreSeparateAndOnlyDollarsCombine`)
- **Each provider keeps its own scale.** On `All`, every local-activity bar (day strip, weekly
  rows, hour chart, ranked-row tracks) is a share of that provider's own busiest bucket. Fractions
  are geometry, never a cross-provider comparison. (`experienceDayStrip`, `providerWeekly`,
  `experienceHourChart`; tests `testAllStripNormalisesEachProviderAgainstItsOwnBusiestDay`,
  `testChartNormalisesEachProviderAgainstItsOwnBusiestHour`)
- **Known empty is not unknown.** A day or week with no work reads `No activity` (and `$0.00`);
  `—` means not recorded or not derivable; an absent group is omitted, never a row of dashes.
  ([display semantics](display-semantics.md#unknown-missing-and-stale); test
  `HistoryExperienceExploreTests.testUnknownOptionalValuesStayAbsentOrDashed`)
- **No polling words, no stated allowance size, no accusation.** Copy never says `steady`, never
  states how big an allowance is, and never claims a provider cut it. The polling-word copy rule
  belongs to [display semantics](display-semantics.md#the-copy-rule-no-polling-words); History's sweep
  is its own list (test `HistoryExperienceChartTests.testNoPayloadEverSaysSteadyOrNamesPollingInternals`).
- **Retired words.** `Est. API value`, `Explore days`, `Cost` and `No typical block time yet`
  never render. (test `testNoRenderedStringUsesRetiredVocabulary`)
- **Recap prose is recomputed on every open and never stored.**

## The 30-day report

`HistoryReportReader.report(now:calendar:)` builds one `HistoryReport`: a period of exactly
30 × 24 hours ending now, and one `ToolReport` per tool (Claude, then Codex), plus the pricing
table stamp. (`History/HistoryReportReader.swift`; `History/HistoryReport.swift`:
`periodDays = 30`)

- **One account per tool** ([decision 0006](../decisions/0006-accounts.md)). Every quota-side
  section of a tool reads one owner, decided once per report (`SQLiteStore.historyOwner`): the live
  account's own rows, plus the rows recorded before accounts were tracked when that account adopted
  them. Another account's rows are never shown. This holds for both tools. When the owner cannot be
  read, no quota-side row is shown, because rows that name no account could be another account's
  adopted history. In the "account not identified" mode the history is its own and is never
  merged into a named account. Local figures read the live account's sessions, plus the sessions
  that name no account when it is the tool's first identified account, whether or not it adopted
  older rows
  ([local usage](local-usage.md#sessions-by-account)); with no account proven yet every session of
  the tool. While a tool's one-time pass over past sessions runs and its live account is the
  tool's first identified account, the report is not read: when the pass starts an open window
  drops its content, and the load waits under the window's own loading state
  (`Reading local records…`) until the pass is done. A report read while a pass started or ended
  is read again before it is published, and a load cancelled while waiting reads nothing. So a
  partial local side is never shown ([local usage](local-usage.md#sessions-by-account)).
  (`PollCoordinator.historyReport`, `holdsLocalRead`; tests
  `PollCoordinatorClaudeAccountTests.testFirstAccountShowsLoadingWhileThePassRuns`,
  `testHistoryReadsAgainAcrossAPassAndStopsWhenCancelled`)
  (`HistoryReportReader.toolReport`; tests
  `HistoryReportReaderAccountTests.testLegacyReadWithNullUnidentifiedAAndB`,
  `testHistoryOwnerFollowsTheAdoptionMark`, `testAdoptedRowsShownOnlyUnderAdopterAndNeverSeedForecast`,
  `testFailedOwnerLookupShowsNoQuotaRows`, `testUnidentifiedHistoryIsNeverAdopted`,
  `testOtherAccountsSessionAddsNothingToTokensProjectsOrValue`,
  `testFirstAccountReadsItsOwnAndUnownedSessions`,
  `testFirstAccountReadsUnownedSessionsWithNoOldQuotaRows`)
- **Rows from before accounts were tracked carry no mark.** They are shown under the account
  that adopted them like its own: no note in any view, and the charts' lines run through the
  moment of adoption without a break. (test
  `HistoryExperienceAccountTests.testAdoptedHistoryIsDrawnThroughWithNoMark`)
- **`Account not identified`** is the caption under the tool's title in Explore quota in the
  "account not identified" mode (Codex with no sign-in file, Claude with a refused profile);
  nowhere else. (test `testUnidentifiedModeIsCaptioned`)
- **Never throws.** A failed read empties that part of that tool's section; the window degrades
  to fewer rows, never a blank page, and never invents a zero or a project. (type comment; test
  `HistoryReportReaderTests.testEmptyCorpusYieldsEmptyReportNotZeros`)
- **Calendar time, never plan windows, for local work.** Reset times exist only in poll data and
  cannot be rebuilt for the past, so local work is bucketed by local calendar day and by 7-day
  span. Reason: a window-aligned report would show nothing from before install, which is what the
  backfill exists to show. (`HistoryReport` type comment)
- **Two horizons, never equated.** Local token records are permanent and backfilled
  ([local usage](local-usage.md)); they can fill the whole 30 days on a new install. Poll-side
  records (quota windows, blocks, account changes, critical observations, the work-per-1% series)
  start at `watchingSince`, the oldest `history_rollups` hour for the tool, and are absent until
  the first rollup exists. To History a `history_rollups` row is one tool-hour of poll readings
  (lowest, highest and last used percent, and the last reset), kept permanently: its oldest hour
  dates the watching, and its primary resets give a block its lockout (see *Hard blocks*). The
  work-per-1% series also reads it ([capacity learning](capacity-learning.md#the-work-per-1-series));
  what writes the table and how long it is kept is [storage](storage.md#the-retention-job)'s. `notification_events` and `state_transitions` are also deleted after
  90 days ([storage](storage.md#the-retention-job)); the 30-day period sits inside that.
  (`SQLiteStore.watchingSince`)
- **Local work reads one table.** Every local figure comes from `local_usage_events` joined to
  `local_sessions`, not from `session_summaries`. Reason: a summary exists only after a session
  has been idle 24 hours, so the latest day would disagree with the totals beside it.
  (`Storage/SQLiteStore+History.swift`, file comment)
- **31 day slots.** The period starts at an arbitrary time of day, so it touches 31 local days;
  the oldest is a sliver, clipped at the period start and marked partial. A day with no work is
  present with zeros. An hourly row lands in the day its hour starts in (exact in whole-hour
  zones, up to an hour of skew in half-hour zones, never a lost token). Day sums equal the period
  total by construction. (`dayBuckets`; tests
  `testDaysCoverEveryLocalDayOfThePeriodOldestFirstWithAClippedFirstDay`,
  `testDaySumsEqualThePeriodTotal`, `testTheSameEventBucketsIntoADifferentDayInADifferentZone`)
- **Five 7-day buckets.** Walking back from now: four full weeks and a two-day remainder marked
  partial. The busiest-week comparison skips the partial one. (`weekBuckets`; tests
  `testWeekBucketsAreFourFullWeeksPlusOnePartialNewestFirst`,
  `testBusiestCompleteWeekIgnoresThePartialBucket`)
- **Projects and sessions.** Project rows are one per stored working directory
  (`ProjectGrouping`), the same basis the popover's daily report uses, so the two lists agree row
  for row ([local usage](local-usage.md#todays-local-report)). That includes the same effective
  project: a worktree session's stored repository when it has one, and a Claude built-in
  worktree's repository by text, in the period rows, the day rows and the session labels
  ([local usage](local-usage.md#worktrees)). Rows are grouped before the top-5
  cut. Top sessions are priced per event model.
  (tests `testReaderGroupsProjectRowsBeforeTruncationAndLabelsSessionsTheSameWay`,
  `testAContainerFolderSessionNeverAbsorbsTheReposBeneathIt`,
  `testDayProjectRowsAreOnePerStoredFolder`,
  `testWorktreeSessionsJoinTheirRepositoryInEveryHistoryView`,
  `testTopSessionsPricePerEventModelAndTruncateToLimit`)
- **Per-model values.** Each model row is priced on its own; a day's value is the sum of its
  rows, and a day row priced at the fallback rate is flagged for the recap's `≈`. Repricing runs
  on every open against today's table. (tests
  `testDayModelValuesAlignWithTheirTotalsAndSumToTheDayValue`,
  `testDayModelValuesMarkFallbackPricing`)
- **Account changes** are the `discontinuity_events` of five kinds (`plan_changed`,
  `window_added`, `window_removed`, `window_width_changed`, `early_reset`), plus `account_rebound`
  (the Claude app, below) and `account_switched`. The rows are the shown owner's, except
  `account_switched` and `account_rebound`, which are read for the whole tool: a switch belongs to
  both accounts it joins and shows under either. A Claude app reconnect is folded into the switch
  it led to: dropped when the first switch after it, before any other reconnect, arrives at the
  account the reconnect names; a reconnect recorded before it named an account folds into the
  first switch within an hour (`reboundFoldWindow`). Otherwise it keeps its own row. Plan rows are collapsed
  on the way out by `PlanChangeStability.settled`: a pair of plan names trading places three times
  or more is two sources disagreeing, not an account changing. Stored rows are untouched.
  (`accountChanges`; tests `testAccountChangesCarryWindowFactsAndCollapseAFlappingPlanPair`,
  `HistoryReportReaderAccountTests.testClaudeReconnectFoldsIntoTheSwitchToItsAccountWhateverTheTime`)
- **Critical observations** are `state_transitions` entries into At risk, Bad timing, Over quota
  or Spend control: an instant and the stored utilization, never an interval, and never why.
  (`SQLiteStore.criticalStateEntries`; test `testCriticalObservationsAreTypedBoundedAndOldestFirst`)
- **Quota windows and weekly limits** come from the fold below. The work-per-1% series is built by
  [capacity learning](capacity-learning.md#the-work-per-1-series) over
  `[max(period start, watchingSince), now)`.
- `evidenceFrom` (the tool's oldest local event) is computed but read only by a dead helper (see
  Known gaps).

## The quota-window outcome fold

`QuotaWindowOutcomes.compute` folds `quota_series` readings into one `QuotaWindowOutcome` per
provider-reported window. It is pure: no store, no clock, no copy. History reads it for Explore
quota and the recap's weekly lines; the forecast's shadow tables read it to choose the windows
they learn from ([forecast](forecast.md#shadow-outputs); `ShadowTablesReader`).
(`History/QuotaWindowOutcomes.swift`)

History's weekly windows (the secondary) also read the weekly samples of polls that left no
`quota_series` row ([the weekly readings](stops-and-plan-check.md#the-weekly-readings)), for the
same accounts and slot. At a second both hold, the `quota_series` reading is the one read, so a
week's last reading before its reset is the one the stop record and the plan check see too.
(`SQLiteStore.quotaSeriesSecondaryRange`)

- **A reading after its own reset is left out.** A reading polled after the reset it reports
  proves nothing of that window, however high it reads: a poll at the boundary can still carry
  the old window's 100 %. So it is neither a window's high-water mark nor its hit, here as in the
  plan check's weeks ([the weekly readings](stops-and-plan-check.md#the-weekly-readings)), and so
  for the forecast's shadow tables too. (`groupedByAnchor`; test
  `HistoryStopRecordTests.testAReadingPastItsOwnResetIsNoHitAndNamesNoLimit`)
- **A window is its reset anchor.** Readings are grouped by the reset time the provider attributed
  them to, not by runs of polls. Two anchors within 60 s are one window, and a group may span at
  most 120 s from its first anchor. Reason: the endpoint wobbles its reset by a second or so, and
  twins interleave in time; the cap stops a drift of one-second steps from swallowing the next
  window. It is the same ±60 s span `SQLiteStore.quotaSeries(resetsAtNear:)` selects. The
  window's reset is the latest anchor in the group. (`anchorJitterTolerance`, `groupedByAnchor`; tests
  `testAnchorWobbleGroupsAsOneWindow`, `testTwoDistinctAdjacentResetsDoNotMerge`,
  `testGroupingDoesNotChainBeyondTheSelectableSpan`, `testIdentityIsProviderScoped`)
- **No window is invented.** A stretch the provider reported nothing for produces no outcome, never
  a 0 % window. (tests `testUnobservedStretchProducesNoWindowAndNoZero`,
  `testEmptySeriesProducesNoWindows`)
- **Width, and why it can be trusted** (`WidthEvidence`), in order: the newest reading in the group
  that stored a width (`recorded`); for Claude, the provider's fixed field width, five hours for
  the primary and seven days for the weekly (`providerContract`); for Codex, a recorded
  `window_width_changed` boundary on the matching side (`recordedChange`); otherwise `unknown`.
  Never from a plan name, a neighbouring window or today's snapshot. A Codex group read across a
  width change, or with conflicting boundaries, stays unknown. An unknown width means an unknown
  start. (`resolvedWidth`; tests `testWidthComesFromTheNewestRowThatCarriesOne`,
  `testClaudeLegacyWidthComesFromProviderContract`,
  `testCodexLegacyWidthsComeFromRecordedChangeBoundary`,
  `testUnprovenLegacyCodexWidthNeverInheritsANeighboursWidth`,
  `testMalformedWidthChangeDoesNotInventCodexWidth`,
  `testRecordedWidthWinsOverAConflictingChangeBoundary`)
- **How it ended** (`Ending`): `earlyReset` or `withdrawn` (from `early_reset`,
  `window_demolished` or `window_removed` events), else `reachedReset`. A break is matched to the
  window it ended by the anchor it names (`window_removed`: the window read last before it).
  It counts only if it is more than 60 s before the scheduled reset and not before the window's
  last reading. Reason: a natural reset logged a few seconds late is not an early end, and a
  window dropped and then restored under the same anchor was not ended by the drop. `endedAt` is
  the break's time for an early end, else the reset. (`breaksByGroup`, `ending`; tests
  `testEarlyResetRecordedOnTheNextPollEndsTheOldWindow`,
  `testDemolitionJustAfterTheScheduledResetIsANormalReset`,
  `testRemovalGoesToTheWindowReadLastBeforeIt`,
  `testADropFollowedByMoreReadingsOfTheSameAnchorEndsNothing`,
  `testBreakNamingAnotherAnchorIsIgnored`)
- **How much was watched** (`Completion`):

  | Completion | When | What the high water means |
  |---|---|---|
  | `current` | `endedAt` has not passed | The reading so far. Excluded from every completed count, median and comparison |
  | `completedFull` | Ended, and seen at 100 % or more, or the last reading within the tolerance of the end | The ending value |
  | `completedPartial` | Ended, last reading earlier than that | A lower bound only |

  The tolerance is two base poll ticks, the same age at which the freshness stamp turns amber
  (`fullObservationTolerance` = `PollBackoffPolicy.freshnessAmberAge`;
  [display semantics](display-semantics.md#fresh-and-stale)). Reason: one number for "we should
  have heard by now". A reading at 100 % is an ending however early watching stopped, because
  utilization only rises inside a window. (tests `testCompletedFullWhenObservedInsideTheTolerance`,
  `testCompletedPartialWhenObservationStoppedEarly`,
  `testHundredPercentIsCompleteHoweverEarlyWatchingStopped`, `testToleranceIsTwoBasePollTicks`,
  `testOpenWindowIsCurrentAndKeepsItsRunningReading`)
- **Hit the limit** is the first reading at or above 100 %, from the provider's readings, not from
  any notification. `lastReadingGap` is how long before `endedAt` the last reading came.
- **The readings stay on the outcome** (`readings`, oldest first, time and utilization only), so
  Explore quota's weekly chart draws a week's climb from what was recorded rather than from a
  line between windows. (test `testAnOutcomeCarriesItsReadingsOldestFirst`)
- **Weekly limits** (`WeeklyLimitOutcome`, `HistoryReportReader.weeklyLimits`): the overall
  weekly is the secondary window folded with the seven-day contract and only the `weekly` breaks,
  plus any main window that is itself seven days wide (a Codex plan whose only window is weekly),
  taken as already folded. Each model allowance's seven-day window is folded per limit and slot,
  with no early ends (none are recorded for model allowances). Five-hour model windows and monthly
  limits are left out. Overall and model limits are separate entries, never summed; on a shared
  reset the overall sorts first. (tests in `HistoryReportWeeklyLimitsTests`, among them
  `testCodexSevenDayMainWindowIsTheOverallWeekly`, `testFiveHourWindowsAreNotWeeklyLimits`,
  `testOnlyWeeklyBreaksEndTheSecondary`, `testCodexWithdrawnWeeklyIsDatedWhenItEnded`)

## Weekly recap

Answers: *what mattered in the last completed week, and is there one useful change to make next
week?* A reading column, not a dashboard. (`Model/HistoryDisplay+Recap.swift`)

**Not the popover's idle recap.** The popover's "idle recap" is the last ended five-hour window
shown on an empty window ([local usage](local-usage.md#from-requests-to-figures)). History's
*Weekly recap* is a completed calendar week. Same word, different things.

- **Which weeks.** Completed local **Monday–Sunday** weeks that intersect the 30-day period, newest
  first; the newest is `Last completed week`, older ones `Week of <date>`; older and newer arrows
  walk them and stop at the ends. The current week never appears; the exclusion is in the week
  list, not a filter. Monday is pinned whatever the locale says, and every boundary comes from
  calendar arithmetic, so a week across a clock change still ends at local midnight. A week only
  partly inside the period is **clipped**. With no completed week the mode reads `No completed
  week yet. The recap covers Monday to Sunday, and appears once a week has finished.`
  (`Model/HistoryWeeks.swift`; tests in `HistoryWeeksTests`,
  `HistoryExperienceRecapTests.testCurrentWeekEvidenceReachesNoRecap`,
  `testNoCompletedWeekYieldsTheEmptyState`)
- **Coverage note.** A clipped week says `Only part of this week is inside the 30-day horizon, so
  week totals are not shown.` and withholds every whole-week conclusion (the table, the pattern
  and calm leads, the day and project observations, and comparisons against it). The note is
  omitted when the clipped week's own lead (rung 3 below) already names the limit, so it is said
  once. A week that began before `watchingSince` says `Kvotar began watching <date>, so part of
  this week has no poll evidence.` The horizon clip outranks the watching date: a clipped week
  that Kvotar also began watching partway through names the horizon only, in its lead or its
  note, never both limits. (`recapCoverage`; tests `testAClippedWeekWithholdsWholeWeekConclusions`,
  `testAClippedWeekWatchedPartwayNamesTheHorizonOnly`,
  `testAWeekAfterAClippedWeekCarriesNoComparison`,
  `testAWatchingDateInsideTheWeekIsNamedBesideTheConclusion`)
- **Five blocks, in order, each omitted when empty** (no empty heading):
  1. **The lead.** First supported rung wins:

     | Rung | Eyebrow | When | Example |
     |---|---|---|---|
     | 1 | `Capacity outcome` | A counted hard block in the week | `Claude ran out of its window once.` (a single monthly block: `Claude reached its monthly limit once.`; a single block known only from a flag or a goal, with no limit seen at 100 %: `Codex was blocked once.`) / `Work stopped 3 times — Claude 2 times, Codex 1 time.`, then how long: once the week holds a recorded stop (counted or not, so a stop on usage credits throughout also switches it), `Closed for about 2h.`, `Closed for about 3h across 2 of 3 blocks; the rest are unknown.` or `How long access was closed is not known.`; with only old rows, the known lockout or `…the lockout is unknown.` |
     | 2 | `Allowance change` | A plan change, or a window added, removed or re-widened | `Codex recorded plan changed · plus → pro.` + `One recorded change this week.` |
     | 3 | `Partly covered` | A clipped week nothing above leads | `Only Sep 17 – Sep 20 of this week is inside the last 30 days.` + `Week totals are not shown for a partly covered week.` — the covered span runs from the period's first (partial) day to the week's last; this lead replaces the coverage note, which would say the same thing twice |
     | 4 | `Work pattern` | A provider's tokens moved 5 % or more against its own previous complete week | `Local token use fell 40% on Claude and 20% on Codex.`; a move of 50 % or more adds a line naming the previous week's figure |
     | 5 | `Week in review` | Otherwise | Per-provider tokens and active days; `Nothing was blocked and no allowance change was recorded.` on a quiet week; `Nothing was recorded this week.` (plus ` Kvotar has been watching since <date>.` once watching began) when a whole week holds nothing at all |

     An early reset never leads: on an account whose weekly resets early often it would lead
     every recap; it is said on its weekly line instead. (`recapLeadOrder`, `recapBlockRung`,
     `recapAllowanceRung`, `recapPartialRung`, `recapPatternRung`, `recapCalmRung`; tests
     `testRungOneAHardBlockLeadsWithItsKnownConsequence`,
     `testAClippedWeekLeadsWithItsCoverageLimitAndSaysItOnce`,
     `testABlockOnAClippedWeekStillLeadsWithTheCoverageNoteBesideIt`,
     `testABlockWithNoRecoveredResetStillLeadsAndSaysTheLockoutIsUnknown`,
     `testRungTwoAStructuralAllowanceChangeLeadsWhenNothingBlocked`,
     `testAnEarlyResetNeverLeadsAndIsNoLongerAnObservation`,
     `testThePatternLeadCarriesEachProvidersPercent`, `testAHeavyPreviousWeekNamesItsTwoBiggestDays`)
  2. **This week.** One column per provider with local work; rows `Tokens`, `Est. token value`,
     `Active days`. A cell compares against the provider's own previous week only when that week
     is wholly inside the period (`↓40% vs 12.4M`, `↑12%`, `±0%`). Under it once: `Together about
     $40 · Priced at published API rates for each model. Not a bill.` (the note alone with one
     column). A value cell carries `≈` when any of that week's work was priced at the fallback
     rate, with `<Provider> includes models priced at a fallback rate.` beneath. Values of $10 or
     more are whole dollars (Questions for owner, item 2). The recap is a reading column, capped
     at 690 pt and centred in the window; the provider columns share that width equally, so the
     table spans the column like the blocks around it rather than bunching at its left edge.
     (`recapTable`, `recapDollars`; tests
     `testTheTableCarriesTokensValueAndActiveDaysPerProvider`,
     `testOneProviderGetsOneColumnAndNoCombinedLine`)
  3. **Weekly limits that reset `<span>`.** One line per weekly limit instance that ended in the
     week (by `endedAt`): `Claude · <date>` → `43% used`, or `reached the limit`. `overall` is added
     only when a model line stands beside it. A window that ended early says `(reset early)` and is
     dated when it ended. A line whose last reading came more than 1 hour before the end gets `*`
     and a footnote `Last reading <N h | N days> before the reset — final use may be a little
     higher.` — never `at least`. Reason: 1 hour, not the fold's 240 s, because the stricter number
     would star almost every line on a reading surface. Monthly spend and credit limits stay out of
     the recap by the maintainer's ruling; the block is about weekly limits only.
     (`recapLimitLines`, `recapLastReadingGapLimit`; tests
     `testWeeklyLimitLinesNameTheLimitTheDateAndTheUse`,
     `testAnEarlyEndedWeeklyIsDatedWhenItEnded`, `testAReachedLimitSaysSoInsteadOfANumber`)
  4. **Observations, at most two**, in order: an allowance change the lead did not take; a model
     weekly 10 points or more above its overall at the same reset, else the fullest weekly at 80 %
     or more; one day with 40 % or more of a provider's value (when it had more than one active
     day); one named project with half or more of a provider's tokens. The last two are withheld
     on a clipped week. (`recapObservations`, `RecapWeek.maxObservations`; tests
     `testAtMostTwoObservationsAndNoFactIsSaidTwice`,
     `testADayCarryingTheWeekAndATopProjectAreObserved`)
  5. **Next week** — one action, **only when the week recorded a hard block**: who ran out and how
     often, then `The reset clock for the current window is on the menu bar before a long run.`
     and how long, by the lead's rule. A week cuts each stop to its own closings first, so a stop
     across Sunday midnight gives each week its own length, and a stop that continued on usage
     credits is not in the recap (`RecapEvidence.blocks`, `recapObservedLength`; tests
     `HistoryExperienceStopRecordTests.testEachRecapWeekGetsItsOwnLength`,
     `testRecapLengthsAndTheMonthlyLimit`). `ran out` only when every block saw a limit at 100 %;
     with a block known only from a flag or a goal it reads `Codex was blocked once this week.`
     (`was blocked 2 times`, `were blocked` for two providers). (`LimitBlock.limitReached`; test
     `testABlockKnownOnlyFromASignalNeverClaimsALimitRanOut`) Reason: a block is the one outcome that names a change worth making;
     anything softer would be advice the evidence does not carry. (`recapAction`; tests
     `testACalmWeekCarriesNoAction`, `testAHighEndingWindowAloneStillCarriesNoAction`,
     `testABlockedWeekCarriesExactlyOneAction`)
- **Evidence links.** Each block and observation may carry one link: `See the blocks` and
  `See allowance history` → Hard blocks; `See the days` → Explore usage; `See the windows` →
  Explore quota. Scoped to the week, and to a provider only when the fact is one provider's.
  (`recapLink`; tests `testEveryEvidenceLinkCarriesItsModeProviderWeekAndRemovableBanner`,
  `testACrossProviderInsightIsNotScopedToOneProvider`)
- **No notification, badge or unread state.** The recap exists only when History is open.

## Explore quota

Answers: *how did the provider-reported quota windows end?* Provider readings, not local work.
(`Model/HistoryDisplay+Quota.swift`; `Views/History/HistoryQuotaChart.swift`)

- **Main window and weekly limit.** The page says `Main account window and weekly limit history.
  Monthly and model allowances are shown live in the popover and have no recorded history here.`
  The weekly chart plots the report's **overall** weekly limits (`weeklyLimits`: the secondary
  weekly, or a main window a week wide); the strip plots the other primary window outcomes
  (`quotaWindows`), whatever their width, so a monthly primary appears there. A main window that
  is one of the weekly limits is drawn once, as a curve. Model allowances reach only the recap.
- **`% used`, 100 % at the top.** The one retrospective exception to "the number says what is
  left" is defined on [display semantics](display-semantics.md#by-surface); every value is labelled.
- **One section per provider, two charts.** On `All` the sections stack, Claude then Codex,
  full width, never side by side and never on one axis or one sentence. The section is titled
  by the provider (`Claude`); under it, the weekly chart (`Weekly window · % used`, 190 pt)
  where the provider reported a weekly limit in the period, then the strip (`5-hour windows ·
  % used`, or `Main account window · % used` when widths differ or are unknown, 130 pt) where it
  has main windows shorter than a week. Either chart is absent when there is nothing for it; a
  Codex plan with only a weekly has curves and no strip. The two share the date axis and one
  hover cursor. A provider with no window, no past reading's dot and no history sentence (see
  *Past limit readings*) has no section. With none at all: `Quota history starts as Kvotar
  observes provider windows on this Mac.` (tests `testAllStacksOneSectionPerProvider`,
  `testAWeeklyOnlyPlanHasCurvesAndNoStrip`, `testAFreshInstallSaysWhereQuotaHistoryStarts`)
- **One factual sentence per section**, counting Kvotar's own ended windows only (a past window
  from a tool's records is never counted; a section with no window of Kvotar's has no sentence), with the windows seen to
  the end as the denominator: `2 of 7 windows seen to the end hit the limit.` or `None of the 7
  windows seen to the end hit the limit.`, plus `One more ended at or above 80% used.` when it
  applies; `No window seen to the end yet.` when none. A partly seen window's figure is a floor,
  so it reaches neither count; it is counted in its own clause, `3 windows were only partly
  seen.` Below 3 ended windows: `Not enough completed windows to show a pattern yet.`, and the
  points are still drawn. No advice, no pattern language. (`quotaSummary`, `quotaPatternFloor`;
  tests `testTheSummaryCountsOnlyCompletedWindows`,
  `testPartlySeenWindowsAreCountedApartFromThoseSeenToTheEnd`,
  `testSparseHistoryStillDrawsItsPointsAndSaysSo`)
- **One point per window, one shape.** Every ended window is a filled dot in the provider's
  colour: `Ended at N% used` (seen to the end) or `Reached at least N% used` (a lower bound; the
  same dot at 40 % opacity, the fact in the hover, the detail and the sentence). The open window
  is a hollow ring, `So far N% used`, in no count, standing at its **last recorded reading**,
  never at now; its detail's `Reset` row ends `after the period shown`. A window seen at the
  limit is a red diamond whatever else it is, never colour alone. An ended window's horizontal
  place is its reset across the period. There is no legend: the ring is labelled `So far` beside
  it, inside a margin the chart keeps free of the period for it (`QuotaSection.rightMargin`), and
  a diamond is labelled `Hit the limit` where the model finds room on the chart's own scale —
  right of the mark, else left, else not at all (`QuotaPoint.inPlaceLabel`,
  `QuotaSection.inPlaceLabelSides(plotWidth:)`). The sentence carries the counts and the hover
  card names the rest. Windows join in a 1 pt line at 40 % opacity inside a run (see *Segments*);
  the open window is never on the line. The short-window strip is 130 pt high. (`quotaPoint`;
  tests `testPointCopyDistinguishesEndedLowerBoundAndSoFar`, `testHitLimitIsItsOwnFlagNotAColour`,
  `testTheOpenWindowStandsAtItsLastReadingAndNamesItself`,
  `testInPlaceLabelsGoWhereTheModelFindsRoom`)
- **The weekly chart: one curve per week.** Each overall weekly limit is drawn from the readings
  it was folded from (`QuotaWindowOutcome.readings`), those inside the period only: a line
  through them from the first to the last with a light area under it, placed by each reading's
  own time and value (`QuotaSection.curves`, `QuotaCurve.samples`). Readings inside a flat run
  are thinned out: the first, the last and both ends of every run of one value are kept, so the
  line runs flat until the value moved, never ramps across a stretch where nothing changed, and a
  week carries hundreds of samples, not tens of thousands. The hover rests on the nearest kept
  reading; a reading inside a flat run is not drawn and the run's ends stand for it. Nothing joins
  one week to the next, and a curve is never extended past its last reading — not to now and
  not to the scheduled reset. The week's mark (`QuotaSection.weeklyPoints`, the same point type
  the strip uses) stands on the first reading at the limit where it hit, else on the last
  reading, and the curve writes its figure there, `74%`, or `So far · 54%` on the open week; the
  figure alone, because the ring, the fading of a partly seen week, the diamond and the red
  dashed boundary at an early ending already say what kind of week it was, and the hover and the
  detail say it in words. A week that hit the limit runs flat at 100 only across readings
  recorded there. A week with no reading inside the period but a last reading in it stands as
  one mark. (`quotaCurve`; tests `testAWeekIsACurveThroughItsOwnReadingsInsidePeriod`,
  `testTheEndOfEachKindOfWeekIsNamed`, `testRepeatedReadingsAreThinnedToTheEndsOfEachFlatRun`,
  `testOnlyTheOverallWeeklyIsDrawnAndABareWeekIsOneMark`,
  `testAShortWindowThatSharesTheWeeklyResetStaysOnTheStrip`)
- **Date axis.** The model gives each section its ticks (`QuotaSection.ticks`): a labelled tick
  at each weekly reset of the provider inside the period, from the report's **overall** weekly
  limits (an early ending at its actual time; twins within the anchor jitter are one tick; a
  model allowance's weekly resets at its own first use and is not the provider's reset), labelled
  weekday and date in the report's calendar (`Fri Sep 18`) and drawn as a faint gridline, a 7 pt
  tick and the label; an unlabelled 3 pt tick at every other local midnight. A provider with no
  weekly reset in the period is labelled at local Mondays in the same form. A label is centred on its
  tick and pulled in at either edge to stay on the plot (`QuotaSection.tickLabelCenter`); two
  labels closer than one label's width (72 pt) as placed keep both marks and print the earlier
  label only (`QuotaSection.labelledTickIDs(plotWidth:)`). The midnights are cut on the
  report's injected calendar, the one its local days use, so the axis and the day strip agree on
  where a day begins. The `0` / `50` / `100` gridline labels come from the model too
  (`QuotaSection.valueLabels`); the view draws nothing it decided itself. (`quotaTicks`,
  `quotaValueLabels`; tests `testTicksLabelTheWeeklyResetsAndMarkEveryOtherMidnight`,
  `testAProviderWithNoWeeklyResetTicksAtMondays`, `testMidnightTicksAreTheDayStripsDayStarts`,
  `testACrowdedTickKeepsItsMarkAndDropsItsLabel`, `testTheSpacingRuleJudgesLabelsWhereTheEdgePlacesThem`,
  `testTheValueLabelsComeFromTheModel`)
- **Segments.** Points join into a line only within a run. A run breaks, and names why, when the
  previous window ended early (`Reset early`) or was withdrawn (`Withdrawn by the provider`), when
  the width changed (`Window width changed`), or when windows overlap or the gap between them
  could hide a whole same-width window (`Gap in observation`). A shorter idle pause does not
  break a run. Windows with no known width stay one group of separate points, never joined,
  because nothing shows they abut. One note per section says when earlier widths were recovered
  or left unknown. (`quotaSegments`, `quotaBreak`; tests `testAGapBreaksTheSegment`,
  `testShortIdlePauseDoesNotBecomeAMissingHistoryGap`,
  `testWindowsWithNoRecordedWidthAreGroupedButNeverJoined`,
  `testRecoveredLegacyWidthsJoinAndCarryOneEvidenceNote`)
- **Hover, anywhere, at once.** The pointer anywhere over the strip rests on the window nearest on
  x: that mark is ringed, a faint cursor line stands at it in both of the provider's charts, and
  the day strip's own card
  (`DayHoverOverlay`, never the macOS `.help` tooltip) shows the window's weekday, date, span and
  result (`QuotaPoint.hoverBody`: `**Fri Sep 18, 9:00 am – 2:00 pm**` over `Ended at 87% used`,
  with `Hit the limit` where it did; the open window's head is `**Last reading Sun Aug 16, 11:00
  am**`, the instant its ring stands at) with no delay — the day strip's peek timer does not apply.
  Over the weekly chart the pointer rests on the recorded reading nearest on x, ringed where it
  was read, and the card names the reading and its week (`**Tue Aug 11, 6:00 am**` over `48% used
  · week ending Tue Aug 11, 12:00 pm`, with `Reset early` where so). What the pointer rests on is
  the model's answer to the pointer's fraction of the plot (`quotaHover`); the view
  positions the overlay. Esc drops the card (see *Keys*). (`HistoryViewModel.quotaHover`; tests
  `testTheHoverCardNamesTheSpanAndTheResultForEachKindOfWindow`,
  `testHoverResolvesToTheNearestWindow`, `testAWeeklyHoverRestsOnTheNearestReadingAndSelectsItsWeek`,
  `HistoryDayHoverTests.testAQuotaHoverShowsItsCardAtOnce`, `testEscDropsAQuotaCardToo`)
- **Selecting a point** (a click anywhere over the strip selects the window nearest on x, the one
  the hover rings; a click on the weekly chart selects the week of the nearest reading; or ← / →
  on either chart, each one keyboard stop) pins a detail under the section it belongs to, never
  under another provider's: title `<provider> · <span>`
  (the reset alone when the start is unknown);
  rows `Width`, `Used`, `Coverage` (`Seen to the reset`, `Seen at the limit`, `Last seen <span>
  before the reset`, `Partly observed`, `Open now`, with the reading count), `Reset` (with `reset early` or
  `withdrawn by the provider` where so), and `Local work that day | those days` with the note
  `Local work is shown for context. It does not prove what moved the window.` A fact with no
  value is omitted. A block recorded inside the window adds a `Recorded block · <date>, <time>`
  link to Hard blocks; the block's row there links back (see *Hard blocks*), and arriving on
  that link pins the window. Before a selection, when the page has a window to select: `Select a
  window to see how it ended.` (`quotaDetail`,
  `quotaBlockLink`; tests `testTheDetailCarriesWidthUsedCoverageAndReset`,
  `testLocalWorkIsLabelledAsContextNotCause`, `testARecordedBlockInsideTheWindowBecomesATypedLink`,
  `HistoryDayHoverTests.testAClickSelectsTheWindowNearestThePointer`,
  `testAClickOnTheWeeklyChartSelectsTheWeek`)
- **The day lens.** A busy day holds three to five short windows inside a few points of the
  strip's axis, so their marks stack. Under the strip, above the detail, the selected window's
  **local day** is laid out by reset time on a 0–24 h baseline, titled `Oct 7 · 5 windows`: one
  mark per short window of that day, the strip's own mark (dot, faded dot, ring, diamond), each
  standing where it stands on the strip (its reset; the open window at its last reading), with
  its figure above it in the weekly chart's style — `49%`, `So far 13%` on the open window, the
  figure alone otherwise, because the shape already says what kind of window it was — and the
  selected one ringed. The hour axis is a labelled tick every six hours (`12 am`, `6 am`, `12 pm`,
  `6 pm`, `12 am`) and an unlabelled one every three, each at the day's own clock hour, so on
  the day the clocks change `6 am` stands five or seven hours after midnight and still reads `6
  am`. A click anywhere over the lens selects the window nearest on x, as on the strip; a click on
  the strip's **axis band** opens the day under the pointer on its first window (midnight belongs
  to the day it starts), or the nearest day that has a lens when that day has no short
  window. The lens is absent for a window a day wide or wider and for one of unknown width
  (nothing shows it is not a week); such windows are not counted in a day's lens either. The
  30-day plot does not change. The local day is cut on the report's injected calendar, the same
  one the axis midnights use. The model supplies the lens (`QuotaSection.dayLenses`,
  `QuotaDayLens`: title, marks with x in 0…1 of the day, labels, hour ticks, the day's span
  across the period, the selected id); the view multiplies by a width. (`quotaDayLenses`,
  `QuotaSection.dayLens(selecting:)`, `dayLens(atX:)`, `HistoryViewModel.selectQuotaDay`; tests
  `testTheDayLensLaysOutTheSelectedWindowsLocalDayByResetTime`,
  `testTheLensWritesTheFigureAloneAndSoFarOnTheOpenWindow`,
  `testTheLensIsAbsentForAWeekAndForAnUnknownWidth`,
  `testAClickOnTheAxisBandOpensThatDayOnItsFirstWindow`, `testTheLensHoursFollowTheClockAcrossADSTChange`,
  `HistoryDayHoverTests.testAClickOnTheAxisBandOpensTheDayOnItsFirstWindow`)
- **Spoken values** name provider, width, span, outcome, a hit limit and an early ending, as plain
  text. (`quotaAccessibility`)

### Past limit readings

The readings a tool kept before Kvotar watched ([stops and plan check](stops-and-plan-check.md#past-limit-readings))
add to Explore quota for the account History shows (`ToolReport.pastLimits`, built by
`PastLimitHistory`; `HistoryReportReader.pastLimitHistory`). The weekly limits, Kvotar's own
windows, the recap, the links and Hard blocks are what they were without them.
(`Model/HistoryDisplay+Quota.swift`; Core `History/PastLimitHistory.swift`)

- **Read together.** The readings and the import's done mark are read in one transaction, so an
  import committing between two reads never shows the sentence below beside rows it just wrote.
  (test `PastLimitHistoryTests.testAnImportBetweenReadsShowsNoFalseStart`)
- **Kvotar's own windows never change.** Only readings from before Kvotar's first record of the
  account, inside the period, with a reset time and a width, for the account limit, are placed. A
  reading joins an own window of its width when it falls within 60 s of one of that window's
  recorded resets and the group stays within 120 s, as the fold joins readings; one that fits two
  own windows is left out. A reading recorded after its own reset, or with no reset or no width,
  is not placed. The past resets of a width are grouped first by the fold's own rule, and a group
  joins or stays out whole, so readings the fold would put in one window are never split. (tests
  `PastLimitHistoryTests.testJoiningFollowsTheFold`, `testResetsAreGroupedBeforeReadingsJoin`,
  `testOwnWindowsNeverChange`, `testOnlyPlaceableReadingsMakeWindows`, `testALaterFirstReadingCuts`,
  `testOnlyTheShownAccount`, `HistoryReportReaderTests.testPastReadingsChangeOnlyPastLimits`)
- **Past windows.** Codex's readings that join no own window are folded the same way
  (`QuotaWindowOutcomes.compute`), split by width: a week goes on the weekly chart as a curve of
  its own, a primary of another width on the strip, sorted with Kvotar's windows by reset and
  joined into the same runs. A past window's hover, detail and spoken value end with its source,
  `From Codex's own records`; its detail has `Width`, `Used`, `Coverage` and `Source` only, never
  a reset row, local work or a block link, and no block ever links to it. A past window that was
  still open when Kvotar began, with no window of Kvotar's for it, is partly seen: it stands at
  its last reading, reads `Reached at least N% used`, keeps a limit mark if it reached one, is
  never on a line and is never `So far` or `Ended at`; on the weekly chart such a week's mark is
  its last reading, not its first at the limit. A past week's reset is a date tick like Kvotar's.
  A recap link's week pins the first of Kvotar's own windows in it, never a past one; the reader
  can still select a past window. (tests `HistoryExperiencePastLimitsTests.testPastWindowsNameTheirSource`,
  `testAnOpenPastWindowStandsAtItsLastReading`, `testAPastWeekIsACurveAndItsResetATick`,
  `testAPartlySeenPastWeekIsMarkedAtItsLastReading`,
  `HistoryExperienceQuotaTests.testLinksUseOwnWindowsOnly`,
  `HistoryViewModelNavigationTests.testARecapLinkPinsAnOwnWindowNotAPastOne`,
  `PastLimitHistoryTests.testAnOpenPastWindowIsPartlySeen`)
- **Earlier readings of an own window.** Readings that join an own window extend its weekly
  curve to the left; the week's mark and figure are still worked out from Kvotar's readings only.
  The window's detail gains `Earlier readings` (`12 · From Codex's own records`) and, where an
  earlier reading was at 100 % or more, a last row `Hit the limit` (`Dec 2, 1:20 pm, before
  Kvotar began watching · From Codex's own records`). That earlier run-out is also a small red
  diamond at its own time on the window's chart; its card reads `**Wed Dec 2, 1:20 pm**` over
  `Hit the limit · From Codex's own records`, and a click on it selects its window. (tests
  `HistoryExperiencePastLimitsTests.testAnEarlierHitIsItsOwnFact`,
  `testEarlierReadingsExtendTheWeekButNotItsMark`,
  `PastLimitHistoryTests.testAnEarlierHitIsItsOwnFact`)
- **The Claude desktop app's readings are dots.** They carry no reset time, so they are in no
  window and no week: the highest reading of each clock hour, on each chart, is a small faint dot
  in the provider's colour at its own time. The pointer rests on a dot like on a window and the
  card reads `**Fri Sep 18, 2:10 pm**` over `44% used · From the Claude desktop app's records`; a
  click on a dot selects nothing. VoiceOver hears one line per chart, with that chart's count,
  `Claude · 40 earlier readings · From the Claude desktop app's records` (`1 earlier reading`). A chart with dots and no window still shows,
  under its usual title. (tests `PastLimitHistoryTests.testDotsAreTheHighestOfEachHour`,
  `HistoryExperiencePastLimitsTests.testDotsShowACardAndSelectNothing`,
  `HistoryViewModelSelectionTests.testADotSelectsNothing`)
- **Where Claude's limit history starts.** Under the `Claude` title, while the 30 days shown reach
  back before it: `Claude limit history starts Dec 2, when Kvotar began watching. Claude Code
  keeps no past limit readings.` It shows only when the desktop app's import is done and found
  nothing for the account, and Claude Code's token history starts before Kvotar's first record;
  when the app's file could not be read, there is no sentence. (tests
  `PastLimitHistoryTests.testTheClaudeStartSentence`,
  `HistoryExperiencePastLimitsTests.testTheClaudeSentenceStandsUnderItsTitle`)
- **Each part stands alone.** Imported readings alone are enough to open the window on its pages
  instead of the whole-report empty state; the recap and Hard blocks keep their own. A section
  exists when it has a window, a dot or the sentence; its
  factual sentence and each chart appear only when they have something in them. A percent above
  100 is drawn at the 100 line and written as read; a huge one is written short (`1e+30%`). (tests
  `HistoryExperiencePastLimitsTests.testEachSectionStandsAlone`,
  `testImportedReadingsAloneOpenTheWindow`, `testDrawingStopsAtOneHundred`,
  `DisplayFormatterTests.testHugePercentsAreWrittenSafely`)

## Explore usage

Answers: *how did local usage break down?* Three grains under an underline control, one at a
time: `By day` (the default), `By week`, `30-day breakdown`.
(`HistoryDisplay+Experience.swift`: `explorePage`; `HistoryModeViews.swift`: `ExploreModeView`)

- **By day.** A 31-column strip, oldest first, with a dot under a day a quota window was blocked
  and a diamond on a day the account or its windows changed; ticks on the report's own week
  starts; a footer `Busiest day <date> · <tokens>` per provider, and the same `<tokens>` figure
  printed at the top of that provider's lane as its scale, where its tallest bar peaks (one
  number, formatted once, beside the bar it measures; the footer keeps the date; VoiceOver hears
  the figure from the footer only). A day with no work for a
  provider has no bar in that lane, so nothing is drawn there and a selected empty day shows
  the selection outline alone. The newest day with work is selected first, else today.
  Hovering a column peeks a card; a click or arrow key selects it.
  (`experienceDayStrip`; tests in `HistoryExperienceChartTests`, `HistoryDayHoverTests`,
  `HistoryExperienceExploreTests.testInitialSelectionIsTheNewestDayWithActivity`,
  `testAnEmptyDayHasNoBarForTheStripToDraw`,
  `HistoryExperienceChartTests.testEachLaneCarriesItsOwnBusiestDayFigureAsItsScale`)
- **The selected day** shows, per provider with work: displayed tokens, Est. token value,
  sessions or threads, model rows (tokens only) and project rows; on `All` with both providers,
  one combined value. Then the day's blocks, critical observations (`At risk · 3:34 pm` → `8%
  left`, `—` where no figure was stored) and account changes, merged by time with provider tags
  on `All`. Status `Partial day` on the sliver, `No activity` on an empty day. Once per detail:
  `Warnings are shown only when Kvotar recorded them; no warning here does not guarantee
  headroom.` (`dayDetail`, `observationRow`; tests `testSelectedDayCarriesEveryRecordedFact`,
  `testEvidenceSentenceAppearsOncePerDayDetail`)
- **By week.** Per provider: `<provider> total` (tokens · value, sessions or threads), then the
  five buckets newest first with tokens, value, a bar against that provider's busiest week, and
  `Partial week` on the clipped one. (`providerTotals`, `providerWeekly`; test
  `testWeekRowsCarryTokensValueOwnScaleAndPartialNote`)
- **30-day breakdown.** `Projects`, `Models` (per provider, tokens and value) and `Largest work`
  (sessions and threads: `<date> · <project>` → tokens · value; the session id is never shown).
  On `All` the projects and largest-work lists are grouped by provider — Claude rows, then
  Codex rows — each group on its own scale and keeping at most 3 rows, never sorted into one
  order across providers (each bar is against its own provider's top row, so a cross-provider
  order would imply a comparison the bars cannot make); rows carry provider tags only when
  both providers contribute. No day input exists, so selecting a day cannot change it.
  (`breakdown`, `allRankedRowLimit`; tests `testBreakdownIsThirtyDayGrainAndNeverCrossesTheDayModels`,
  `testAllBreakdownGroupsByProviderEachOnItsOwnScaleAndCap`)

## Hard blocks

Answers: *what happened when access stopped?* (`hardBlocksPage`)

### Hard blocks read the stop record

A block comes from one of two sources, read together into one list
(`HistoryReport.ToolReport.limitBlocks`):

- **A stop of the stop record.** Kvotar keeps a record of runs of readings, and `StopReader` works
  out the stops from it ([stops, past readings and the plan check](stops-and-plan-check.md#the-stop-record)).
  It does not depend on any notification switch, and it holds Spend control stops as well as Over
  quota ones. History reads the account it shows, by the owner rule its other quota rows follow,
  and only cuts the stops to the period: a stop is a block in the period when one of its closings
  starts there, and the block keeps only those closings; a stop that never closed (access went on,
  paid for by usage credits) is a block where it began. (`SQLiteStore.stopRecordRuns`,
  `HistoryReportReader.recordedBlocks`, `HistoryReport.LimitBlock.sliced(from:until:)`)
- **An old notification row.** An `over_quota` row of `notification_events` with no `beside_runs`
  mark: one written before the record began, or by an older build used later. A row a build with
  runs writes is never read, so a block is never counted twice
  ([notifications](notifications.md)). Its reset is recovered from the hourly summaries as before.
  (`SQLiteStore.limitHits`)

**What counts.** Every old row, and every recorded stop with a closing in the slice; a stop that
continued on usage credits throughout is listed and counted nowhere. The count, the last block's
date and the blocked days are read off the same list (`countedBlocks`, `limitHitCount`,
`lastLimitHitAt`, `Day.hitLimit`), so they change source together. Each closing marks the day it
started; an old row marks its own. Any slice (a day, a recap week) cuts the closings first, then
counts stops. (tests `HistoryStopRecordTests`)

### A block is a window, a clock and what Kvotar saw

- **Row:** `<date> · <window> · <time>` → what Kvotar saw, newest first, one row per block at its
  first closing in the period (ruled 2026-12-15). The window is `5-hour`, `Weekly` or another
  width's grain, and `Monthly` for the monthly limit, also on a Spend control stop that names it
  (`blockGrain`). A closing that had begun before Kvotar saw access open reads `already under way
  at 9:05 am` in place of the time (ruled 2026-12-15). The right side of a recorded stop:
  - `closed about 2h`: every closing of the row has a known length, summed;
  - `still closed`: its last closing has not ended;
  - `length unknown`, in the warn hue: otherwise. Never the reset, never zero;
  - `limit spent · continued on usage credits`: access never closed. Only in the list and the day
    detail.

  An old row keeps `locked out 3h 25m`, the width and the duration dropping out together when
  unknown, and an unknown lockout reads `—` in the warn hue. The day detail of Explore usage shows
  the same rows cut to that day, so each closing is on its own day with its own length.
  (`blockRow`, `blockValue`, `blockClock`, `blockRowWarns`; tests
  `HistoryExperienceStopRecordTests.testThePlansPictureOfARecord`,
  `testStillClosedAndSummedClosings`, `testTheDayDetailShowsThatDaysClosings`,
  `HistoryExperienceHardBlocksTests.testUnknownLockoutRowIsFlaggedWarnAndKeepsTheDash`)
- **The way back to the window.** Under the row, `Quota window · <span>` opens Explore quota
  for that provider with the window selected and its detail pinned, under the banner `From
  hard block · <provider> · <date>, <time>` — the mirror of the quota detail's `Recorded block`
  link, built beside it. The window is found among the ones Explore quota draws — the strip's
  windows and the overall weekly limits with a curve; a provider with no main window has no
  section and its blocks no link — by the block's own facts, never by a string: the window held
  the block's instant, up to its **actual** end (earlier than the reset where it was reset early
  or withdrawn; both links use this rule); where the block's reset was recovered, the window's
  reset is that reset; where the block's width is known, the window's width is that width, so a
  five-hour block never points at the weekly it shares a reset with; both within the fold's
  jitter, the block's width being rounded to the minute. A block of unknown width takes the
  narrowest window holding it. A recorded stop has no recovered reset: its width is the width of
  the limit it names. A monthly block has no window on that page and no link. A block whose
  window is not on the page carries no link, and the row stands without one. The banner and the
  quota detail's `Recorded block · <date>, <time>` link say `already under way at <time>` for a
  closing Kvotar did not see begin, and the `Recorded block` link names the first closing or old
  row inside the window, never a stop that continued on usage credits. On `All` the link names the row's own provider. The row carries the
  link as a typed destination (`RankedRow.link`); the view only follows it.
  (`blockWindowLink`, `quotaDrawnWindows`, `quotaWindowHolds`, `HistoryDestination.quotaWindow`;
  tests `testABlockRowLinksToItsQuotaWindow`,
  `testABlockPicksItsOwnWindowWhereTheWeeklySharesTheReset`,
  `testABlockWhoseWindowIsNotOnThePageCarriesNoLink`,
  `testAWithdrawnWindowHoldsNoBlockAfterItsActualEnd`, `testOnlyAWindowThePageDrawsCanBeNamed`,
  `HistoryExperienceStopRecordTests.testLinksNameAClosingAlreadyUnderWayAndAMonthlyBlockHasNone`)
- **An old row's reset is derived, never guessed.** The block row stores the instant and a window key; the
  reset comes from the primary window's last reset in the `history_rollups` hours. Rules
  (`HistoryReportReader.limitBlock`): candidates come from the fired hour and the hour before,
  keeping only resets at or after the block, and the earliest wins; if the primary dropped inside
  the fired hour and the candidate is not inside that hour, the value was overwritten and the
  reset is unknown; the width (`reset − window key`) must be positive and at least the lockout,
  else both go unknown; a missing rollup hour keeps the row and drops the duration. The width is
  rounded to the minute. (tests `testABlockThatOutlivesItsHourReadsTheResetFromThatHour`,
  `testABlockOnTheDoorstepTakesTheResetFromThePreviousHour`,
  `testARolledOverHourWithNoCandidateInsideItYieldsNoDuration`,
  `testAWindowKeyThatContradictsItsResetLosesBothFacts`,
  `testAMissingRollupHourKeepsTheBlockAndOmitsTheDuration`, `testTheDerivedWidthIsRoundedToTheMinute`)
- **Conclusion and Known consequence.** `3 recorded blocks · last Aug 17.` (per provider on `All`:
  `Claude 2 blocks · Codex 1 block · last Aug 17.`), beside `Known consequence`: the total known
  lockout, with the denominator named — `2 of 3 resets recovered. Longest 3h 25m on Aug 12.`,
  `All 3 resets recovered. Longest 3h 25m on Aug 12.` (the `Longest` sentence follows whenever
  more than one block has a known lockout), or `Unknown` with `No reset could be recovered.`
  With one block: `The reset was recovered.` or `Unknown` with `The reset could not be
  recovered.` No card without blocks. These are the texts while the period holds only old rows.
  **Once it holds a recorded stop,** the card sums observed lengths only (ruled 2026-12-15):
  `closed about 1h 26m` with `Length known for 1 of 3 blocks.`, `Length known for all 3 blocks.`, or with
  one block `Its length is known.`; then `Longest 2h on Dec 14.` when more than one is known; none
  known: `Unknown` with `No length is known.`, except while the latest counted block is still
  closed: `Still closed` with `Its length is not known yet.` (several blocks: `No
  length is known yet.`; coordinator's wording, 2026-12-16). An old row and a block still closed
  count as not known, and a lockout is never added to a length. Which kind of time the card uses
  comes from the whole slice: a stop that continued on usage credits throughout switches it,
  while the count and the sum leave it out; with nothing counted there is no card.
  (`blocksConclusion`, `blockConsequence`, `observedConsequence`; tests in
  `HistoryExperienceHardBlocksTests`, `HistoryExperienceStopRecordTests
  .testOldRowsCountAsNotKnownOnceTheRecordHasAStop`, `testTheCutoverDecidesTheKindOfTimeFromTheWholeSlice`,
  `testTheSummaryWhileABlockIsGoingOn`)
- **Activity by hour.** 24 clock-hour bars of displayed tokens in the report's calendar, one
  lane per provider, with every **short-window** block drawn as its own mark in a band directly
  under its provider's bars. Shown only when a block's window is 6 hours wide or less and there
  is work to draw; only those blocks are drawn, so a weekly block or one of unknown width never
  lands on it. Reason: a seven-day lockout is not about the hour it began. A recorded stop places
  each of its closings by the width of the limit it names, and skips a closing already under way
  (its hour is not when it began) and a stop that continued on usage credits (`blockMarks`). A lane is a provider
  with bars or marks, so a provider blocked with no local work still has a lane for its dot;
  with two lanes each is labelled by its provider, as on the day strip. Several blocks in one
  hour are that many dots. No time on a dot: the hour is the bucket and the incident row carries
  the time. Under the legend, one cue line: `Bars: local tokens by hour over the last 30 days.
  Dots: recorded blocks on windows of 6 hours or less.` The caption describes only what is drawn.
  Its busiest-band clause comes from the blocked provider's **own** bars, never a sum across
  lanes: with two lanes and one blocked provider it is named (`The one block landed in the
  afternoon, though Claude works hardest in the evening.`); when the blocked providers' busiest
  bands disagree the clause is dropped (`Blocks landed across the day.`); when they agree, or
  the chart has one lane, it reads `when you work hardest`. A provider whose quarters tie for
  the most work has no busiest band, so the clause is dropped rather than one of them chosen. The hover card's block line names
  the provider when two lanes draw (`Codex 1 block`). Once a recorded stop is drawn, a mark is one
  time access closed, and one block may close it more than once, so the chart's words say so and
  never count blocks: the legend `Access closed`, the cue `Bars: local tokens by hour over the
  last 30 days. Dots: each time access closed, on windows of 6 hours or less.`, the caption
  `Access closed once, in the afternoon…`, `Access closed 2 times, all in the morning…` or
  `Access closed across the day…`, and the hover line `access closed 2 times` (`Claude · access
  closed once` on two lanes). With only old rows the words above stand.
  (`experienceHourChart`, `hourCaption`, `hourChartClosingCue`,
  `hourChartCue`, `shortWindowSeconds`; tests `HistoryExperienceChartTests
  .testTheChartNeedsAShortWindowBlockAndSomeWorkToDrawIt`,
  `testOnlyShortWindowBlocksAreDrawnAndTheCueSaysSo`,
  `testAProviderBlockedWithNoLocalWorkStillGetsALaneForItsDot`,
  `testTheCaptionNamesTheBlockedProvidersOwnBand`,
  `testEveryBlockIsItsOwnMarkAndTheCaptionDescribesTheDrawing`,
  `testTheHourChartAndTheRhythmReadTheReportsCalendar`,
  `HistoryExperienceStopRecordTests.testTheChartSaysAccessClosedForTheClosingsOfOneBlock`)
- **Pattern note.** `Most often 2–6 pm` only with 12 or more blocks and more than half of them in
  one 4-hour band, hours only, never weekdays; below that, `Not enough recorded blocks to call a
  typical time.` The note says which it is (`PatternNote.state`): a claim is the amber `Possible
  pattern` card with the coverage note inside it; below the floor the note is an ordinary panel
  note above the coverage note, no amber and no title, because an amber card over *not enough
  blocks* read as a warning about nothing. The view switches on the state, never on the text.
  The note counts the same instants as the chart: each closing not already under way, and each
  old row. (`claimedRhythm`, `claimedRhythmFloor`, `patternNote`; tests
  `testPatternClaimStaysBehindTheFloor`,
  `HistoryExperienceStopRecordTests.testTheHourChartSkipsOnlyClosingsAlreadyUnderWay`)
- **Coverage note.** `Recorded since <date>, when Kvotar began watching. An unknown length does
  not mean zero.` The date is the earliest of the watching date, the first run of the stop record
  and the first block row, so `nothing yet` never stands beside a row. While the first run is
  inside the period and something is older than it (an old row, or a watching date before the
  first run's UTC hour: the first hourly summary of a new installation starts at the top of the
  hour its first poll began, and is the same poll), the middle
  sentence says what the older part depended on: `Before <first run's date>, blocks were recorded
  only while Notify me ▸ Over quota was on.`; on `All`, the latest such first run. With no run yet
  (a build that has not polled since the update), today's sentence stands: `Recorded since <date>,
  when Kvotar began watching. Blocks are recorded only while Notify me ▸ Over quota is on. An
  unknown reset means an unknown lockout, not zero.`, and before any watching `Recorded from the
  day Kvotar starts watching — nothing yet.` replaces its first sentence. (`coverageNote`,
  `unknownLengthSentence`, `blocksNeedNotificationsSentence`; tests
  `HistoryExperienceStopRecordTests.testTheCoverageNoteWithAndWithoutOlderWatching`,
  `testAFirstPollBlockDatesTheCoverageNote`, `testANewInstallationHasNoOlderWatching`,
  `HistoryExperienceHardBlocksTests.testNoBlockStateReportsHonestlyWithoutAChart`)

### Allowance history and the work-per-1% display gate

`Allowance history` follows the investigation: per provider, a work-per-1% verdict, then the
recorded account changes. It is context near an event, never a claimed cause.
(`allowancePanel`; test `testAllowanceHistoryFollowsTheInvestigation`)

- **Change rows** are newest first: `Plan changed · <date>` → `go → plus` (plan names as the
  provider wrote them, except Codex `team`, which reads `Business`, the badge's rule;
  `DisplayFormatter.planChangeName`), `Claude account changed` or `Codex account changed` → the
  arrived account's email and plan (a Claude `team` stays `Team`)
  joined with ` · ` (`—` when neither is known; the hover line is the lead alone; the name is read
  from the account's current row, so a later plan change shows there), `Window added`,
  `Window removed`, `Window changed`, `Reset early` → `weekly window`. A width change and a window
  added at the same instant fold into one `Windows changed` row (`weekly → 5-hour + weekly`).
  Identical facts collapse into one row with a count (`Reset early · 3× · <span>`). At most 5
  rows, then `Earlier changes` → `<n> more · <span>`. Widths only, never a size.
  (`allowanceChangeRows`, `changeEntries`, `changeParts`; tests
  `testRepeatedIdenticalChangesCollapseIntoOneCountedRow`,
  `HistoryExperienceAccountTests.testCodexTeamReadsBusinessInPlanChangedRows`,
  `CodexAccountChangedCopyTests.testHistoryRowNamesTheAccountArrivedAt`, `testHoverLineIsTheLeadAlone`,
  `testKeysAreNeverShownAndTheSwitchIsItsOwnEntry`)
- **The verdict** reads the work-per-1% series from
  [capacity learning](capacity-learning.md#the-work-per-1-series); the gate on what may be said
  is this page's (`windowChangeSummary`, `qualifyingCycles`, `correctedRate`):
  - one slot only, the widest whole-cycle one (ties go to the weekly); Claude's five-hour
    per-day slot is never used, because its spread is noise;
  - a cycle qualifies when the window moved 10 points or more and at most 20 % of the rise had
    no local work behind it;
  - the rate shown is corrected for that unseen share (dollars per 1 % ÷ (1 − unseen share)),
    because the raw rate misorders the weeks;
  - with 3 or more qualifying cycles: `Nothing conclusive yet.` and the row `<Weekly> · <n>
    cycles since <date>` → `$<low> – $<high> of work per 1%` (or `about $<n> of work per 1%`), whole
    dollars; below 3: `Not enough history yet — no usable cycle | 1 usable cycle | <n> usable cycles since <date>.`; never watched:
    `Not enough history yet — Kvotar has not watched a full window.`
  - never `steady`, never `no sign of change`, never a size. Reason: the smallest change the
    series could detect is large, so a calm word would be a guarantee it cannot give.

  (tests `HistoryExperienceChartTests.testSummaryStatesTheVerdictWithACorrectedRangeOverQualifyingCyclesOnly`,
  `testEqualRoundedBoundsReadAsASingleFigure`, `testTooFewQualifyingCyclesCountThemAndShowNoFigure`,
  `testNeverWatchedSaysSoWithoutADate`)

## Two near-twins

- **History's *Weekly recap* versus the popover's idle recap.** See *Weekly recap*: a completed
  Monday–Sunday week here, the last ended five-hour window there.
- **History's window outcome versus the popover's `Last window ended at N%` line.** Two ideas,
  two owners. This page owns the fold, `QuotaWindowOutcomes` and its `QuotaWindowOutcome`:
  width, ending and completion, so a window watched only partly reads `Reached at least N%
  used`. [explanations](explanations.md) owns the popover's `Last window ended at N%` line, built
  from `SQLiteStore.previousWindowOutcome`, a separate `WindowOutcome` with the high water and the
  first 100 % reading only and no coverage check. Both read `quota_series` by anchor with the same
  ±60 s rule; they can word the same window differently.

## Rejected alternatives

- **A period picker** (45, 60, 90 days or All). Token history reaches far back, poll-side records
  start at install and notification rows are deleted at 90 days, so a longer period would put two
  different reaches under one header. Revisit only for a need that longer token history alone
  meets.
- **A Summary dashboard as the default mode.** Its best conclusions sat below raw rows; the
  recap answers one question instead.
- **Current-week content, recap notifications, plan-right-sizing or provider-shrink claims** from
  utilization outcomes. (Plan-right-sizing was reopened on 2026-12-04 for the separate *Plan check* window
  only, inside the limits on [stops, past readings and the plan check](stops-and-plan-check.md#the-plan-check);
  the recap and the other modes still make no such claim.)
- **Quota outcomes as a grain of Explore usage**, a row ledger as the main quota view, side-by-side
  provider charts, hover-only evidence, a line through missing history or across a width change,
  invented idle windows, or the current window in completed statistics.
- **`at least N%` on the recap's weekly lines.** The asterisk carries the same honesty more
  plainly. Explore quota keeps `Reached at least`.
- **A combined token total, a full dashboard on the recap, and the five-hour window count in the
  recap** (it lives in Explore quota).
- **A block tally** (`Hit the limit 3×`). Blocks differ by minutes or hours of lockout; each gets a
  row.
- **Averaging a few blocks into a claimed rhythm, or a weekday axis.** Plot each block; claim only
  above the floor.
- **Output tokens or Est. token value for the hour bars.** A second definition of "work" on a page
  where every bar is displayed tokens.
- **Blocked days against your own median.** It reads as causation and is wrong about a six-minute
  block.
- **Standalone *What changed?* and *When do I work?* blocks.** The first is empty on most
  accounts and separates a change from what it explains; the second is a question nobody asked.
- **Deleting the flapping plan-change rows.** They are a true record of disagreeing sources; the
  read collapses them instead.
- **`steady` for the work-per-1% verdict, a bigger work-per-1% panel, or a separate evidence
  window.** The series measures; the display stays a short verdict.

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| Mixed activity on `All` | With Claude work and a Codex block from another device but no Codex tokens, the day strip's model carries the Codex mark and the view draws only the Claude lane; the block's row carries no provider tag either. Older than the stop record. The one-active-provider tag rule (Shared rules) conflicts with naming these events | Check that rule first; then draw a lane, or tag the row, for a provider that has only marks |
| An old weekly row may show the wrong reset (until verified) | Old notification rows only (a recorded stop shows no reset). `limitBlock` reads `primaryResetsAtLast` only, and the row's window key is built from the primary window, so a block driven by a spent weekly probably shows the five-hour reset as its lockout end. Unverified | Build a fixture of a block driven by a spent weekly; if confirmed, take the reset of the limit that caused the block |
| Stale "Summary · All" comments | `HistoryWindowController.show`, the History block in `AppDelegate`, `AppViewModel.onOpenHistory` and the `HistoryViewModelSelectionTests` header still say an ordinary open lands on Summary · All; it lands on Weekly recap. `HistoryExperience.AllowancePanel` still names a Summary title | Fix with the next change to each file |
| Dead `HistoryDisplay` helpers | `footer` (the old `evidence from <date>` footer), `changeFootnote` with `providerCutSentence`, `projectRows` and the private `work` have no caller; `ToolReport.evidenceFrom` is read only by the dead `footer`, tests and previews | Delete the helpers; then keep or drop `evidenceFrom` |
| The window's lifecycle has no test | `HistoryWindowController` (one window, close hides, reload on open and focus, frame autosave) is App-level and checked by hand | Add an App-level test that shows, closes and shows again and asserts one window and a reload each time |
| No ⌘W in the History window | The app window wires ⌘W and ⌘Q by hand because an accessory app has no app menu (`QuotaWindowController.installKeyMonitor`); the History controller wires nothing. Whether ⌘W closes History is untested | Check by hand; if it does nothing, add the same scoped key monitor |
| The quota point and detail copy format in the system zone | The report's local days, Explore quota's date axis and hover card, the hour chart and the pattern band use the injected calendar; `Fmt.monthDay` and `Fmt.clock` still format in the system zone | Pass the injected calendar through |
| "Last 30 days" wording oversells the poll-side half | The popover link reads `History · last 30 days` and the menu-item comment says "the last 30 days of the local corpus"; quota windows, blocks and changes start at the watching date | The label is [popover](popover.md)'s to decide; fix the comment with the next change to `MenuBarController` |
| Live diagnostics can read the live database | With `KVOTAR_LIVE=1`, several env-gated tests reach the real database file. `HistoryExperienceLiveDiagnostics` falls back to `SQLiteStore.defaultPath()` when `KVOTAR_LIVE_DB` is unset (`HistoryExperienceLiveDiagnostics.swift:18`) and opens it writable with migrations on, though its type comment says read-only. `ExplanationLiveDiagnostics` falls back the same way (`ExplanationLiveDiagnostics.swift:145`), then copies the file before opening it. Core `LiveDiagnostics` opens `SQLiteStore.defaultPath()` directly in four tests (`LiveDiagnostics.swift:31`, `:52`, `:129`, `:160`) and falls back to it in two more (`:201`, `:254`); only `testLiveQuotaWindowOutcomes` demands a copy (`:313`). `HistoryExperienceSnapshots` opens whatever `KVOTAR_LIVE_DB` names writable | Require an explicit database copy in every live test: skip unless `KVOTAR_LIVE_DB` is set and is not the live path, and open it with `readOnly: true, runMigrations: false` (`SQLiteStore.openReadOnly`) |
| `HistoryDestination.focus == .projects` is carried but never read | The projects hand-off sets `focus: .projects`; nothing reads it (the `.quotaWindow` focus is read). The day's project rows show because the day is selected | Read it (scroll to the project rows) or drop the case |
| Only the live account's history is shown | A remembered account's history is kept and shown nowhere; the switch row is the only trace of it | Proposals, each its own decision: an account picker in History; a "last seen" line for an inactive account ([product scope](product-scope.md#known-gaps)) |
| A comment names a release stage | `HistoryViewModel`'s selection comment ties "nothing persisted" to a release stage | Drop the stage from the comment |

## Code and tests

App: `App/HistoryWindowController.swift`; `App/AppDelegate.swift` (the History wiring);
`App/MenuBarController.swift` (`onOpenHistory`); `App/PollCoordinator.swift` (`historyReport`);
`App/QuotaSurfacePresenter.swift` (`closeActiveSurface`).

Core, under `Packages/KvotarCore/Sources/KvotarCore/`: `History/HistoryReport.swift`
(`HistoryReport`, `WeeklyLimitOutcome`), `History/HistoryReportReader.swift`,
`History/QuotaWindowOutcomes.swift`, `Storage/SQLiteStore+History.swift`; also read:
`SQLiteStore+QuotaSeries.swift` (`quotaSeriesRange`, `quotaSeriesSecondaryRange`),
`SQLiteStore+ModelLimitSeries.swift`, `SQLiteStore+StateTransitions.swift`
(`criticalStateEntries`), `SQLiteStore+Discontinuities.swift`, `SQLiteStore+Retention.swift`
(`historyRollups`), `State/PlanChangeStability.swift`, `Attribution/AttributionEngine.swift`
(`historyReport`). The series and project grouping files in `History/` belong to
[capacity learning](capacity-learning.md) and [local usage](local-usage.md).

UI, under `Packages/KvotarUI/Sources/KvotarUI/`: `Model/HistoryExperience.swift`,
`Model/HistoryDisplay.swift`, `Model/HistoryDisplay+Experience.swift`,
`Model/HistoryDisplay+Recap.swift`, `Model/HistoryDisplay+Quota.swift`, `Model/HistoryWeeks.swift`,
`Model/HistoryDestination.swift`, `ViewModel/HistoryViewModel.swift`, `Views/History/`
(`HistoryView`, `HistoryModeViews`, `HistoryQuotaChart`, `HistoryComponents`, `HistoryTheme`),
`Previews/HistoryPreviews.swift`.

Tests. Core (`Packages/KvotarCore/Tests/KvotarCoreTests/`): `HistoryReportReaderTests`,
`HistoryReportWeeklyLimitsTests`, `HistoryReportReaderAccountTests`, `QuotaWindowOutcomesTests`,
`PlanChangeStabilityTests`,
`NotificationGroupTests.testOverQuotaDisabledDropsOverQuota`. UI
(`Packages/KvotarUI/Tests/KvotarUITests/`): `HistoryExperienceContractTests`,
`HistoryExperienceRecapTests`, `HistoryExperienceQuotaTests`, `HistoryExperienceExploreTests`,
`HistoryExperienceHardBlocksTests`, `HistoryExperienceAllowanceTests`,
`HistoryExperienceChartTests`, `HistoryExperienceAccountTests`, `CodexAccountChangedCopyTests`,
`ClaudeAccountChangedCopyTests`,
`HistoryViewModelReloadAfterChangeTests`, `HistoryDayHoverTests`, `HistoryWeeksTests`,
`HistoryViewModelDestinationTests`, `HistoryViewModelNavigationTests`,
`HistoryViewModelSelectionTests`, fixtures in `HistoryExperienceFixtures`. App:
`QuotaSurfacePresenterTests.testCloseActiveSurfaceClosesWhicheverIsUp`.

Two env-gated harnesses are the only way to see the window without clicking; both skip by default
and are on the expected-skips list. `HistoryExperienceSnapshots` writes PNGs of every mode when
`KVOTAR_SNAPSHOT_DIR` is set; `HistoryExperienceLiveDiagnostics` prints every payload when
`KVOTAR_LIVE=1`. **Always set `KVOTAR_LIVE_DB` to a copy of the database** when running either
one, and only when the person you work for asks ([AGENTS.md](../../AGENTS.md)). Reason: with
`KVOTAR_LIVE=1` and no `KVOTAR_LIVE_DB`, the diagnostics harness falls back to the live file
(`SQLiteStore.defaultPath()`), and both harnesses open the database writable with migrations on
(`SQLiteStore(path:)` defaults), despite the diagnostics' "read-only" comment. Other live
tests share the fallback (see Known gaps).

## Claude app account reconnection

An explicit reconnection to a different verified Claude app account/organization adds an
`account_rebound` fact to the existing account-change markers and recap: “Claude account changed”.
Its detail is “Connected again to the Claude app”. No binding identity is printed or stored in
that event; its `new_value` is the arrived account's key, the digest a switch row holds. When the
switch to that account follows, the two are one row, the switch's (*Account changes* above).
Claude's series are kept per account like Codex's (*One account per tool* above). A stopped
source produces no new quota readings before reconnection. Tests:
`ClaudeAppDisplayTests.testHistoricalSourceAndChangedAccountFact`, `ClaudeAppSourceTests`, and
`HistoryReportReaderAccountTests.testClaudeReconnectFoldsIntoTheSwitchToItsAccountWhateverTheTime`.
