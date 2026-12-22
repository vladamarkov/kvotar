---
summary: The map of Kvotar's spec pages — which page owns which feature and code area, how the pages depend on each other, and which topics have no page yet.
read_when: Starting any change, choosing which spec pages to read for an agreed issue or bug fix, adding a spec page, or moving a rule from one page to another.
---

# Spec index

Each page in `docs/spec/` is the current specification for one topic: the rule, its reason, the
code that implements it and the gaps still open. A page wins over a code comment that disagrees
with it. How the pages fit into a change is in
[CONTRIBUTING.md — What a pull request contains](../../CONTRIBUTING.md#what-a-pull-request-contains).

## What on a page is a rule

- **The description of today's behavior is the current rule.** A change that departs from it
  needs an agreed issue, and its pull request changes the page.
- **Decided** entries are the maintainer's rulings that the code does not follow yet. The ruling is
  the target; its Known-gaps row names the change, and an agreed issue makes it.
- **Questions for owner**, and Known-gaps rows that do not cite a Decided entry, are proposals, not
  approved changes. A recommendation there is not permission to change the code. Each needs the
  maintainer's decision and its own agreed issue.

## How to find the right page

1. If you are working on an agreed issue, read the pages it names first.
2. Otherwise find the feature words or the code you will touch in the tables below. Each page's
   `read_when` line, at its top, names the code and behavior it governs.
3. Follow the links a page makes to the shared pages. A topic page links to a shared rule; it
   does not restate it.
4. If no page covers the behavior, or two pages disagree, say so and get the rule settled before
   you implement it. Do not guess from old comments.

## Shared rules

Four pages define the terms every other page uses. Read the one your change touches even when a
topic page also applies.

| Page | Owns | Feature words | Code areas |
|---|---|---|---|
| [Quota readings](quota-readings.md) | What a limit, a window, a reset and a reading mean; missing, unanchored and stale readings; freshness | limit, window, five-hour, weekly, reset, used, left, stale, null reading | `QuotaSnapshot` in `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift`, reset and staleness checks in `StateEngine`, `DiscontinuityDetector`, the launch restore |
| [State](state.md) | Which state an account is in, severity, priority, thresholds, clearing, and what is not inferred from incomplete data | state, severity, amber, red, at risk, blocked, hysteresis | `Packages/KvotarCore/Sources/KvotarCore/State` |
| [Display semantics](display-semantics.md) | Percent left or used on each surface, colours, unknown and stale wording, cross-surface consistency, the copy rule | percent left, colour, unknown, stale wording, copy | `Packages/KvotarUI/Sources/KvotarUI/Model`, `Packages/KvotarCore/Sources/KvotarCore/UserCopyRules.swift` |
| [Polling](polling.md) | Cadence, extra polls, Kvotar's own refused poll versus the user's spent quota, holds and recovery | poll, cadence, refresh, 429, retry, hold, turn end | `App/PollCoordinator.swift`, `Packages/KvotarCore/Sources/KvotarCore/Polling`, 429 handling in the adapters |

## Topic pages

| Page | Owns | Code areas |
|---|---|---|
| [Diagnostics](diagnostics.md) | Debug logging, extended diagnostics capture and its consent, Save Diagnostics…, the CLI commands that touch them | `Packages/KvotarCore/Sources/KvotarCore/Diagnostics`, `Packages/KvotarCore/Sources/KvotarCore/DiagnosticsCapture.swift` |
| [First-run window](first-run-window.md) | When the first-run window opens, its screens and copy, the notification permission request, launch at login | `Packages/KvotarUI/Sources/KvotarUI/Views/Onboarding`, `App/OnboardingGate.swift` |
| [Product scope](product-scope.md) | What Kvotar is and is not, the two tools and the account kinds it covers, the terms every page assumes, and where to read next | `Packages/KvotarCore/Sources/KvotarCore/Tool.swift`, `Packages/KvotarCore/Sources/KvotarCore/ProductIdentity.swift`; README, VISION, ARCHITECTURE |
| [Credentials](credentials.md) | Finding and reading the Claude and Codex credentials, the read-only posture, an expired, missing or unreadable credential, and what is never done | `KeychainTokenProvider`, `ClaudeTokenProvider` and `ClaudeCredential` in `Packages/ClaudeAdapter`; `CodexTokenProvider` and `CodexAuthFileReader` in `Packages/CodexAdapter`; the expiry gate in `ClaudeAccountAdapter`; `CredentialTreesUntouchedTests` |
| [Storage](storage.md) | The local database, its tables by purpose, retention, migrations and the version pin, the settings table, the legacy AgentPilot import, the single-instance lock | `Packages/KvotarCore/Sources/KvotarCore/Storage`, `Packages/KvotarCore/Sources/KvotarCore/Lifecycle/RetentionScheduler.swift`, `Packages/KvotarCore/Sources/KvotarCore/Lifecycle/PIDLock.swift` |
| [Claude account](claude-account.md) | What is sent with the Claude token, the endpoints and fields that become a reading, plans and account kinds, model-scoped weekly limits, prepaid and extra-usage decoding, the prepaid 401/403 latch | `Packages/ClaudeAdapter` (`ClaudeAccountAdapter`, `ClaudeResponses`) |
| [Codex account](codex-account.md) | The app-server RPC and the `wham/usage` web fallback that become a reading, what is sent with the Codex token, the placeholder-reset rule, plan_type strings, binary discovery and the app-server launch flags | `Packages/CodexAdapter` (`CodexAccountAdapter`, `CodexRPCClient`, `CodexWhamHTTPClient`, responses), `Packages/KvotarCore/Sources/KvotarCore/Adapters/CodexBinaryCandidates.swift` |
| [Menu actions](menu-actions.md) | The right-click menu and its `⋯` twin: items in order, their copy, when each shows or is greyed, the settings available today, the About panel, Quit | `App/MenuBarController.swift` (`contextMenu()`), `App/NotificationPermissionHint.swift` |
| [App lifecycle](app-lifecycle.md) | Launch order, opened by the user or at login, opening Kvotar again while it runs, a second copy's hand-off, the AgentPilot conflict window, when the app window opens and closes, hidden menu-bar item detection and its notice, quit | `App/AppDelegate.swift`, `App/LaunchSource.swift`, `App/SecondInstanceAction.swift`, `App/HandoffInbox.swift`, `App/HiddenItemMonitor.swift`, `App/HiddenItemDetection.swift`, `App/QuotaSurfaceLifecycle.swift`, `App/QuotaSurfacePresenter.swift`, `App/QuotaWindowController.swift`, `AlreadyRunningView` |
| [CLI](cli.md) | The `kvotar` command-line tool: commands and shared options, `status` text and JSON output, `doctor`, version, exit codes, building and installing, what it never does | `Packages/KvotarCLI`, `scripts/cli.sh` |
| [Updates and releases](updates-and-releases.md) | Sparkle update checks and the user's two controls, the bundle identifier, the build channel versus the beta label, version and build numbers, distribution, how a merged commit reaches a release | `App/UpdaterService.swift`, `App/Info.plist`, `project.yml`, `BuildChannel` in `Packages/KvotarCore/Sources/KvotarCore/DiagnosticsCapture.swift` |
| [Local usage](local-usage.md) | Finding and watching each tool's session logs, the launch backfill and its one-time repairs, parsing (no content decoded or stored), token counting and deduplication, subagent and surface attribution, Codex's local databases, the Elsewhere estimate, the local-day report | `Packages/KvotarCore/Sources/KvotarCore/Adapters/JSONLDirectoryWatcher.swift`, `JSONLBackfillReader.swift`, `LocalAdapter.swift`; `ClaudeJSONLParser`, `ClaudeLocalAdapter`, `CodexJSONLParser`, `CodexLocalAdapter`, `CodexSQLiteMetadataReader`; `Packages/KvotarCore/Sources/KvotarCore/Attribution`; `OffMachineEstimator` |
| [Capacity learning](capacity-learning.md) | The community limit table, the personal observed ceiling and the quota 429 rows behind it (all dormant today), the work-per-1% series | `Packages/KvotarCore/Sources/KvotarCore/Limits`, `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+QuotaLimitEvents.swift`, `Packages/KvotarCore/Sources/KvotarCore/History/WorkPerPercentSeries.swift` |
| [Credits and monthly limits](credits-and-monthly-limits.md) | Credits and monthly spend as a product: money states, the credits card, the Codex credits and spend section, the monthly layout, the monthly spend rate and forecast, the monthly attribution split, spend control, `runway_days` | `Packages/KvotarCore/Sources/KvotarCore/State/MoneyState.swift`, `Packages/KvotarCore/Sources/KvotarCore/Forecast/MonthlySpendRate.swift`, `MonthlyAttributionEstimator.swift`; the monthly and credits parts of `DisplayFormatter`; `CreditsCardSectionView`, `CreditsSpendSectionView` |
| [Estimated value](estimated-value.md) | The bundled price list, model matching and the fallback, unpriced models, the estimated token value and its spans, why it is never called a cost | `Packages/KvotarCore/Sources/KvotarCore/Pricing`, `Resources/pricing.json`, `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+EstimatedValue.swift`, `SQLiteStore+UnpricedModels.swift` |
| [Forecast](forecast.md) | Burn, runway and pace for five-hour and weekly windows: forecast tiers, the burn buffer, the blended rate, the pace clock and its grace, shadow outputs, `forecast_log`, cold start | `Packages/KvotarCore/Sources/KvotarCore/Forecast` (`ForecastEngine`, `Forecast`, `ShadowForecast`, `ShadowPolicy`, `ShadowTables`, `ForecastLogRecorder`), `QuotaSnapshot.paceExceeded`, `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+ForecastLog.swift` |
| [Notifications](notifications.md) | Which notifications Kvotar sends and when each fires or is held back: both firing paths, arbitration, caps, block episodes, the weekly ladder, the low-allowance gate, launch behaviour, the groups inside the engine, permission requests and reads, delivery and Focus, withdrawal at reset, every title and body | `Packages/KvotarCore/Sources/KvotarCore/Notifications` (`NotificationEngine`, `NotificationTypes`, `WeeklyLadder`, `WindowFact`), `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+Notifications.swift`, `App/UserNotificationPresenter.swift`, `App/NotificationFixture.swift` |
| [Menu bar](menu-bar.md) | The status item's content: the three display modes and their setting, the per-tool string and its steady, reminder and held shapes, the runway slot, how the money glyph is drawn, width and motion, the amber reminder and its acknowledgement | `Packages/KvotarUI/Sources/KvotarUI/Model/MenuBarDisplay.swift`, `MenuBarWidth.swift`, `MenuBarReminder.swift`, `ReminderEpisode.swift`, `Packages/KvotarUI/Sources/KvotarUI/Views/MenuBarItemView.swift`; the menu-bar functions of `DisplayFormatter`; the status-item parts of `App/MenuBarController.swift` |
| [Popover](popover.md) | The popover frame, shown in the popover and the app window: phases and their cards, tabs and the default tab, section order, scrolling and height, the recommendation, the Codex notes card, the local-activity layout, where the credits sections sit, the History footer | `Packages/KvotarUI/Sources/KvotarUI/Views/PopoverView.swift`, `ClaudePopoverContent.swift`, `CodexPopoverContent.swift`, `StatusCards.swift`, `WelcomeView.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/PopoverViewport.swift`, `Packages/KvotarUI/Sources/KvotarUI/Views/Sections/RecommendationSectionView.swift`, `LocalActivitySectionView.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/LocalActivitySection.swift`; the default-tab code in `AppViewModel` |
| [Explanations](explanations.md) | Hover cards and their copy table, peek and pin, the verdict anatomy, the "Since you last looked" line | `Packages/KvotarUI/Sources/KvotarUI/Model/ExplanationRegistry.swift`, `Packages/KvotarUI/Sources/KvotarUI/Views/ExplanationLayer.swift`, `AppViewModel+ExplanationLayer.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+Anatomy.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/DeltaLine.swift`, `AppViewModel+DeltaLine.swift`; the fixture `Packages/KvotarUI/Tests/KvotarUITests/Fixtures/explanation_registry.md` |
| [History window](history.md) | The History window: how it opens and lives, its typed destinations, the four modes (Weekly recap, Explore quota, Explore usage, Hard blocks), the 30-day report, the window-outcome fold, the work-per-1% display gate | `Packages/KvotarCore/Sources/KvotarCore/History` (`HistoryReport`, `HistoryReportReader`, `QuotaWindowOutcomes`), `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+History.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/HistoryExperience.swift`, `HistoryDisplay*.swift`, `HistoryDestination.swift`, `Packages/KvotarUI/Sources/KvotarUI/ViewModel/HistoryViewModel.swift`, `Packages/KvotarUI/Sources/KvotarUI/Views/History`, `App/HistoryWindowController.swift` |
| [History window v2](history-v2.md) | **Built through step D; step E (removal) is not:** the one-page History window that replaces the four modes: the period switch, the headline, the Limits and Work tables for Claude and Codex side by side, coverage, the dark look, what goes away, and the build steps | `HistoryPageView`, `HistoryPageViewModel`, `HistoryDisplay+Page*.swift`, `HistoryReportReader.pageFacts`, `PollCoordinator.historyPage`; the old modes' code is on the [History window](history.md) page |
| [Account summary](account-summary.md) | The popover's account summary (display only): which limit leads, caption and meter, verdict lines outside the monthly family, header facts and their gate, the long-limit strip, model warnings, OTHER LIMITS rows, plan badge and source tag | `Packages/KvotarUI/Sources/KvotarUI/Model/AccountLimitSelection.swift`, `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+LimitSelection.swift`, the header and verdict functions of `DisplayFormatter`, `Packages/KvotarUI/Sources/KvotarUI/Views/Sections/HeaderSectionView.swift`, `OtherLimitsSectionView.swift` |
| [Usage breakdown](usage-breakdown.md) | **Agreed and built:** the popover section that replaced `LOCAL ACTIVITY · TODAY`: its period steps and views, the provider's split by product, this Mac's projects for any period, where the Elsewhere estimate is shown, Claude's saved weekly split, the Codex weekly history read, the section's hover cards and its off switch | Step A: `Packages/ClaudeAdapter/Sources/ClaudeAdapter/ClaudeResponses.swift` (`scope.surface` no longer decoded). Step B: `ClaudeResponses.swift` and `ClaudeAccountAdapter.swift` (the split), `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift` (`WeeklySplit`, `QuotaSnapshot.weeklyWindow`), `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+WeeklyWindows.swift` and migration `v29_weekly_windows_and_claude_split`. Step C: `Packages/KvotarCore/Sources/KvotarCore/Attribution/` (`LocalReportPeriod`, `LocalReportRetention`, the period report in `DailyLocalReport` and `DailyLocalReportReader`). Step D: `Packages/KvotarUI/Sources/KvotarUI/Model/UsageBreakdownPeriods.swift`, `LocalActivitySection.swift`, `DisplayFormatter+LocalActivity.swift`, `Packages/KvotarCore/Sources/KvotarCore/Attribution/LocalPeriodSpan.swift`, `App/PollCoordinator.swift` (`refreshPeriodReport`). Step E: `Packages/KvotarCore/Sources/KvotarCore/Attribution/ProductSplit.swift`, `UsageBreakdownSettings.swift`, `SQLiteStore+WeeklyWindows.swift` (`weeklyProductEvidence`), `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+ProductView.swift`, `App/PollCoordinator.swift` (`retryProductsIfNeeded`, `refreshProductsSetting`). Step F: `Packages/CodexAdapter/Sources/CodexAdapter/CodexWhamHTTPClient.swift` (`fetchPlanLimitHistory`), `CodexPlanLimitHistory.swift`, `CodexAccountAdapter.swift` (the binding), `CodexAdapterComposition.swift`, `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+CodexWeeks.swift` and migration `v30_codex_week_reports`, `Attribution/CodexWeekMatch.swift`, `App/PollCoordinator.swift` (`runHistoryStep`) |
| [Plan Check v2](plan-check-v2.md) | **Agreed, implementation in progress.** Eight-week advice, historical evidence, early resets, comparisons and admin requests. Takes precedence over the baseline below for these changes. | `PlanCheck/*` (Core), `Model/PlanCheckDisplay*.swift`, `Views/PlanCheck/*` (UI) |
| [Stops, past readings and the plan check](stops-and-plan-check.md) | **Built:** Kvotar's own record of each stop, usage credits kept by month, the one-time import of past limit readings from Codex's logs and the Claude desktop app's file, the plan fields kept as read, the bundled plan table, and the Plan check window with one conclusion and at most one suggestion per tool, its popover line and the `Plan check ›` link beside History | `PlanCheck/*` (Core), `Model/PlanCheckDisplay*.swift`, `ViewModel/PlanCheckViewModel.swift`, `Views/PlanCheck/*`, `Views/PlanCheckLineView.swift` (UI), `App/PlanCheckWindowController.swift`, `App/PlanCheckRefresher.swift` |

## Topics without a page yet

Until a topic has a page, its code, its tests and the [decision records](../decisions/) describe
it. These pages are planned; the names are the intended file names. When you need one of these
rules, read the code and the shared pages above, and say that the topic has no page yet.

Every planned topic has a page today.

## Adding or changing a page

- One topic per page. A new page starts with front matter (`summary`, `read_when`), then
  **Questions for owner** (or "None"), any **Decided** rulings, the current rules with their reasons, rejected
  alternatives where they matter, **Known gaps**, and code and test pointers.
- When a page lands, move its row from *Topics without a page yet* to *Topic pages* in the same
  pull request.
- A rule lives on exactly one page. If you need it elsewhere, link to it.
