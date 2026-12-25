---
summary: The popover's account summary — which limit leads the header (the hero), its number, caption and meter, the verdict lines outside the monthly family, the hero's detail lines, the two header facts and their display gate, the long-limit strip, model warnings, the OTHER LIMITS rows and model groups, the plan badge and email, and the quota source tag.
read_when: Changing DisplayFormatter.selectLimit, AccountLimitSelection, AccountLimitCandidate, HeroReason, LimitStatus, HeaderSection, HeaderVerdict or VerdictFamily (outside the monthly family), HeaderFact, ModelLimitWarning, LongLimitStrip, OtherLimitRow, OtherLimitsSection; DisplayFormatter.header, headerVerdict, overQuotaVerdict, verdictRemovedAsNotStarted, longLimitScopesPrimary, limitCaption, heroDetailLines, headerFacts, burnHasDisplayEvidence, burnTier, longLimitStrip, modelLimitWarnings, otherLimitsSection, planDisplayName, sourceTag; HeaderSectionView (not its anatomy code) or OtherLimitsSectionView; which limit the popover leads with, a verdict sentence, a header fact, the strip, a model warning or an OTHER LIMITS row.
---

# Account summary

## Questions for owner

1. **"Spend control": a state or a condition?** This page meets the term once: the verdict row
   `Spend limit reached` is chosen by the *state* Spend control ([state](state.md#the-states)),
   while [credits and monthly limits](credits-and-monthly-limits.md#spend-control-as-a-condition)
   uses the same words for the *condition* (the pool is reached). Today's code is described below
   as it is; which page's meaning the word keeps is open with the other pages.

## About this page

This page is the specification for the **account summary**: the header at the top of each tool's
tab and the `OTHER LIMITS` section under it. It covers **display only**: which limit is shown,
in which words and colours. How a provider's payload becomes a reading, including plan strings
and model allowances, is [Claude account](claude-account.md) and
[Codex account](codex-account.md). The same view shows in the app window, which draws the
popover's content unchanged ([app lifecycle](app-lifecycle.md#when-the-app-window-opens-and-closes)).

It replaces the private Implementation Baseline §15.2 (the selected-limit contract, the scope of
header facts, the display half of independent model windows) and §15.3 (readability and the
separate model warning); the private UI Spec's top-level popover-contract and readability
amendments (their header and `OTHER LIMITS` parts), Part 1 §2.2 (header section), the non-monthly
rows of Part 1 §2.2a (runway verdict templates), the verdict layout left in Part 1 §0.4, and
Part 2 §2.2 and §2.3 (Codex header and account-quota section); and the decision records behind
them. Change this page in the same commit as the code it describes.

What this page does **not** own:

| Topic | Page |
|---|---|
| The popover frame: tabs, phases, section order, the recommendation, the Codex notes card, local activity, sizing | [popover](popover.md) |
| Hover cards on every element, the verdict's anatomy (click to pin), the "since you last looked" line. Their view code sits in `HeaderSectionView` (the peek and pin state, `VerdictAnatomyView`) | [explanations](explanations.md) |
| The monthly verdict family, the monthly meta line, the monthly strip's amounts, the monthly burn fact, the organization credits line | [Credits and monthly limits](credits-and-monthly-limits.md#the-monthly-layout) |
| States, ranks, the long-limit tiers, hard blocks, block episodes, the model-warning constant | [State](state.md) |
| Burn, runway, the pace clock and the exhaustion data | [Forecast](forecast.md) |
| The Elsewhere estimate, now the `Elsewhere` row of the usage breakdown | [Usage breakdown](usage-breakdown.md#the-elsewhere-row); its arithmetic [local usage](local-usage.md#the-elsewhere-estimate) |
| Percent left, rounding, colours, unknown and stale wording, clocks and countdowns, the copy rule | [Display semantics](display-semantics.md) |
| Not-started, expired and withdrawn windows; window names; rule W | [Quota readings](quota-readings.md) |
| The menu-bar string, its runway slot, the steady weekly slot and the long-limit reminder | [menu bar](menu-bar.md) |

## The seam with the popover frame

**One selection per render.** `claude()` and `codex()` build one `AccountLimitSelection` and hand
it to the header, its burn fact and `OTHER LIMITS`. All three read it, so they cannot name
different limits. The hero and the `OTHER LIMITS` rows are two parts of one result: every limit is
either the hero or a row, exactly once. (`DisplayFormatter.claude`, `codex`;
`AccountLimitSelection.others`; test
`AccountLimitSelectionTests.testMainWeeklyOnlyPlusSparkPreservesAllThreeWindows`)

The summary meets the rest of the popover through two optional fields on each tool's display
state: `header` (`HeaderSection`) and `otherLimits` (`OtherLimitsSection`). Everything from the
top of the header to the last `OTHER LIMITS` row is this page's; where those two sit in the
section order is [popover](popover.md)'s. (`ClaudeDisplayState`, `CodexDisplayState`;
`ClaudePopoverContent`, `CodexPopoverContent`)

## Which limit is the hero

**Candidates are only what the provider sent.** A missing window makes no candidate and no row.
The candidates are the primary window, the secondary (weekly) window, the monthly meter, and
each window of each model allowance that carries a used percent or a reset. A model window with
only a width is an expired one and is dropped. (`selectLimit`; tests
`testNoLimitsYieldsNoHero`, `testExpiredModelWindowIsNotACandidate`)

- **The primary slot is kept even when empty,** so a null, expired or withdrawn primary still
  shows as the `——` placeholder. The one exception is the monthly layout: with no primary used
  percent and a monthly meter, the primary makes no candidate and the meter leads
  ([credits](credits-and-monthly-limits.md#the-monthly-layout)).
- **A Codex weekly-only account is not a missing primary.** Its weekly *is* the primary slot and
  leads as `Weekly quota left`. (test `testWeeklyOnlyMainAllowanceIsThePrimaryHero`)

**The hero is chosen in this order** (`selectLimit`, `HeroReason`):

| Step | When | Hero | `HeroReason` |
|---|---|---|---|
| 1 | A hard block with a [block episode](state.md#blocks-are-episodes) | The limit that blocks: primary, weekly or monthly | `blocked(limitIdentified: true)` |
| 2 | Spend control with no episode | The monthly meter, else the primary | `blocked(…)`, identified only with a meter |
| 3 | Over quota with no episode | The primary, else the monthly | `blocked(…)`, identified only when the primary reads 100 % |
| 4 | Stale, Idle or Null window | The primary slot, else the monthly | default |
| 4b | The secondary weekly owns the menu-bar warning: its steady amber slot `wk30%`, or its held red `⚠wk 9%` | The weekly | `weeklyLead(.aheadOfPace / .nearlySpent)` (`DisplayDecision.weeklyLead`) |
| 4c | A weekly-only plan whose seven-day primary owns the warning (amber or red tier, no `◔` runway) | The primary, which is the weekly | `weeklyLead(…)` (`DisplayDecision.primaryWeeklyLead`) |
| 5 | A five-hour warning state (Elevated, At risk, Bad timing, Fast burn spike, Off-machine burn, Multi-surface) | The primary | `stateWarning` |
| 6 | Otherwise | The primary; else the monthly | default |

Why the order:

- **Only the limit that stops you leaves the primary.** A spent weekly used to sit a row down while
  the header showed a five-hour window with room. Since a block takes the hero, the number, the
  verdict and the reset all name the limit holding the user. A stale block keeps its hero, since a
  block survives staleness ([state](state.md#what-is-not-inferred-from-incomplete-evidence)).
  (tests `testASpentWeeklyTakesTheHeroAndGreysTheFiveHour`,
  `testSpendControlIsTheMonthlyBlockWhereAMeterExists`,
  `testOverQuotaKeepsThePrimaryAndSaysWhetherTheLimitIsIdentified`)
- **The popover leads with the limit that owns the menu-bar warning** (maintainer ruling
  2026-12-08). **One display decision per reading** (`DisplayDecision`) names that limit for
  every surface. `AppViewModel` builds it once per poll at the poll's time and hands the same
  value to the menu bar (steady string, `◔`/`wk` slot, reminder cycle) and to every popover
  render (hero, verdict, colour, strip, rows and their hover), which read it rather than
  deciding again; it rides the selection (`AccountLimitSelection.decision`). It holds the owner
  (the five-hour runway or red, a weekly or monthly block, or the red / amber head of Core's one
  ranking, `rankedLongLimit`: the secondary weekly, the monthly and a seven-day primary; worst
  tier, then the nearer reset), each limit's own current assessment, the elevated limits the
  reminder cycle carries, the five-hour runway and a long primary's calendar position (the hero
  hover's pace line, `testTheWeekPaceHoverReadsTheReadingsAssessmentTime`). A popover re-rendered
  past a reset before the next poll keeps only what its snapshot still holds: a monthly that
  rolled over loses its row, its strip and every claim from the retained decision together
  (`testAMonthlyThatResetBeforeTheReopenLeavesNoStrip`).
  **A runway the bar shows owns the popover too**: At risk, or a `◔` runway under any amber
  long limit — a seven-day primary's calendar amber included — keeps the five-hour hero in the
  bar's colour with its estimate (`testAnAtRiskRunwayOnASevenDayPrimaryIsRedLikeTheBar`,
  `testAFastBurnRunwayOnASevenDayPrimaryKeepsItsEstimate`,
  `testEveryCollisionNamesOneWinnerOnEverySurface`). Only the two warning tiers count, never a held
  state alone, so a monthly rollover's held red cannot become a weekly warning about an on-pace
  week (`WeeklyLeadTests.testAMonthlyRolloverHoldClaimsNoWeeklyWarning`). A weekly-only plan's
  red week and a red monthly name the same limit on the bar and in the popover whichever resets
  first (`testABarAndPopoverNameOneRedLimitWhicheverResetIsNearer`); the week keeps its own
  colour on the hero when the monthly owns the warning, and its verdict is its own current tier
  (`Nearly spent. At this week’s pace, it will run out early.`), never the held row's "safe if
  this pace holds". The verdict's line 2 states the weekly reset, so no second reset line sits
  under it. An amber weekly slot `wk30%`, a red `⚠wk 9%` or a weekly block `⚠wk 0%` makes the
  weekly the hero; an urgent five-hour runway `◔~20m` or a five-hour red keeps the five-hour,
  because each takes the bar back too (`DisplayDecision.weeklyLead`). The amber lead
  needs a five-hour reading, as the `wk30%` slot does; the red and blocked leads do not, with or
  without a monthly pool. A weekly-only plan's weekly is the primary and leads already; when it
  is amber or red, its header takes the same weekly verdict, colour and reset line (row 4c), while
  its menu-bar string stays ordinary and an At risk runway verdict still leads
  (`WeeklyLeadTests.testAWeeklyOnlyPopoverTakesTheWeeksColourVerdictAndReset`,
  `testAWeeklyOnlyAtRiskKeepsItsRunwayVerdict`). A hot
  **monthly** still does not take the hero; it speaks through the strip. (tests
  `AccountLimitSelectionTests.testANearlySpentWeeklyLeadsThePopover`,
  `WeeklyLeadTests`, `testHeldLongLimitRankKeepsThePrimaryHero`,
  `testNearCapMonthlyIsNotPromotedOverAPopulatedWindow`)
- **A five-hour warning keeps the primary** because it carries the validated forecast. (test
  `testPrimaryWarningStateKeepsThePrimaryOverAHotWeekly`)
- **Nothing is chosen from frozen or absent data.** Stale, Idle and Null window keep the primary
  slot. (test `testStaleWithholdsStatusExceptTheKnownBlock`)
- **A model allowance is never the hero,** even when spent or the only one with a value. It shows
  as a model warning and in `OTHER LIMITS`. A model limit stops one model, and a header about it
  would read as the whole account stopped. (test
  `testModelOnlyWarningNamesTheModelAndKeepsTheAccountHero`)

The weekly leads in a block and while it owns the bar's warning; the code's final "weekly"
fallback is still never reached, since the primary slot exists whenever no monthly meter does
(Known gaps). **A five-hour slot with no reading is never a row:** when the weekly leads over
Claude's overnight shape, no `5-hour —` line appears underneath.

**Only a primary hero carries burn and runway.** `ForecastEngine` measures the primary series
alone, so a weekly or monthly hero inherits no runway and the exhaustion verdict needs a primary
hero. (`AccountLimitSelection.forecastApplies`; `exhaustionRunwayMinutes`;
[forecast](forecast.md#runway))

## The hero, caption and meter

- **The number** is the hero's percent left, bare
  ([display semantics](display-semantics.md#one-convention-the-number-says-what-is-left)). It is
  the menu bar's figure except while the bar shows a long limit instead ([menu bar](menu-bar.md)). At or past
  100 % used it reads `0%`; there is no overflow, and the used figure lives only in the hover
  card's bridge line ([explanations](explanations.md)). With no
  value it is the `——` placeholder, drawn smaller and muted so it never reads as a number.
  (`header`: `heroText`; `HeaderSectionView`: `heroIsPlaceholder`)
- **The caption** under it names the limit (`limitCaption`):

| Hero | Caption |
|---|---|
| Primary or weekly window | `[name] quota left`: `5-hour quota left`, `Weekly quota left`, or the window name from its width ([quota readings](quota-readings.md#limits-and-windows)). A Codex primary with no named width reads `Window quota left` |
| The same, on a stale reading (not a block, not a not-started window) | `Last known 5-hour quota`, `Last known weekly quota` |
| Monthly money meter (Claude) | `Monthly spend limit left` |
| Monthly credits meter (Codex) | `Monthly usage limit left` |

- **The meter** drains: its fill is what is left, empty at no value and at or past 100 % used; no
  overflow stripe. (`header`: `progress`; test
  `DisplayFormatterV46Tests.testHeaderOverQuotaReadsZeroLeftOverAnEmptyBar`)
- **The number and the meter take the hero limit's colour, and only it** (maintainer ruling
  2026-12-08; `heroColour`). A weekly that leads paints them in its own tier: amber ahead of its
  pace, red nearly spent or blocked. A stale hero is neutral grey; a confirmed block keeps its red.
  A five-hour hero takes the state's colour, except that it stays green while a long-limit rank
  holds for **another** limit (a monthly) — `longLimitScopesPrimary`, which the verdict's colour
  reads too. (`header`: `heroCue`; tests
  `LongLimitSurfaceAgreementTests.testTheHeroInkFollowsTheLimitInTheHeaderNotTheAccount`,
  `WeeklyLeadTests.testAnAmberWeeklyLeadsOverAPopulatedFiveHourWindow`)
- VoiceOver hears the status word on the number; the meter is hidden from it, since it adds no
  fact. (`HeaderSectionView`)

## Verdict lines outside the monthly family

Two lines under the caption. Line 1 is the verdict, in advice voice; line 2 is the numbers behind it,
in data voice, in a fixed token order ([voice](display-semantics.md#voice)). Line 2 is `—` where
nothing is known, and absent where a row has no numbers to add. (`headerVerdict`,
`overQuotaVerdict`; `HeaderVerdict`, `VerdictFamily`)

**Colour** is the state's own dot, never a recomputed threshold, except the green of the
long-limit exception above and the weekly lead's own tier. Condition rows (sign-in,
reconnecting, unknown, idle, the stale row) are grey.

**First match wins:**

| # | Case | Line 1 | Line 2 |
|---|---|---|---|
| 0 | The weekly leads, ahead of its pace (amber) | `At this week’s pace, it will run out before reset.` | `Resets [date] · in [time]` (item 14) |
| 0a | The weekly leads, nearly spent (red) | `Nearly spent. At this week’s pace, it will run out early.` | `Resets [date] · in [time]` (item 14) |
| 0b | The weekly is the identified block (any freshness; Over quota or Spend control — with a monthly pool spent too, the weekly that frees the account last) | The weekly block row below | |
| 0c | Stale, a window hero with a figure, no block, not the monthly layout, not a not-started window: sign-in expired / polls refused | As rows 3 and 3a | `—` |
| 0d | … otherwise | `Last reading at [clock].` (grey) | `Waiting for a fresh reading` |
| 1 | Monthly layout (a monthly meter and no primary value) | The monthly family: [credits](credits-and-monthly-limits.md#the-hero-and-its-lines) | |
| 2 | State Spend control | `Spend limit reached` | `—` |
| 3 | No primary value (Null window, or the primary is unknown): sign-in expired | `Claude Code sign-in expired. Run Claude Code in Terminal.` (grey) | `—` |
| 3a | … polls refused | `Reconnecting…` (grey) | `—` |
| 3b | … the window expired while stale, or rule W retracted it | `—` (grey) | `—` |
| 3c | … otherwise (a fresh provider-null window) | `No active session` (Claude) / `No active window` (Codex) | `—` |
| 4 | Idle with a cached value: polls refused | `Reconnecting…` (grey) | `—` |
| 4a | … otherwise | `—` (grey) | `—` |
| 5 | Over quota, or the primary at 100 % or more | The block rows below | |
| 5a | A monthly hero over a populated window | The monthly family. No path reaches this row today: spend control (row 2) wins first (Known gaps) | |
| 6 | Codex low-allowance shape | **No row** | |
| 7 | The primary hero has not started | **No row** | |
| 7a | A calm week with a short-term projection: a long primary hero, its own weekly assessment calm, green, the burn projecting a stop before the reset, no `◔` runway (`calmWeekProjectedRunway`) | **No row**; the hero detail reads `Resets [date]`, and Forecast details `At the recent usage rate, quota could run out [stop].` (hands-on review, 2026-12-09) | |
| 8 | Exhaustion before the reset (`exhaustionRunwayMinutes`) | `Won't make it — slow down or you'll stop [stop]`; Claude with credits off or their cap spent: `Won't make it — you'll be blocked [stop]`. `[stop]` is `in ~1h56m` under 6 h, `in ~13h` to 48 h, `around Dec 12` from 48 h (`Fmt.estimatedStop`) | `stops ~[clock] · resets [clock]`; from 48 h `resets [clock]` alone — the raw runway is in Forecast details since item 14 |
| 9 | A window a day or wider, fresh, with a reset: a warning colour still held | `Was on track to run out — safe if this pace holds` | none |
| 9a | … the pace clock fires | `Above pace — [used]% used` | none |
| 9b | … otherwise | `On pace` | none |
| 10 | A runway and a reset ahead: a warning colour still held | `Was on track to run out — safe if this pace holds` | `resets [clock] · in [countdown]` (runway in Forecast details) |
| 10a | … margin under 30 min | `Safe, barely — reset beats you by ~[margin]` | same |
| 10b | … a long-limit rank holds for a monthly (the weekly would lead) | `Safe at this pace — [window] reset comes first` | same |
| 10c | … otherwise | `Safe at this pace — reset comes first` | same |
| 11 | No burn rate yet | `Measuring…` | `resets [clock] · in [countdown]`, or `—` |
| 12 | Otherwise: a burn rate exists but no row above applied (meant for a measured zero) | `Nothing burning` | `no burn · resets [clock] · in [countdown]` |

(Tests: the `testVerdict` cases of `DisplayFormatterV46Tests`, among them
`testVerdictHealthyResetsFirst`, `testVerdictExhaustsBeforeResetRedInCriticalState`,
`testVerdictNoBackstopBlocksBeforeReset`, `testVerdictMeasuringWhenBurnUnknown`,
`testVerdictNothingBurningWhenRunwayInfinite`, `testVerdictNullWindowByTool`,
`testVerdictIdleAndSpendControl`, `testVerdictThinMarginBoundary`,
`testVerdictHeldWarningTakesDeEscalationRow`, `testVerdictWeeklyBurstUnderPaceReadsOnPace`,
`testVerdictWeeklyOverPaceIdleReadsAbovePaceCalm`, `testVerdictWeeklyHeldWarningDropsDetailLine`,
`testNearlySpentWeeklyTakesTheVerdict`, `testTheWeeklyVerdictsTimeWordsFollowTheCountdownBand`;
`WeeklyLeadTests.testAStaleReadingIsGreyDatedAndTierless`,
`testStaleKeepsReconnectingAndExpiredAndAConfirmedBlockStaysAhead`;
`DisplayFormatterTests.testRateLimitedFreezeRendersReconnectingOverIdleDashesWithCachedData`,
`testCredentialExpiredFreezeRendersSigninExpiredClaude`)

Why each rule:

- **The weekly that leads speaks about the week** (rows 0–0b). Its verdict comes first, ahead of
  the monthly layout and the null five-hour window, because Claude's overnight reading has no
  five-hour window and a weekly about to stop the account must not read `No active session` or a
  monthly balance. `[time]` follows [display semantics](display-semantics.md): a countdown under
  48 hours (`14h 5m`), whole days rounded up above (`4 days`).
- **The stale header says when it last knew, and nothing about now** (rows 0c–0d): no forecast,
  neutral ink. The more specific conditions keep their own lines, and a confirmed block stays
  ahead of reconnecting and sign-in-expired copy. The monthly layout keeps its own stale grammar.
- **Sign-in expired names its fix.** Waiting cannot repair it; only Claude Code run in Terminal
  renews the sign-in. The Claude app is offered on [its own card](popover.md#claude-app-connection),
  never on this line. It wins over `Reconnecting…`, which promises a recovery by waiting. Neither
  says why the reading is old ([the copy rule](display-semantics.md#the-copy-rule-no-polling-words)).
- **`No active session` is a claim, so it is withdrawn when it may be false**: after an expiry
  seen only while stale, or when local work proves a window open
  ([rule W](quota-readings.md#retracting-a-falsified-not-started-claim-rule-w)). The unknown form
  is `—`.
- **Two shapes have no row at all** (6 and 7). Every row from 8 on answers a question about burn.
  On the low-allowance shape one turn can move the meter by a fifth, and a window that has not
  started has nothing to burn. `Measuring…` would promise a number that never comes; `Nothing
  burning` would claim a measured calm. The not-started fact is already on screen twice: `100%`
  under `5-hour quota left`, and the `not started` detail line. The rule applies only when the
  not-started primary is the hero, so a block on another limit keeps its verdict. The removed row
  still has an identity (`verdictFamily = .notStarted`) for the "since you last looked" line.
  (`verdictRemovedAsNotStarted`; tests `DisplayFormatterNotStartedTests`
  `testTheRolloverFrameStatesTheFactAndStops`, `testTheRemovedRowStillNamesItself`,
  `testABlockingWeeklyOverAnUnanchoredPrimaryKeepsItsVerdict`;
  `DisplayFormatterLowAllowanceTests.testVerdictIsNotRenderedOnTheShape`,
  `testOverQuotaVerdictStillRenders`)
- **Exhaustion needs both clocks.** The burn average spans minutes; against a week, "runway
  shorter than the reset" is nearly always true. The row also needs the pace clock and a primary
  hero. The menu bar's runway slot reads the same decision, so the two cannot disagree
  (`MenuBarExhaustionAgreementTests.testMenuBarRunwayImpliesExhaustionVerdict`). The decision's
  data is [forecast](forecast.md#the-pace-clock)'s.
- **A window a day or wider answers with pace,** not burst grammar, and holds from the first poll
  because the pace clock needs no burn history. These rows carry no line 2: their only number is
  the reset, which the detail line below states once. On a stale reading they fall through to the
  ordinary rows, since a pace verdict from frozen data would be a confident claim.
- **The held row.** The state calms only after three agreeing polls
  ([the hold](state.md#calming-down-the-de-escalation-hold)); the forecast has no memory. While a
  warning colour is held, "Safe at this pace" in amber would assert safety in the colour of
  danger, so the row names what the colour still carries. It also pre-empts `Safe, barely`.
- **The thin margin (30 min)** is its own display constant, deliberately not wired to the At-risk
  gate, so a notification tune never moves popover copy. (`thinMarginMinutes`)
- **Scoped wording under a strip.** With a monthly strip below saying the budget is tight, an
  unqualified "reset comes first" would read as *you are fine*. Naming the window makes the two
  lines fit.
- **`Measuring…` is not `Nothing burning`.** One says the burn cannot be told yet; the other is a
  measured zero (the cold-start phase is [forecast](forecast.md#cold-start-and-the-forecast-tiers)'s).
- **`~` marks forecast estimates only** (runway, margin, the stop clock), never the reset clock.
  (test `testVerdictHasNoDoubleTilde`)

### The block rows

The words name **which limit stopped you**, read off the [block episode](state.md#blocks-are-episodes).
A weekly's reset is days out, so it is a date; the five-hour reset is a clock.

| Case | Line 1 | Line 2 |
|---|---|---|
| The primary is spent | `Stopped — quota returns at [clock]`; no known reset: `Stopped — new requests blocked` | `blocked · resets [clock] · in [countdown]` |
| The weekly is spent (with or without the five-hour) | `Weekly quota exhausted.` | `Resets in [time]` — `Resets in 3 days`, `Resets in 18h 7m` |
| Claude, usage credits paying (on, cap not spent) | `Running on credits — every token costs now`, led by the money glyph in charging colour | Fresh: `[amount] · [reset]`; stale: `over quota · [reset] · in [countdown]`; `—` when no token is known. The amount is `[amount] of [cap] this month` for organization credits, else `[amount] this window`. The reset is `weekly resets [date]` on a weekly block, else `resets [clock]` |

- **Codex always takes the plain block rows;** it has no money state
  ([credits](credits-and-monthly-limits.md#money-states-claude)).
- **A missing reset is never invented:** the line drops its clause.
- **Money tokens show only on a fresh reading;** stale, the line keeps the block fact without
  amounts. (test `DisplayFormatterTests.testStaleAccruingKeepsVerdictDropsMoneyTokens`)
- When credits are on but their cap is spent, the plain block row applies; on an organization
  seat the credits line is added under the hero
  ([credits](credits-and-monthly-limits.md#organization-card-team)).

(Tests `DisplayFormatterTests.testOverQuotaCase1CreditsAccruing`, `testOverQuotaCase2LastObserved`,
`testCodexOverQuotaCopy`; `DisplayFormatterV46Tests.testVerdictOverQuotaCodexHardBlock`,
`testVerdictQuotaSpentExactly100NoCredits`, `testVerdictAccruingInEuros`;
`LongLimitSurfaceAgreementTests.testFrameAWeeklySpentCharging`,
`testFrameBWeeklySpentCapReached`, `testABlockedHeaderStatesItsResetOnce`)

## Hero detail lines

Muted lines under the verdict (and under the strip). **The reset is stated once on the header.**
(`heroDetailLines`)

| Hero | Lines |
|---|---|
| Primary or weekly, not the block | Its reset: `not started` on a not-started window; `resets in [N days]` at 48 h or more; `resets in [h m]` on a window a day or wider; nothing on a shorter window, whose verdict line 2 carries the reset |
| Primary or weekly that is the block | No reset line: the block verdict names its own |
| A weekly that leads | No reset line: its verdict's line 2 is the time to the weekly reset |
| Any primary or weekly hero in a block on an organization seat whose credits are spent | The organization credits line ([credits](credits-and-monthly-limits.md#organization-card-team)) |
| Monthly meter | The monthly meta line ([credits](credits-and-monthly-limits.md#the-hero-and-its-lines)) |

Why: the header once stated one weekly reset three times in four lines. A block hero once read
`resets [date]` / `in [countdown]` / `resets in [countdown]` top to bottom.
(tests `DisplayFormatterWindowGrainTests.testHeroResetLineOnALongWindow`,
`testHeroResetLineOnUnanchoredWindow`, `testHeroResetLineSub48hFallsBackToCountdown`,
`testHeroResetLineAbsentOnFiveHourWindow`, `testHeroResetLineAbsentWithoutAWidth`;
`LongLimitSurfaceAgreementTests.testABlockedHeaderStatesItsResetOnce`)

The [first-run window](first-run-window.md) also reads these lines: it shows the first one that
starts `resets in`, so rewording that prefix changes it too. (`OnboardingView`: `liveLine`)

## Header facts

One label-and-value row under the model warnings: `Quota burn`. It belongs to the interval it
was measured on. (`headerFacts`, `HeaderFact`) The header says nothing about where usage came
from: the Elsewhere estimate is the `Elsewhere` row of the
[usage breakdown](usage-breakdown.md#the-elsewhere-row).

**On a monthly hero** the fact is the meter's own, in its units
([credits](credits-and-monthly-limits.md#header-facts-on-a-monthly-hero)). **Otherwise it is the
primary window's, whoever the hero is**, and needs a primary used percent; without one it does
not show.

- **It names its interval when it is not the hero's:** `Quota burn · 5-hour`. A five-hour figure
  must never read as a weekly one. With no named width the label says `Quota burn · Window`. (tests
  `DisplayFormatterOtherLimitsTests.testHeaderFactsAreLabelledWithThePrimaryIntervalUnderABlockingWeeklyHero`,
  `testHeaderFactsUnderThePrimaryHeroUseTheSpecLabels`)
- **Hidden, unknown and shown are three different things.** A fact that does not apply is hidden;
  a dash there would read as a failed fetch. A fact that applies but is not known reads `—`.

**`Quota burn`** shows only on a fresh reading with a burn rate that passes the display gate:

| Window | The rate shows when |
|---|---|
| Under a day | At least 10 minutes of span **and** at least 2 percentage points observed |
| A day or wider | At least 30 minutes **and** at least 3 points |
| Any | A measured zero, which has already passed the engine's flat-span proof |

The gate is stricter than the engine's: the provider sends whole percents, and a rate from one
tick is arithmetic, not a figure to show. State and runway still use the faster engine rate.
Otherwise the row is hidden, never dashed. (`burnHasDisplayEvidence`; tests
`DisplayFormatterBurnTierTests.testSingleQuantizedTickDoesNotRenderAsAnHourlyRate`,
`testUnmeasuredRateDoesNotRender`)

- **Value:** `[tier] · [rate]`, for example `Low · 0.4% / min`. On a window a day or wider the rate
  is per hour (`% / hr`). A positive rate that rounds to 0.0 reads `<0.1% / min` (`<0.1% / hr` a day or wider); a measured zero
  reads `No measurable burn`. (tests `testWeeklyFactRendersPerHourAndFiveHourDoesNot`,
  `testZeroAndSubPrecisionPositiveHaveDistinctReadableCopy`, `testTheUnitBoundaryIsOneDay`)
- **Tier words** are banded against the window's even pace (100 % ÷ window minutes, the rate that
  spends the window exactly at its reset): `Very low` below 0.3×, `Low` below 3×, `Mid` below 9×,
  `High` from 9×. The dot is grey, green, amber, red. Banding by pace keeps a weekly from being
  judged by five-hour bands. The internal tier key (`none`, `low`, `mid`, `high`) also feeds the
  "since you last looked" line. (`burnTier`, `burnTierThresholds`; tests
  `testFiveHourTiersAreUnchanged`, `testWeeklyBands`)

**On the Codex low-allowance shape the fact is hidden:** no rate can be stated there
([state](state.md#what-is-not-inferred-from-incomplete-evidence)). (tests
`testUnknownBurnIsUnknownAndLowAllowanceIsInapplicable`, `testStaleFactsAreUnknownNotStale`,
`DisplayFormatterLowAllowanceTests.testBurnFactIsNotRenderedOnTheShape`)

## The long-limit strip

One line under verdict line 2: a dot and a sentence on its tier's tinted wash. **Since
2026-12-08 it is the monthly's alone**: a weekly that owns the bar's warning leads the popover and
its verdict says it, and under a five-hour hero an amber or red weekly is a coloured
`OTHER LIMITS` row. (`longLimitStrip`, `LongLimitStripView`; tests
`WeeklyLeadTests.testAFiveHourRedKeepsTheFiveHourOverARedWeekly`,
`LongLimitSurfaceAgreementTests.testTheHighlightedRowDropsItsTierSuffix`)

It shows only when all of these hold:

- the reading is fresh (a tier from frozen data would be a confident claim);
- there is no hard block (the blocking limit has the hero);
- the monthly is **the ranked warning** (`DisplayDecision.rankedWarning`: the head of the ranking, ahead of pace
  or nearly spent) — a weekly or seven-day primary ranked first takes no strip under it;
- that limit is not already the hero.

**Never two.** There is one monthly. An elevated weekly beside it keeps its tier word in its
`OTHER LIMITS` row, or leads the popover — and while a weekly leads there is **no strip**: an
amber monthly beside it keeps its tier word in its row. A red monthly that outranks an amber
weekly keeps its strip under the five-hour hero. (tests
`LongLimitSurfaceAgreementTests.testASecondElevatedLimitKeepsItsSuffix`,
`WeeklyLeadTests.testASecondWarningLimitIsARowUnderALeadingWeeklyAndTheMonthlyStripStays`)

| Tier | Colour | Text |
|---|---|---|
| Ahead of pace | Amber | `Monthly spend won't last the month at this rate — €19.00 left for 18 days, resets Oct 9` |
| Nearly spent | Red | `Monthly spend nearly reached — €3.90 left for 10 days, resets Oct 9` |

`for [N days]` drops below 48 hours. A monthly meter states money and may end on its forecast
date ([credits](credits-and-monthly-limits.md#dots-the-menu-bar-and-the-strip)). The amber lead
says the consequence, not the comparison: "ahead of pace" read as good news. Nothing pulses, and
no height is reserved when it is absent. (tests
`DisplayFormatterOtherLimitsTests.testNearlySpentWeeklyLeadsThePopoverAndKeepsTheFiveHourAsARow`,
`DisplayFormatterV46Tests.testCodexWeeklyAheadOfPaceLeadsThePopover`,
`LongLimitSurfaceAgreementTests.testEveryReminderHasAStripBehindIt`,
`testNoSurfaceSaysAheadOfPace`)

## Model warnings

A model allowance near or at its end is computed as a scoped warning (`modelLimitWarnings`,
`ModelLimitWarning`). Since item 14 the popover draws it **once**, as the model's own row in the
overview — tinted amber at its warning line, red when used up, with `Running low · only this
model` / `Used up · only this model` beside its reset — and no longer as a separate box under the
hero. The warning value stays on `HeaderSection.modelWarnings` for the explanation snapshot. It
never replaces the account summary.

- **When:** a model window at 85 % used or more (amber), or 100 % (red), on a fresh reading. Stale,
  unknown and not-started windows never warn. The 85 % line is
  [state](state.md#thresholds)'s `modelWindowWarnLinePct`; model windows are not tiered like a
  weekly.
- **Text:** `⚠ [model] [period] · [N]% left` (`⚠ [model] weekly · 12% left`; no period when the
  width is unknown), then `Only this model’s allowance · resets [clock or date]`, or
  `reset unknown`.
- **Order:** red first, then the higher used percent, then a stable id.
- A model limit never implies the account is blocked, and no copy promises another model has
  room.

(tests `AccountLimitSelectionTests.testModelOnlyWarningNamesTheModelAndKeepsTheAccountHero`,
`testModelWarningTieBreaksOnUsedThenStableID`, `testSparkWeeklyCriticalVersusSparkFiveHourCritical`;
`DisplayFormatterOtherLimitsTests.testModelWarningStaysBelowTheAccountHeaderAndInOtherLimits`,
`testUnknownAccountHeaderCanCarryAFreshModelWarningButNotAStaleOne`,
`testPrimaryWarningKeepsItsForecastBesideAModelWarning`)

## OTHER LIMITS

Every limit that is not the hero, exactly once. Account limits first (primary, weekly, monthly),
then one group per model. The value is **suppressed when empty**, never drawn empty. Since item 14
these rows are drawn inside the overview, under the verdict (`OverviewLimitsView`), not as a
titled section, and the overview's source is stated once in its `Forecast details` /
`Reading details` disclosure. (`otherLimitsSection`; test
`testOtherLimitsIsSuppressedWhenEmpty`)

**A row** has a name, a reset, a dot and a value, then optional muted lines:

| Part | Rule |
|---|---|
| Name | A window says `quota`: `5-hour quota` (or the window name from its width), `Weekly quota`; a monthly meter keeps `Monthly spend limit` / `Monthly usage limit`. A model row names model and window: `Fable weekly quota`, or under a model heading `5-hour quota`, `Weekly quota` (item 14) |
| Value | Percent left with the word: `92% left`; `—` when unknown, never `100%`. A stale weekly or model row adds the time it was read: `9% left · at 9:15 pm` |
| Tier word | ` · on pace`, ` · runs out early`, ` · nearly spent` / ` · nearly reached`, ` · spent` / ` · reached` on a weekly or monthly with a fresh assessment. The row the strip names drops it: the strip already says it |
| Reset | `· resets [clock]` below a day, `· resets [date]` for a day or wider and for the monthly; the weekly adds `· day [n] of [days]` (`· day 4 of 7`); `not started` on a not-started window, the Codex weekly included; `reset unknown`, also for a restored not-started Codex weekly before the first poll (its width is not stored). A reset card (E-03 primary, E-14 weekly, E-17 monthly: each calls the date or time exact) opens only beside a row that shows a date or time, never beside `not started` or `reset unknown`. Full date and time on hover and for VoiceOver |
| Dot | The weekly and monthly take their tier's colour when fresh and assessed ([display semantics](display-semantics.md#colours)); an unassessed weekly (no reset, or not started) falls back to the threshold dot and an unassessed monthly to its forecast dot. A **stale weekly** is grey (a confirmed weekly block stays red). The **five-hour** row takes its own assessment (`fiveHourCue`, `FiveHourAssessment`), the one the weekly notice's "fine" reads: runs out before its reset → amber at least (red past the threshold); the reset comes first on measured evidence → green, even at 88 % used with thirty minutes to go; unknown (no burn measured yet) → neutral grey, whatever its utilisation — neither "has room" nor "runs out" is known. Model windows are quiet while healthy, amber from 85 % used (`modelWindowWarnLinePct`) and red at 100 % (item 14; they took the 60 / 85 threshold dot before), grey when stale. No dot when the value is unknown |
| Monthly lines | `[used] of [limit]` and the meta line ([credits](credits-and-monthly-limits.md#the-hero-and-its-lines)) |

- **Blocked by another limit:** in a fresh hard block that has a [block episode](state.md#blocks-are-episodes)
  (a block with no episode marks nothing), every other row ends
  ` · blocked by the weekly` (or `5-hour`, `monthly spend`, `monthly usage`), drops its tier word
  and dot, and is drawn in tertiary ink. Model rows are marked the same way. **While usage
  credits pay** (item 14) the spent limit stops only the included quota: an account row reads
  `Included usage resumes at the weekly reset` instead of `blocked`, and model rows are not
  marked at all. A green dot beside
  quota that cannot be spent is a lie about headroom. Withheld while stale, except under a
  confirmed **weekly** block, which survives staleness and keeps the five-hour row muted and
  marked. The row's hover figures are dated from the reading (`· at 9:15 pm`). (tests
  `LongLimitSurfaceAgreementTests.testABlockGreysTheOtherLimitsAndDropsTheirDots`,
  `testAStaleBlockKeepsTheBlockAndWithholdsTheTierWords`,
  `WeeklyLeadTests.testAStaleWeeklyBlockKeepsTheFiveHourRowBlocked`)
- **Stale model balance during a known weekly block (item 14):** the block's freshness exception
  covers the account's weekly only. A model row keeps its last figure dated (`5% left · at 1:46
  am`), still marked by the block, with no tone of its own.
- **Stale weekly:** grey dot, muted ink (`OtherLimitRow.isStale`), the last figure with the time
  it was read, no tier word; its hover has the definition and the dated figures (`*9% left · 91%
  used* · at 9:15 pm`) and no present-tense line. Other rows keep today's stale treatment.
  (test `WeeklyLeadTests.testAStaleReadingIsGreyDatedAndTierless`)
- **Hover on a blocked row** carries the definition and the figures only: no live line, since
  quota another limit has made unusable supports no present-tense claim. (test
  `WeeklyLeadTests.testABlockedWeeklyLeadsAndTheFiveHourIsTheMutedBlockedRow`)
- **One assessment time.** The rows, the hero and the strip read the long limits and the
  five-hour window at the evaluation's time (`DisplayFormatter.assessmentTime`), the one the bar
  was drawn at, so a popover that ticks between polls cannot clear or raise a weekly warning
  before the bar does. Countdowns and freshness stamps keep the live clock. (test
  `WeeklyLeadTests.testThePopoverAssessesAtTheEvaluationTime`)
- **Highlighted:** the one row the strip is about sits on a faint chip, so a reader who reads the
  strip and looks down knows which row it meant. Its limit comes from the strip builder itself.
  Never in a block. (`Theme.rowHighlight`; tests `testTheStripAndTheHighlightNameOneLimit`,
  `testTheHighlightedRowDropsItsTierSuffix`, `testASecondElevatedLimitKeepsItsSuffix`)

**Model groups** are keyed by the model's display name, in first-seen order. A model with one
window is a single row named `[model] [period]` (`[model] weekly`, or `[model]` alone with no
known width). A model with two or more windows gets a heading with the name and indented rows
named by period (`5-hour`, `Weekly`, or `Window N`). Every window is its own row: a weekly-only
main allowance and a model's five-hour and weekly windows coexist, and neither implies the other.
(tests `DisplayFormatterOtherLimitsTests.testMainWeeklyAndBothSparkWindowsRemainVisible`,
`testUnanchoredModelWindowReadsNotStartedInOtherLimits`,
`testInlineResetCarriesFullTimestampAndUnknownIsExplicit`;
`DisplayFormatterTests.testModelLimitsRenderAsAVisibleGroup`)

## Plan badge and email

- **The badge is the plan's display name alone,** top right, beside the hero. No confidence or
  credits suffix: `Max · exact` read as "your plan is exactly Max", and the token was on in nearly
  every render. Neutral colour in every state
  ([display semantics](display-semantics.md#colours)). `—` when no plan is known.
  (`header`: `planBadge`; `Theme.badge`) The [first-run window](first-run-window.md) draws the
  same badge from the header.
- **Display names** (`planDisplayName`, case-insensitive): `plus` → `Plus`; `pro`, `prolite` →
  `Pro`; `max` → `Max`; `team` → `Team` for Claude and `Business` for Codex (which sends `team`
  for a Business workspace; [Codex account](codex-account.md#plan-types)); `business`, `self_serve_business_usage_based` →
  `Business`; `enterprise`, `enterprise_cbp_usage_based` → `Enterprise`; `education`, `edu`, `k12`
  → `Education`; `free`, `guest` → `Free`; `go` → `Go`. Anything else shows raw, so a new plan never
  breaks the badge. Which strings each provider sends is
  [Claude account](claude-account.md#the-plan-string) and
  [Codex account](codex-account.md#plan-types). (tests
  `DisplayFormatterTests.testPlanDisplayNameMapping`,
  `testCodexTeamPlanReadsBusinessAndClaudeTeamStaysTeam`)
- **The email** shows under the badge, small and muted, as the reading carries it; absent when
  the provider sent none. The explanation snapshot in a diagnostics bundle leaves both out.

## The quota source tag

One muted line at the foot of the header, repeated under `OTHER LIMITS`: where the numbers came
from and how old they are. (`sourceTag`, `SourceTagView`)

- **Base:** `Source: Claude account`. Codex names its transport today (`Source: wham/usage`,
  `Source: app-server RPC`); the ruling to say `Source: Codex account` is
  [display semantics Decided 2](display-semantics.md#decided).
- **Fresh:** `· exact · 12s ago`, the age turning amber after two base poll intervals. **Stale:**
  `· as of 9:47 pm`. The grammar and thresholds are
  [display semantics](display-semantics.md#fresh-and-stale)'s. (tests
  `DisplayFormatterTests.testCodexSourceTagsFollowSnapshotSource`,
  `testStaleRenderKeepsContentWithAsOfTag`)

## Rejected alternatives

- **A hot weekly taking the header whenever it is hot.** The weekly leads only while it owns the
  menu-bar warning (2026-12-08), so the bar and the popover open on the same limit; an urgent
  five-hour runway or a five-hour red keeps the five-hour on top.
- **A model allowance as the hero.** It read as the whole account at risk while every other model
  had room. Replaced by the scoped warning.
- **`Tight — N% of the weekly left`** as a verdict row. Retired; a weekly that leads has its own
  verdict about the week.
- **A green five-hour hero under a red weekly strip.** It was the rule from 2026-09 to 2026-12-08
  ("never paint the hero in a long-limit rank's colour"). It is superseded, not reversed: the
  hero's colour still describes the hero limit only, and the weekly now leads in its own colour
  when it owns the warning.
- **Two strips at once.** The reader would have to work out which limit stops them first.
- **A placeholder verdict** (`Measuring…`, `Nothing burning`) on the low-allowance shape or a
  not-started window. Removed instead.
- **A confidence or credits suffix on the plan badge,** and colouring the badge by credits or
  staleness. Credits went to the credits card; staleness to the source tag.
- **A collapsed `+ N model limits` disclosure.** Model windows are visible by default.

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| Windowed spend control loses its date | With a monthly meter and a populated window (a Codex workspace seat), a spend-control block puts the meter in the hero but line 1 is the bare `Spend limit reached` with line 2 `—`, also on a credits meter. The branch meant to give a monthly hero the monthly family sits below the spend-control row and no current path reaches it | Check `selection.hero?.id == .monthly` before the spend-control row, so a monthly hero always takes the monthly family's reached row (`Spend limit reached — resets [date]` on money, `Monthly limit reached — resets [date]` on credits); keep `Spend limit reached` / `—` for a spend-control block with no meter; add a test |
| `Nothing burning` on a positive burn | Row 12 is the fall-through: any burn rate that reaches it reads `Nothing burning` / `no burn`. A positive burn on a window whose reset cannot be read (no reset, so no row 10) lands there and claims a measured zero | Take row 12 only for a burn at or below the engine's near-zero line (no runway); give a positive burn with no reset its own row or `Measuring…`; add a test |
| Hero ink ignores the display repaints | The number and meter take `dot(for: state)`. On a fresh monthly layout the tab dot follows the monthly forecast but the hero is neutral blue; on the Codex low-allowance shape the tab dot is repainted from the used percent but the hero keeps the state colour. No test covers either (the agreement fixtures exclude repainted dots) | Decide whether the hero follows the repaint; then make `heroCue` read the same repaint helpers and extend `testTheHeroInkFollowsTheLimitInTheHeaderNotTheAccount` to those fixtures |
| `PlanBadgeKind` draws nothing | `badgeKind` (`exact`, `credit`, `stale`) is still computed, but `Theme.badge` returns one neutral style for all three. `testStalePlanBadgeTextMatchesFreshOnlyStylingDiffers` and `testPlanBadgeNoCreditSuffixWhileOnCredits` still assert a "visual tell". The `Theme.badge` comment says the kind rides the diagnostics bundle; nothing in diagnostics reads it | Delete `PlanBadgeKind` and its assertions, or record why it stays; fix the comment |
| Window names fixed to five hours and a week | The weekly lead's verdict says `week` and the stale caption `Last known 5-hour quota` on a primary with no width, whatever the reported widths; `OTHER LIMITS` names the secondary `Weekly` | With [quota readings Decided 2](quota-readings.md#decided): name each from its width |
| Unreachable branches | `HeroReason.promoted` is never assigned; the `secondaryDefault` fallback cannot be reached (the primary slot exists whenever no meter does); `limitCaption`'s `Monthly quota left` needs a percent-unit monthly, which `MonthlyLimit` cannot carry; the model-hero caption and card branches are dead since a model never leads | Remove them with the next change to `selectLimit` or `header`, or keep each with a comment saying it is a guard |
| Stale comments | Comments still describe the retired behaviour: `LimitStatusReason` and the file header of `DisplayFormatter+LimitSelection` name Weekly-elevated and promotion; `HeaderSection.limit`, `limitCaption`, `progress` (overflow past 1.0), `heroDetails` (`used` pair) and `badgeKind` (green or blue pills); `header`'s "adds the promotions"; `HeaderFact.label` says `5-hour burn` (code: `Quota burn · 5-hour`); `exhaustionRunwayMinutes` mentions a promoted hero | Fix with the next change to each file |
| Claude model-warning fixture | `testClaudeScopedLimitWarnsWithoutAnInventedPeriod` builds a scoped limit with no width; the Claude adapter sends seven days, so the live headline reads `⚠ [model] weekly · [N]% left` | Add a fixture with the adapter's width |
| Older records disagree | They say a hot weekly takes the hero, that the source footer reads `Quota: Claude account`, that the tab shows a percentage, that the badge is blue on credits and grey when stale, that the accruing row shows `+$[rate]/hr`, and that stale condition rows carry `· as of [t]` on line 2 | Code wins; nothing to change in code |

Other gaps that touch this page live on their owners' pages: the `OTHER LIMITS` rows never say
"left", stale rows keep their colour, and the dead `quotaRows` builder
([display semantics](display-semantics.md#known-gaps)).

## Code and tests

| Area | Code |
|---|---|
| Selection types | `Packages/KvotarUI/Sources/KvotarUI/Model/AccountLimitSelection.swift` |
| Selection, caption, detail lines, header facts, strip, model warnings, `OTHER LIMITS` | `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+LimitSelection.swift` |
| `header`, `headerVerdict`, `overQuotaVerdict`, `verdictRemovedAsNotStarted`, `longLimitScopesPrimary`, `exhaustionRunwayMinutes`, `burnTier`, `planDisplayName`, `sourceTag`; the assembly in `claude()` / `codex()` | `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter.swift` (a mixed file: the monthly family and the credits code beside them are [credits](credits-and-monthly-limits.md)'s) |
| `HeaderSection`, `HeaderVerdict`, `VerdictFamily`, `DetailLine`, `SourceTag`, `PlanBadgeKind` | `Packages/KvotarUI/Sources/KvotarUI/Model/PopoverDisplay.swift` |
| Views | `Packages/KvotarUI/Sources/KvotarUI/Views/Sections/HeaderSectionView.swift` (its peek, pin and `VerdictAnatomyView` are [explanations](explanations.md)'s), `Views/Sections/OtherLimitsSectionView.swift`, `PlanBadgeView` and `SourceTagView` in `Views/Components.swift` |

Tests, in `Packages/KvotarUI/Tests/KvotarUITests/`: `AccountLimitSelectionTests`,
`DisplayFormatterOtherLimitsTests`, `DisplayFormatterNotStartedTests`,
`DisplayFormatterLowAllowanceTests`, `DisplayFormatterWindowGrainTests`,
`DisplayFormatterBurnTierTests`, `LongLimitSurfaceAgreementTests`,
`MenuBarExhaustionAgreementTests`, and the header parts of `DisplayFormatterTests` and
`DisplayFormatterV46Tests`. `DisplayFormatterScopedLimitsTests` pins the dead `quotaRows` builder,
not anything drawn today.
