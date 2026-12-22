---
summary: The menu-bar item — the three display modes and their stored setting, the three styles (Text, Pace Bars, Pace Rings) and their stored setting, the per-tool string and its shapes (steady, steady weekly slot, reminder, held), the under-60-minute runway slot, the steady weekly slot and its onset pulse, how the money glyph is drawn, the columns, the reserved width and the motion, and the amber reminder's schedule, episode and acknowledgement.
read_when: Changing what the status item shows or how — MenuBarDisplayMode, MenuBarStyle, MenuBarGauge, MenuBarGaugeView, DisplayFormatter.menuBarGauge, ToolMenuBarDisplay, MenuBarRender, LongLimitReading, MenuBarWidth, MenuBarReminder, ReminderEpisode, MenuBarItemView; MenuBarSlotTone; DisplayFormatter.loadingMenuBar, toolMenuBar, staleMenuBar, menuBarRender, longLimitReading, longLimitBlockShape, weeklyOwnerShape, menuBarSlot, steadyWeeklySlot; Fmt.moneyGlyphSymbol or Fmt.compactReset; AppViewModel's reminder schedule (setMenuBarDisplayMode, syncReminderEpisodes, seedReminderEpisode, reminderEpisodesSeeded, acknowledgeReminders, the reminder clock, the weekly pulse); MenuBarController.render or reservedWidth; the menu_bar_display_mode or reminder_episode.<tool>.<limit> settings; migration v21_retire_menu_bar_modes.
---

# Menu bar

## Questions for owner

1. **Should the money glyph stay while the reading is stale?** Today a stale render draws no glyph
   at all, even over a hard block whose red stays, and so also after a relaunch until the first
   live poll (see Known gaps). The maintainer keeps today's behaviour for now and will decide later.
2. **A single-tool mode whose tool is not detected** draws an empty, clickable item about 8 pt
   wide while the other tool is detected. Keep it, or fall back to the detected tool's row? Left
   for a later decision (see Known gaps).
3. **Spend control in the bar** (one of the open term differences). The record says Spend control
   uses the ordinary string with a red dot. The code treats it as a block: when the block belongs
   to a monthly limit and a five-hour window is populated, the bar holds `CX ⚠mo 0% ↻9d` (or
   `⚠wk 0%` when a spent weekly resets later, since the block is the spent limit with the latest
   reset); when it belongs to the five-hour window, the ordinary string stays. Which is meant? This
   page describes the code and does not settle the term.

## Decided

The maintainer ruled on this on 2026-10-04. The code does not follow it yet; its row in *Known
gaps* below names the change.

1. **Delete the unused `Fmt.compactReset`.** It was the reset form for the reminder and has had no
   caller since the reminder lost its reset; only three `DisplayFormatterWindowGrainTests` tests
   call it. Reason: a duration form nothing renders is dead code, and the version history keeps it
   if a long limit's reset ever returns to the bar.

## About this page

This page is the specification for the menu-bar item: what it draws, in which mode, and how the
long-limit reminder runs. It replaces what was left of the private Implementation Baseline §14
(menu-bar baseline) and §14.1 (menu-bar display modes) after the shared pages took their parts,
the drawing half of the money glyph from Baseline §13.4 and UI Spec §1.6, the private UI Spec
Part 1 §1 intro, §1.0 (display modes), §1.1 (string grammar), §1.3 (time slot switching rule),
§1.4 (what the menu bar never shows), the example strings and drawing notes of §1.2, the
menu-bar rows of §5 (thresholds and tuning), and the bar parts of UI Spec Part 2 §1, §1.1 and §1.2
(Codex). Change this page in the same commit as the code it describes.

IDs such as REV-nn or STEP_nnn in code comments are private record IDs;
[REFERENCES.md](../REFERENCES.md) explains them. The rules here stand without them.

What this page does **not** own:

| Topic | Page |
|---|---|
| Percent left, the dot colours, the money glyph's colours, `…` / `––` / `—`, the stale grammar, countdown units, tabular digits | [Display semantics](display-semantics.md) |
| Which state applies, its rank, the long-limit tiers, hard blocks, the block episode | [State](state.md) |
| Runway minutes and the pace clock behind the exhaustion decision | [Forecast](forecast.md#runway) |
| What the money states mean, when the glyph arms, its two-poll hold, the monthly `◔~Nd` / `↻Nd` slot rule | [Credits and monthly limits](credits-and-monthly-limits.md#the-money-glyph) |
| The **Menu bar display** submenu, its labels and checkmark | [Menu actions](menu-actions.md#item-details) |
| Left and right clicks, the hidden-item detection, the open hook, the app window | [App lifecycle](app-lifecycle.md) |
| The status-item strip on the first-run window's third screen | [First-run window](first-run-window.md#screen-3--read-it-without-clicking-onboardingmenubarscreen) |
| The settings table and the migration rules | [Storage](storage.md#the-settings-table) |
| The weekly notification ladder and the *Limit nearly spent* alert (the bar reminder is not a notification) | [notifications](notifications.md) |
| The "since you last looked" line's reading of the mode | [explanations](explanations.md) |
| The default tab a single-tool mode pins, and the long-limit strip in the popover | [popover](popover.md), [account summary](account-summary.md) |

## One item, always there

Kvotar draws **one** status item for both tools, with variable length.
(`App/MenuBarController.swift`: `init`, `NSStatusItem.variableLength`)

- **Kvotar never hides its own item.** Every mode draws something. Reason: Kvotar has no Dock icon,
  and the right-click menu that changes the mode lives on the item, so a mode that removed it had
  no way back. macOS can still hide it on a full menu bar; detecting that is
  [app lifecycle's](app-lifecycle.md#the-hidden-menu-bar-item).
- **The drawn view ignores the pointer;** every click lands on the button, whose routing is
  [app lifecycle's](app-lifecycle.md#when-the-app-window-opens-and-closes) (left) and
  [menu actions'](menu-actions.md#two-doors-one-menu) (right). (`render`: `.allowsHitTesting(false)`)
- **What the bar never shows:** a project name or path, a model name, a long limit's *used*
  percentage, local versus elsewhere attribution, a per-surface breakdown, or a money amount.
  Those live in the popover. The only money element is the glyph below.

## Display modes

Three modes. The raw value is what `settings.menu_bar_display_mode` stores.
(`Packages/KvotarUI/Sources/KvotarUI/Model/MenuBarDisplay.swift`: `MenuBarDisplayMode`;
test `MenuBarRenderTests.testModeRawValuesAreTheSettingsStrings`)

Their labels in the right-click submenu are [menu actions'](menu-actions.md#the-menu-top-to-bottom).

| Mode (raw value) | Draws |
|---|---|
| `both_stacked` (default) | One row per **detected** tool, Claude above Codex, 9 pt text and a 5 pt dot each. With one tool detected it collapses to that tool's single row |
| `claude_only` | Claude's row alone, 11 pt text and a 6 pt dot |
| `codex_only` | Codex's row alone, same metrics |

(`DisplayFormatter.menuBarRender`; `Views/MenuBarItemView.swift`: `MenuBarLayers`; tests
`testStackedRendersOneRowPerToolWithDots`, `testStackedCollapsesToTheSingleToolShape`,
`testClaudeOnlyIgnoresCodex`)

- **One default does the whole job.** An absent row, an unknown value or a retired value all read
  as `both_stacked`, and `both_stacked` with one tool detected is byte-identical to that tool's
  single-tool mode. So "both when both are detected, otherwise the one that is" needs no code and
  nothing stored. Reason: a mode derived from detection and saved at first launch would strand a
  user whose second tool appears later. (`AppDelegate`: the launch read; `MenuBarDisplayMode`'s
  type comment)
- **The single row is 11 pt,** between the 9 pt stacked rows and the system's own items. Reason:
  it keeps the dense instrument look without the stack's orphaned time slot.
- **The choice applies at once and is stored.** Picking a mode re-renders the item, clears the
  popover's remembered tab pick, writes the setting through `writeSetting` and logs
  `Menu bar display mode changed` with the mode. The mode is read once at launch, after the first
  render, so a stored single-tool mode replaces the default render within the launch.
  (`AppViewModel.setMenuBarDisplayMode`; `AppDelegate`: `onSelectMode`, the launch read)
- **Migration `v21_retire_menu_bar_modes`** rewrites a stored `adaptive`, `compact_glyph` or
  `hidden` to `both_stacked` and writes its own `settings_changes` row, because raw SQL bypasses the
  audit ([storage](storage.md#the-settings-table)). Those values also fail to decode, so a database
  read before the migration still lands on the default. Reason for the rewrite: the stored row must
  not keep naming a mode the app no longer has. (`SQLiteStore+Migrations.swift`; tests
  `SQLiteStoreTests.testV21RewritesRetiredMenuBarModes`,
  `MenuBarRenderTests.testRetiredRawValuesDoNotDecode`)
- **No tool detected:** one neutral grey Kvotar mark, 14 × 14 pt, in every mode, and no text.
  Reason: a prefix, a percent or `—` would each claim something about a tool the app has not
  found. A detected tool with no reading yet is not this case; it draws its `…` or `––` row.
  (`MenuBarRender.Content.nothingDetected`, `MenuBarLayers.undetectedMark`; tests
  `testNothingDetectedRendersTheMarkInEveryMode`, `testDetectedToolWithNoReadingIsNotNothingDetected`)
- **A single-tool mode whose tool is undetected** while the other is detected draws an empty item
  (about 8 pt of padding, still clickable), not the mark, because a tool *is* detected (Question
  2). (`MenuBarLayers`, `case 0`; tests `testCodexOnlyWithUndetectedCodexRendersNothing`,
  `testSingleToolModeWithTheOtherToolDetectedIsNotNothingDetected`)

## Styles

Issue [#41](https://github.com/vladamarkov/kvotar/issues/41). How each tool is drawn, separate
from which tools are drawn. The raw value is what `settings.menu_bar_style` stores; an absent or
unknown value reads as `classic`. The choice applies at once, is stored like the mode, and is read
at launch after the first render. (`MenuBarStyle`; `AppViewModel.setMenuBarStyle`; `AppDelegate`:
`onSelectStyle`, the launch read)

| Style (raw value) | Label | Draws, per tool |
|---|---|---|
| `classic` (default) | Text | The per-tool string below |
| `pace_bars` | Pace Bars | `CL` / `CX`, a bar of the quota left with a tick at the time left before that limit resets, and a word when not calm |
| `pace_rings` | Pace Rings | `CL` / `CX`, two concentric rings from twelve o'clock — the outer the quota left, the thinner inner one the time left — and a word when not calm |

The two gauge styles draw **the same reading as Text**, decided in one place from the text row
(`DisplayFormatter.menuBarGauge`, carried as `ToolMenuBarDisplay.gauge` and
`MenuBarRender.TextLine.gauge`; drawn by `Views/MenuBarGaugeView.swift`):

- **The same limit.** The five-hour window, or the weekly or monthly that owns the warning
  (`DisplayDecision.owner`): the steady weekly slot draws the weekly, a held `⚠wk` / `⚠mo` shape
  its limit, a monthly-hero layout the monthly, and a monthly that owns the warning over a
  five-hour window — the one Text names in its reminder, `⚠mo 37%` — its balance against its month
  with `mo`, never the five-hour reading and its reset. An urgent five-hour (a runway under an
  hour, At risk, Bad timing, a block) takes the gauge back exactly as it takes the slot.
- **No reminder phase.** A gauge already draws the limit that owns the warning, so the gauge
  styles skip the reminder that takes a Text row for seven seconds: no faded swap, and a weekly
  word pulses from its start. A second warning (a monthly beside the weekly that owns the slot)
  stays in the popover. The reminder episode runs on underneath, so switching back to Text shows
  what it owes at that moment (`AppViewModel.phasedRender`).
- **The same colour.** Calm is the menu bar's own ink; amber and red come from the verdict, never
  from the tick. There is no blue. `CL` / `CX` are always shown, in ordinary ink.
- **A word whenever the row is not calm**: the runway (`~11m`) when Text shows one, otherwise the
  reset. To save width, a reset two hours or more away is said to the nearest whole hour —
  `↻25h17m` is `↻25h`, `↻25h48m` is `↻26h` — while a shorter one keeps its minutes (`↻1h17m`,
  `↻48m`) and days stay days (`↻3d`); runways, limit names and currency symbols are never rounded,
  and Text and the popover keep the minutes (`DisplayFormatter.gaugeWord`). A secondary weekly
  that owns the gauge says `wk` — with its reset once red or spent, `wk ↻3d` — but a weekly-only
  plan's primary does not, because the week is already its main window. A monthly says `mo`,
  before its runway or reset on a monthly-hero layout, `mo ~4d`, `mo ↻17d`. When a weekly warning
  starts, only the word pulses, on the slot's schedule, and never with Reduce Motion.
- **Blocked:** a faint empty track with a red outline, the tick, and the red reset word, so an empty
  gauge never looks calm.
- **Paying with credits** (item 14): an ordinary track and tick, and the currency symbol with the
  reset in the charging colour, `€ ↻38h`. It must not look blocked: the user can still work. Taking
  the replacement back between polls restores the quota gauge (`ChargingUnderlay.gauge`). Credits
  armed, or a held glyph: the money glyph after the word, in its own colour. When paying stops, the
  block shows at once.
- **No window** (a known fact): a solid outline in the menu bar's ink with `—`. **No reading:** a
  dashed grey outline with `––`; **loading** the same with `…`. Which frame is the row's reading
  kind (`MenuBarReadingKind`), the same one Text draws, never its string. **Window not started:**
  full, no tick. **A withdrawn not-started claim** (D-26) is no reading, as in Text: the dashed
  grey outline with `––`, because the window is not known to be missing
  (`toolMenuBar(windowWithdrawn:)`). **Balance known, reset unreadable:** its fill, no tick.
- **A warning on a row with no number** (Codex on several surfaces with no window, a spend control
  with no window, no monthly and no reset, a withdrawn reading under an amber weekly): the row's
  own placeholder frame and mark, both drawn in the tier colour, with no fill, no tick and no slot
  — never the calm frame. The faint blocked track stays for a block with a number.
  (`MenuBarGauge.outlineInk`, `wordInk`; tests `MenuBarInkTests`)
- **Stale:** grey, at the level stale Text shows (the session, not the weekly), with no tick. A
  monthly keeps its calendar reset as a grey word; a session that has ended draws no fill (the
  dashed outline). A confirmed block stays red, with its name and no countdown.
- **Sizes:** bars 38 × 5 pt with two tools, 44 × 6 pt with one, the fill true to length, and a
  1.5 pt tick (2 pt with one tool) with a thin edge cut out of the bar so it reads on any menu bar.
  Rings 18 pt with flat ends, the outer 2.5 pt wide and the inner 1.5 pt.
- **VoiceOver** reads each tool's text-row label.

(Tests `MenuBarGaugeTests`, `MenuBarInkTests`)

## The per-tool string

```text
[dot] [prefix] [percent] [time slot] [money glyph]
```

The prefix is `CL` or `CX` (`Tool.menuBarPrefix`). The percent is percent left and the dot is the
state's colour, both by [display semantics](display-semantics.md#by-surface). The dot and the
glyph are drawn as separate elements; the text between them is `ToolMenuBarDisplay.fullString`.
(`DisplayFormatter.toolMenuBar`, `staleMenuBar`, `loadingMenuBar`)

**The dot.** Colour in the menu bar is for amber and red only. A healthy dot is drawn in the menu
bar's own ink, like `CL` / `CX` (5 pt stacked, 6 pt in one row); so is the no-window dot. Grey, a
cached or missing reading, is a 1 pt hollow ring of the same size with an open centre, so it
cannot be read as a calm dot. The popover keeps green ([display
semantics](display-semantics.md#colours)). (`Theme.menuBarStatus`, `MenuBarDot`; tests
`MenuBarInkTests`)

**Placeholders.** Each empty state has one mark that means one thing, in every style, and no
placeholder has a time slot. The row's reading kind (`MenuBarReadingKind`, carried on
`ToolMenuBarDisplay.kind` and `MenuBarRender.TextLine.kind`) is decided once by the formatter;
the Text mark, the gauge frame and the spoken label all derive from it. No placeholder draws the
healthy dot. When the state carries amber or red (Codex on several surfaces, a spend control, a
limit nearly spent), the row keeps that dot with its placeholder mark.
(`DisplayFormatter.placeholderMenuBar`, `placeholderGauge`)

| Shape | When | Example |
|---|---|---|
| Loading | Detected, first poll not back | `CL …`, the grey ring |
| No reading | Idle or fallback; a not-started reading withdrawn (newer local activity, or a cached reading under a refused poll or an expired sign-in); a stale reading whose window ended with nothing else usable | `CL ––`, the grey ring |
| No window | The provider says no window is open (a live null window) | `CX —`, the dot in ink |
| Steady | Every other live reading | `CL 38% ↻1h52m`, `CX 71% ◔~31m` |
| Steady weekly slot | The secondary weekly is ahead of its pace; see [The steady weekly slot](#the-steady-weekly-slot) | `CL 71% wk30%` |
| Monthly layout | A monthly limit owns the hero ([credits](credits-and-monthly-limits.md#dots-the-menu-bar-and-the-strip)) | `CX 52% ↻17d` |
| Held block | Over quota or Spend control, and the block belongs to a weekly or monthly limit | `CL ⚠wk 0% ↻3d` |
| Held *Limit nearly spent* | The state is Limit nearly spent | `CX ⚠wk 8% ↻2d` |
| Reminder (a phase, not a steady shape) | The monthly is ahead of its pace; see [The reminder](#the-amber-reminder) | `CL ⚠mo 37%` |

What each placeholder means is [display semantics'](display-semantics.md#unknown-missing-and-stale).

### The time slot

`menuBarSlot` picks one slot:

1. `◔~[n]m` when the exhaustion decision the popover verdict also reads
   (`exhaustionRunwayMinutes`) returns a runway **under 60 minutes**. The decision and its runway
   are [forecast's](forecast.md#runway); the 60-minute cut is this page's. Reason: the slot is for
   what deserves a glance now, and an hour's warning reads as a reset countdown anyway.
2. Otherwise the [steady weekly slot](#the-steady-weekly-slot), `wk[left]%`, while the secondary
   weekly is ahead of its pace.
3. Otherwise `↻[countdown]` to the five-hour reset, in
   [display semantics'](display-semantics.md#time-and-reset-wording) units.
4. No slot when none is known.

- **The runway's text takes its dot's colour** (maintainer ruling 2026-12-08): `◔~20m` red under
  At risk, `◔~39m` amber under an amber state. The prefix and the percentage keep the ordinary
  ink. (`MenuBarSlotTone.runway`; `MenuBarItemView.slotInk`; tests
  `WeeklySlotTests.testAnUrgentRunwayTakesTheSlotAndTheWeeklyReturns`,
  `WeeklyLeadTests.testAnUrgentRunwayKeepsTheFiveHourOverAnAmberWeekly`)
- **The bar and the verdict read one decision,** so a `◔` in the bar always has the verdict's
  exhaustion row behind it. Local token silence does not withdraw it: the quota is account-wide,
  and other surfaces spend it unseen. (Tests `MenuBarExhaustionAgreementTests.testMenuBarRunwayImpliesExhaustionVerdict`,
  `testEstimateSurvivesGoingIdleAndIsWithdrawnByTheForecast`,
  `testLongRunwayKeepsTheResetSlotUnderAnExhaustionVerdict`)
- **The long-limit ranks never show a runway.** The decision returns nothing for them, so an amber
  long limit keeps its slot. (`testLongLimitRankLeavesTheBarOnThePrimaryPercentWithNoRunway`)
- **The popover follows the bar.** The limit that owns the bar's warning leads the popover: the
  `wk30%` slot and the held `⚠wk` shapes put the weekly in the hero, an urgent runway keeps the
  five-hour there ([account summary](account-summary.md#which-limit-is-the-hero)). The exhaustion
  decision returns nothing while the weekly leads, so a `◔` never sits beside a weekly hero.
- **The monthly layout** uses its own day slots, whose rule is
  [credits'](credits-and-monthly-limits.md#dots-the-menu-bar-and-the-strip). It is drawn in the
  same slot.

### The steady weekly slot

The maintainer ruled on 2026-12-08: while the **secondary weekly** is ahead of its pace (the amber
tier, by the unchanged rule in [state](state.md#long-limits-as-states)) and owns the warning — the
head of the one ranking (`DisplayDecision.owner`), so a monthly pool ahead of its month
with a nearer reset takes precedence — the row keeps its five-hour
percentage and puts what is left of the weekly in the slot: `CL 71% wk30%`. It holds there for as
long as the weekly is amber, and the countdown returns when the warning clears. Reason: the
seven-second reminder could pass unseen, and a reader glancing at the bar should see which limit
is ahead of its week without waiting for a cycle.
(`DisplayFormatter.steadyWeeklySlot`, `menuBarSlot`; tests
`WeeklySlotTests.testThirtyLeftShowsTheWeeklyWithFourDaysToGoAndTheCountdownWithTwo`)

- **Both tools.** Claude's weekly and a Codex weekly under a five-hour window. A Codex
  weekly-only plan's weekly is its primary window and keeps the ordinary string.
  (`testACodexWeeklyOnlyPrimaryIsUntouched`, `DisplayFormatterV46Tests.testLimitAheadOfPaceTakesTheSlotOnCodex`)
- **What takes the slot back:** an urgent runway (`◔~20m`), and a five-hour red — At risk, Bad
  timing, a five-hour block — whose countdown is the number that matters. A five-hour amber does
  not: the dot changes and the weekly stays. A red weekly and a weekly block hold their own shapes
  ([below](#the-held-shapes)). (`testAnUrgentRunwayTakesTheSlotAndTheWeeklyReturns`,
  `testAFiveHourRedKeepsItsOwnSlot`, `testAFiveHourAmberStillShowsTheWeeklySlot`,
  `testANonUrgentFiveHourKeepsTheWeeklySlot`)
- **Colour:** the slot's text alone is amber; the prefix and the percentage keep the ordinary ink.
  The popover leads with the weekly while the slot shows.
- **Onset pulse:** the slot's text — never the dot or the percentage — dims to the reminder's
  0.55 floor and back on its 1.6 s cycle, six times (about ten seconds), when a weekly episode
  begins. The end is absolute, the episode's `enteredAt` plus the pulse, so a poll, a popover open
  or a runway that takes and returns the slot cannot restart it. It plays only for an episode
  **known to be new**: opened by a live reading in this run, after this account's stored episodes
  were read (`AppViewModel.reminderEpisodesSeeded`, called after the launch read and after each
  account switch's read). So a relaunch does not replay it, and neither does a switch to an
  account whose stored episode is the same week. Opening the popover stops a running pulse and
  leaves the slot. Reduce Motion drops the pulse. (`MenuBarReminder.weeklyPulseOpacity`,
  `weeklyPulseSeconds`; `AppViewModel.weeklyPulseUntil`; `WeeklyPulseSchedule`; tests
  `testANewEpisodeAfterTheReadPulsesToAnAbsoluteEnd`, `testAPollBeforeTheReadWaitsForIt`,
  `testARelaunchWithinTenSecondsDoesNotPulse`, `testALookStopsThePulseAndLeavesTheSlot`,
  `testAnAccountSwitchWithAMatchingResetDoesNotPulse`, `testReduceMotionDropsThePulse`)
- **It reminds about nothing.** The secondary weekly no longer schedules reminders; its episode is
  still kept, because it times the pulse and holds the acknowledgement. Arriving at the slot lands
  at once, like the other steady shapes that remind about nothing.
- **Spoken** as "weekly limit": `CL 71% wk30%` reads "Claude 71% weekly limit 30%".
  (`testTheLabelSaysWeekly`)

### The held shapes

The limit that stopped you, or is about to, **takes the bar and holds there**: no reminder, no
pulse, no cycle. (`DisplayFormatter.longLimitBlockShape`; tests
`MenuBarRenderTests.testAmberRemindsAndRedHoldsInTheSpecGrammar`,
`LongLimitSurfaceAgreementTests.testABlockingLongLimitTakesTheBarAndHolds`,
`AppViewModelReminderScheduleTests.testABlockHoldsAtEveryInstant`, `testRedHoldsAtEveryInstant`)

- **Block:** in Over quota or Spend control whose [block episode](state.md#blocks-are-episodes)
  is a weekly or monthly limit, the string is `⚠wk 0%` or `⚠mo 0%` plus **that limit's own** reset
  countdown. Where the **weekly** owns the warning — a weekly block, or a red weekly that leads
  the ranking — its shape is decided before anything looks at the five-hour window or the monthly
  layout, so it holds with no five-hour percent (Claude's ordinary reading after five idle hours)
  and beside a monthly pool; a monthly block or a red monthly keeps the monthly layout's string.
  (`DisplayFormatter.weeklyOwnerShape`; tests
  `WeeklySlotTests.testAWeeklyBlockHoldsWithOrWithoutAFiveHourWindow`,
  `testARedWeeklyHoldsWithNoFiveHourWindowAndBesideAMonthlyPool`,
  `testAWeeklyBlockHoldsAcrossTheFiveHourExpiryBesideAMonthlyPool`) The percent is a fixed `0%`, never read back from a reading that may be degraded or
  restored. A five-hour block keeps the ordinary string (`CL 0% ↻48m`). Reason: during a weekly
  block the five-hour percent and reset are irrelevant or misleading; the reset that ends the block
  is the weekly's.
- **Limit nearly spent:** the same shape with what is left of the worst long limit, and its own
  reset. Reason: in red, the long limit is what will stop you this week, so it stands in the bar
  rather than in a seven-second reminder that may never be seen. For the secondary weekly, red
  needs 10 % or less left **and** a pace that runs out before the reset ([state](state.md#long-limits-as-states)):
  9 % left with four days to go holds `⚠wk 9% ↻4d`; 9 % left with three hours to go is calm and
  shows the countdown. (`testNineLeftIsRedWithFourDaysToGoAndCalmWithThreeHours`)
- **Red text for the weekly's held shapes alone** (maintainer ruling 2026-12-08): `⚠wk 9%` and
  `⚠wk 0%` are drawn in red, so the colour of the words means "this week is nearly or wholly
  gone". The monthly's `⚠mo` keeps ordinary ink, and so does every other percentage.
  (`MenuBarPercentTone`; `MenuBarItemView` columns; test
  `WeeklyLeadTests.testRedInkIsTheHeldWeeklysAlone`)
- **One owner for the held shapes, and for the reminder cycle.** `⚠wk` and `⚠mo` hold for the
  limit the reading's one decision names (`DisplayDecision.owner`, which the popover reads too) —
  the head of Core's one ranking (`rankedLongLimit`), which includes a weekly-only plan's
  seven-day primary — and only for a real red tier, never a held state alone. When that primary
  is the red owner, no other limit takes the bar: a red monthly with a later reset stays a row in
  the popover, and the reminder cycle never puts its `⚠mo` in the week's place
  (`DisplayDecision.monthlyMayRemind`: only an amber owner — the agreed monthly reminder beside
  the `wk30%` slot, or the monthly's own — lets the monthly remind;
  `testTheWinningWeekStaysInThePublishedMenuThroughTheReminderPhase`). (`WeeklyLeadTests.testABarAndPopoverNameOneRedLimitWhicheverResetIsNearer`,
  `testAMonthlyRolloverHoldClaimsNoWeeklyWarning`)
- **A weekly-only plan keeps its ordinary string**: its weekly is the primary window and already
  the main number, so red reads `CX 9% ↻4d` in ordinary ink with a red dot, never `⚠wk`; amber
  reads `CX 15% ↻39h00m` with an amber dot. The dot follows the one weekly rule
  ([state](state.md#long-limits-as-states)). (test
  `WeeklyLeadTests.testAWeeklyOnlyPlanKeepsItsOrdinaryStringAndInk`)
- `wk` names every non-monthly long limit, whatever its reported width; `mo` names the monthly.
  (`longLimitMenuBarScope`)
- **A five-hour red speaks first.** At risk and Bad timing outrank both long-limit ranks
  ([state](state.md#the-states)), so the bar shows the five-hour string, and the long limit returns
  when they calm. (`testATightFiveHourOutranksRedAndTheWeeklyReturns`)
- Spend control on a monthly-layout account keeps the monthly string, because the monthly branch
  comes first. See Question 3.

### Stale and restored readings

A stale reading follows [display semantics](display-semantics.md#fresh-and-stale): the last
percent, the grey ring, no time slot; a monthly keeps its `↻Nd`. A reading whose window has ended
with nothing else usable is no reading, `CL ––`. A hard block keeps red, and a
long-limit block keeps its name without the countdown: `CL ⚠wk 0%`. A weekly block keeps it also
after the five-hour window under it has ended, and beside a monthly pool. Only a confirmed block
does: a red weekly that is not spent greys while stale like every other non-block state, so local
activity over a cached reading cannot bring red back (`testAStaleRedWeeklyGreysAndAStaleBlockHolds`).
The newer weekly stale ruling of 2026-12-08 (item 13b) is the same in the popover: the stale weekly
row is grey and dated, and only a confirmed block keeps its red
([account summary](account-summary.md#other-limits); [state Decided 1](state.md#decided)).
Reason: which limit blocked is not a countdown, and
a spent limit cannot un-spend itself.
(`DisplayFormatter.staleMenuBar`; tests `DisplayFormatterTests.testStaleMenuBarHardBlockKeepsRedDotAndPercent`,
`testStaleMenuBarHardBlockWithExpiredWindowDegrades`, `DisplayFormatterMonthlyTests.testMonthlyStaleMenuBarE10`)

- **A block expires with its window.** Once a window of a cached reading has passed its reset, the
  row is classified again from the windows still in force, by Core's stale classification, never
  from the retained state: a monthly balance that survives an expired spent primary is grey with
  its percent and `↻Nd`; a spent weekly that outlives the primary stays red and held; nothing usable
  left is `––`. The `↻Nd` is kept only for a surviving monthly balance. The popover is not changed
  by this, so its tab dot can stay red while the bar is grey (see Known gaps).
  (`DisplayFormatter.stateInForce`; tests `MenuBarInkTests`)
- **When the row changes.** A retained row, live or cached, is derived from its retained inputs in
  one place, `AppViewModel.renderDisplay`, compared with the installed row, installed, and only then
  published (`retainedMenu`). A live row whose windows are all in force is the poll's own row, kept
  as decided. A live row with a window past its reset is redrawn from the windows still in force,
  with the poll's withdrawal kept, so a withdrawn not-started reading never comes back as `100%`. A
  cached row is redrawn from the cached inputs, with the withdrawal re-derived from the cached poll
  time, attribution and freeze reason. **Live and cached expiry differ on purpose.** A live window
  that passes its own reset before the next poll is a null window, decided once in Core
  ([quota readings](quota-readings.md)), so with nothing else in force the row is the solid
  `CL —`, "no active window", as the popover reads the same state; a cached window that ends is
  no reading, `CL ––`. A live redraw keeps the poll's own surface evidence (the surfaces with a
  token event inside the idle gap at the render's time), so an unrelated window's expiry does not
  drop Codex's amber warning about several surfaces. The row is right **at the next render of that tool**: a
  poll outcome (each one hands over today's local report, which renders the tool, also with every
  surface closed), an open, the visible tick. It can be late, never early: not at reset + 60 s, at
  reset + 61 s. A poll outcome's handover can itself be delayed, which makes the change later,
  never earlier. No timer is added. (tests `MenuBarInkTests`,
  `MenuBarCachedExpiryTests` in the app tests)
- A stale render carries no long-limit reading, so it never reminds and never ends an episode
  ([Episodes](#episodes)).
- A stale render draws **no money glyph** (Question 1).
- **State's Decided 1** (a stale *Limit nearly spent* keeps its red,
  [state](state.md#decided)) is not followed yet. Today that state goes Idle when stale, so the bar
  greys, and this holds for a pace-gated weekly red as for any other: a stale reading is not
  reassessed, and the next fresh reading is assessed with the pace rule, with no second alert for
  the same week. `staleMenuBar` handles only hard blocks today (see Known gaps).
  (`WeeklyLadderTests.testAStaleGapAndAFreshReturnSendNoSecondAlert`)

## The money glyph, drawn

When the glyph is armed or charging, and its hold, are
[credits'](credits-and-monthly-limits.md#the-money-glyph); its colours are
[display semantics'](display-semantics.md#colours). This page owns how it is drawn.
(`Views/MenuBarItemView.swift`: `MenuBarLineView`; `Views/Theme.swift`: `Theme.money`)

- **Position:** after the string, after the time slot, never in place of it. Reason: the reset is
  still when the charging stops.
- **Symbol:** the account's currency symbol, `$`, `€`, `£` or `¥`, and no others. Any other
  currency, or none reported, draws `$`. (`Fmt.moneyGlyphSymbol`; test
  `DisplayFormatterTests.testMoneyGlyphIsTheAccountsCurrencySymbol`)
- **Weight and size:** semibold, at the row's own size (9 pt, 11 pt, or the headline's).
- **Colour:** its own amber or red, independent of the text. Inside a reminder the whole row,
  glyph included, takes the account's colour.
- **Width:** measured through the real view like any other render; the glyph appearing is a state
  change, so the width may change then and only then ([Width](#width)).
- **Spoken:** "extra usage may start" (armed), "extra usage charging" (charging).
  (`TextLine.accessibilityLabel`; test `MenuBarRenderTests.testTheLabelCarriesTheMoneyGlyph`)

### Charging takes the percentage slot (item 14)

While usage credits are **confirmed paying** on the live reading (`MoneyState.charging`: credits
on, a window spent, the cap not reached), the percentage slot shows the currency symbol in the
charging colour instead of the spent quota, and the trailing glyph is not drawn a second time:
`CL € ↻38h00m`, where it read `CL ⚠wk 0% ↻38h00m €`. The time slot is unchanged. The symbol is
never wider than the percentage it replaces, so the item does not grow. Spoken, the row adds
"extra usage charging". (`DisplayFormatter.chargingMenuBar`, `MenuBarPercentTone.money`)

- **Keyed on the reading, not the held glyph.** The first reading that stops charging — a spent
  cap, credits switched off — brings the percentage back at once, while the glyph's own two-poll
  hold runs on and is drawn and spoken after the string as before.
- **Never stale, never armed.** The stale path keeps its percentage; armed credits keep the
  percentage with the amber glyph after it; a prepaid balance alone changes nothing.
  (tests `CompactPopoverTests.testTheMenuBarShowsTheCurrencyOnlyWhileCreditsPay`,
  `testThePercentageReturnsTheMomentChargingStops`, `testAStaleChargingReadingKeepsItsPercentage`)

## The amber reminder

While a tool's **monthly** limit is in the *ahead of pace* tier, its row has **two phases**: the
steady string, and for 7 seconds at a time a reminder naming the limit: `CL ⚠mo 37%` — provider,
limit, what is left. The secondary weekly no longer reminds: since 2026-12-08 it holds the
[steady weekly slot](#the-steady-weekly-slot) instead, and a monthly reminder over a weekly slot
takes the row for its 7 seconds and returns to the slot.
(`testAMonthlyReminderOverTheWeeklySlotReturnsToIt`) No reset: it is drawn as one larger line, and a
headline with four things in it stops reading at a glance; the reset is in the popover.
(`DisplayFormatter.longLimitReading`, `reminderString`; `MenuBarReminder`;
tests `MenuBarRenderTests.testOnlyTheReminderLostItsReset`, `MenuBarReminderTests.testTheSevenSecondBoundary`)

Why amber reminds at all: it never notifies, and the dot alone cannot say which limit, or how much
is left.

**Red never reminds.** A block and *Limit nearly spent* hold their shape instead
([The held shapes](#the-held-shapes)). A red limit beside an amber one holds the bar, and nothing
cycles. Nothing reminds under a five-hour warning, on a stale, loading, idle or null-window render,
or on a monthly-layout hero. (`MenuBarReminder.cadence(for:)` returns the amber cadence for every
tier; tests `MenuBarReminderTests.testTheCadenceConstantsAreTheSpecs`,
`testARedMonthlyHoldsOverAnAmberWeeklyInTheAccountColour`, `testAFiveHourWarningHoldsTheBarAndKeepsTheLimit`)

### Schedule

Measured reminder-start to reminder-start from when the tier began (`tierAt`):

| Since the tier began | A reminder |
|---|---|
| At once | On entry |
| First hour | Every minute |
| Second hour | Every 10 minutes |
| After that | Hourly, until acknowledged |

- **Two warning limits alternate,** worst tier first, then the nearer reset. Reason: one ranking for
  state, display and this cycle (`QuotaSnapshot.longLimitsRanked`). (`testTwoWarningsAlternate`)
  Since only the monthly reminds, the bar has one reminder at most; the schedule still supports two.
- **Four unacknowledged days are 160 reminders.** The first hour is loud because one look ends it.
  (`MenuBarReminder.reminderCount`; `testFourDaysOfAmberIsOneHundredAndSixtyReminders`)
- **The dot never decays.** Between reminders the account's colour stays on the dot; only how often
  the bar spells out the limit decays.
- **One clock for both tools.** `AppViewModel` sleeps to the next phase edge, recomputed from the
  wall clock each time, with a 50 ms tolerance, and stops when no tool has an edge left. Reason: a
  long sleep without a tolerance was coalesced and woke seconds late, clipping every reminder after
  the first. (`AppViewModel.runReminderClock`, `syncReminderClock`; `MenuBarReminder.nextEdge`; tests
  `testEveryEdgeIsInTheFuture`, `AppViewModelReminderScheduleTests.testOnlyPhaseEdgesRepublish`,
  `testAClockThatStopsOnItsOwnRestartsForTheNextEpisode`)
- **The formatter never picks a phase.** It builds every line steady and lists its reminders; the
  schedule turns one line's phase on. So the first-run strip, which calls the same formatter, never
  shows a reminder. (`MenuBarRender.showingReminder`; `testTheFormatterNeverPicksAPhase`)

### Episodes

A warning is an **episode**: one per tool per long limit, stored so a relaunch is not a new
warning. (`Model/ReminderEpisode.swift`; `AppViewModel.syncReminderEpisodes`, `seedReminderEpisode`)

- **Two clocks.** `enteredAt` is when the limit first entered any warning tier and never moves.
  `tierAt` is when the current tier began and moves **only on escalation**, which restarts the loud
  first hour without restarting the episode. A step down inside the warning band keeps the clock, so
  a limit that gets less serious never gets louder. (`testEscalationKeepsTheEpisodeAndRedHoldsTheBar`,
  `testADeEscalationDoesNotRestartTheHour`)
- **The instance is the reset.** A different reset is a different week and a new episode; the
  reset is compared with Core's tolerance, so a one-second wobble is not a new week.
  (`ReminderEpisode.matches`)
- **Held is not recovered.** Each render carries a `LongLimitReading`: `unknown` (loading, idle,
  null window, monthly-layout hero, every stale render) holds the episode, both clocks and the tier;
  `live` names exactly the limits in a warning tier, so a limit missing from it has recovered. A block or a
  five-hour warning keeps its limit in the reading and only drops the line, so the episode survives
  them. Recovery is the tier clearing, not the percent falling: a week catching up with its own
  usage clears at unchanged utilization. (`LongLimitReading`; tests
  `MenuBarReminderTests.testAStaleRenderHoldsTheEpisode`, `testRecoveryAtUnchangedUtilization`,
  `AppViewModelReminderScheduleTests.testAStaleGapHoldsTheEpisodeRatherThanEndingIt`)
- **Stored** under `reminder_episode.<tool>.<limit>` (`limit` is `secondary` or `monthly`) as
  `enteredAt|tierAt|tier|resetsAt|acknowledgedAt`: unix seconds, the tier as its number (1 ahead of
  pace, 2 nearly spent, 3 spent), the last field empty until acknowledged. A four-field row restores
  as unacknowledged; a malformed row is cleared. Recovery clears the row (its value is written as
  `NULL` through `writeSetting`, so the change is audited).
  (`ReminderEpisode.storedValue`, `restored`; tests `testTheStoredValueCarriesTheAcknowledgement`,
  `testAMalformedSeedIsDropped`)
- **A relaunch** restores the episode waiting for confirmation. When the first live reading
  confirms the tier, it reminds **once**, showing the worst limit, then continues at the episode's
  true age, not the loud first hour. A limit that recovered while the app was closed has its row
  cleared. Reason: the reader has been away, not newly warned. (`testARelaunchRemindsOnceAndThenDecays`,
  `testASeedForARecoveredLimitIsCleared`)

### Acknowledgement

**Opening the popover or the app window acknowledges every live amber episode on both tools.**
Acknowledged episodes schedule no more reminders and stop a running weekly pulse; the steady weekly
slot, the dot, the tab dot and the popover's strip stay amber. A reminder already on screen ends at its own edge. An episode still waiting for its
relaunch confirmation is acknowledged too, and an acknowledged episode earns no relaunch reminder.
(`AppViewModel.acknowledgeReminders`, called from `PollCoordinator.popoverOpened`; tests
`AppViewModelReminderScheduleTests.testOpeningThePopoverAcknowledgesBothTools`,
`testAReminderOnScreenFinishesAfterTheLook`, `testAnAcknowledgedSeedStaysSilentOnRelaunch`)

- Reason for both tools: the normal user has one account and opens one popover.
- The trigger is the shared open hook, so any ordinary open counts: a left click, a notification
  click that opens a surface, or the app window. The maintainer confirmed the notification click
  as an acknowledgement on 2026-10-04: opening a quota surface is a look, whatever opened it. A **Set up …** card fires no open
  hook and does not acknowledge ([app lifecycle](app-lifecycle.md#when-the-app-window-opens-and-closes)).
- **Amber only.** The stamp rides along on escalation and is ignored in red.
  (`testAnAmberAcknowledgementDoesNotMuteRed`)
- **A re-entry after recovery** is a new, unacknowledged episode with the loud first hour.
  (`testReEntryAfterALookIsLoudAgain`)

## Drawing a reminder

- **Variant D.** During a reminder the item draws one vertically centred line in the account's
  colour, up to 13 pt, fitted to the width already reserved and never below the mode's row size.
  **The other tool's row is hidden** for those seconds. Reason: a single larger line reads at a
  glance; the cost is about 12 % of an unacknowledged first hour with the calm tool's text hidden,
  accepted because both dots return between reminders and a look ends the loud hour.
  (`MenuBarLayers`; test `MenuBarWidthTests.testTheHeadlineFitsInsideTheReservedWidthAtNoSmallerThanTheRowItReplaces`)
- **Pulse:** the reminding row, dot included, dims to 0.55 opacity and back, four 1.6 s cycles,
  starting after the fade. Fade plus pulse ends 0.25 s before the 7 s phase does.
  (`MenuBarLineView.pulse`; `MenuBarMotionTests.testThePulseStartsAfterTheFadeAndEndsInsideThePhase`)
- **Crossfade:** 350 ms, opacity only, in both directions and on every path in and out (scheduled
  edges, a new episode, an escalation, a recovery, a first warning). The outgoing layer is hidden
  from VoiceOver, takes no clicks, and is removed when the fade ends or a newer step overtakes it.
  The schedule does not move: the fade's tail belongs to the view.
  (`MenuBarCrossfade`; `MenuBarReminder.fades`; `testBothEdgesOfAReminderFade`, `testARecoveryFades`)
- **Lands at once, no fade:** a confirmed block, a red long limit, a five-hour warning that
  outranks the long limit, the steady weekly slot, a missing or pending reading, a change in the number of rows, and an identical re-render. Reason: a
  fade is a softening, and arriving at a block should not be soft.
  (`ToolMenuBarDisplay.transition`; `testTheThreeExemptionsLandAtOnce`, `testArrivingAtRedLandsAtOnce`,
  `testALineCountChangeDoesNotFade`, `testAnIdenticalRerenderDoesNotFade`)
- **Reduce motion** drops the pulse and the fade, also mid-fade, and keeps the reminder and its
  colour. Reason: the reminder carries information; the motion only draws the eye.
  (`MenuBarReminder.pulses`; `testReducedMotionKeepsTheReminderAndItsColour`, `testReducedMotionDropsTheFade`)
- **One VoiceOver element per row.** The label spells out the glyphs ("Claude", "weekly limit",
  "resets in", "runs out in about") and, in the steady phase, appends the row's reminders, so a
  reader need not wait for the cycle. It does not say "left"; that gap is
  [display semantics'](display-semantics.md#known-gaps). (`TextLine.accessibilityLabel`;
  `testTheLabelStatesTheWarningInBothPhases`, `testTheLabelSpellsOutTheGlyphs`)

## Width

**The width changes only on a state change.** Notched Macs hide items that overflow, so the item
must not grow unpredictably, and a bar that grew for seconds every minute would shove every item to
its left. Digits are tabular. (`MenuBarController.render`, `reservedWidth`; `MenuBarWidth`)

- **Reserved, not re-measured.** When the steady form of the render changes, the controller
  measures every phase the render can show (the steady form plus each line showing each of its
  reminders, at most five) and keeps the widest. A phase edge re-measures nothing. The weekly
  pulse is a phase too: it changes opacity, never text, and the steady form leaves it out.
  (`testThePulseLeavesTheWidthAlone`)
- **The gauge styles reserve no extra width.** They draw no reminder headline and no slot
  templates; the word adds width while the row is not calm, a change of state.
- **Columns.** The steady string is drawn as three columns: the prefix, sized to the wider of
  `CL` and `CX`; the percentage, as wide as the widest of `100%` and every displayed row's
  percentage; and the slot. So in the stacked mode both rows start their percentages and their
  slots at the same x for one-, two- and three-digit percentages, and beside a held `⚠wk 9%`.
  (`TextLine.Fields`; `MenuBarLineView.columns`, `percentTemplates`; tests
  `testColumnsLineUpForOneTwoAndThreeDigitPercentages`, `testThePairsRowsLineUp`)
- **One width across the weekly slot.** On a reading whose weekly could take the slot, the slot
  column reserves the same templates on both sides of the warning — the widest five-hour
  countdown (`↻4h59m`) and the widest weekly slot (`wk50%`) — plus its own countdown, so the item
  is one width before the warning, during it and after it, in either mode. A row with no weekly
  under its five-hour window reserves nothing extra.
- **No slot on any row, no slot column** (issue [#41](https://github.com/vladamarkov/kvotar/issues/41)).
  The column, with its reserve, is drawn while any displayed row has a slot — a countdown, a
  runway or the weekly slot — even on a row whose own slot is empty. When no row has one (every
  window not started, first thing in the morning) the empty column goes and the item narrows; it
  returns, at its reserved width, when a countdown appears. So the width changes only when a slot
  appears or disappears, never as a countdown runs or crosses an hour: `CL 100% wk30%` →
  `CL 100%` narrows on its own or beside a peer with no countdown, and keeps its width beside one
  that has a countdown. The reminder phases are still measured (below), so a monthly reminder
  keeps its room. (`MenuBarLayers.anySlot`, `MenuBarLineView.slotColumnShown`; tests
  `testAResetLessFiveHourDropsTheSlotColumnWhenTheWeeklySlotClears`,
  `testACountdownBringsTheSlotColumnBackAtItsReservedWidth`)
  (`DisplayFormatter.weeklySlotReserve`, `menuBarSlot`; `ToolMenuBarDisplay.timeSlotReserve`;
  test `testTheItemKeepsOneWidthAcrossTheWeeklySlot`)
  (`MenuBarWidth.phaseRenders`, `steadyForm`; tests `testTheReservedWidthIsIdenticalAcrossAPhaseEdge`,
  `testTheCandidateListIsEveryPhaseAndNothingMore`)
- **The reminder costs nothing extra.** With no reset it is shorter than every string the bar
  already draws, so the reservation is the steady width.
  (`testTheReminderIsNarrowerThanTheStringItReplacesAndReservesNothingExtra`)
- **Measured off-screen in the row form.** The headline is fitted to the measurement, so it cannot
  be one of the things measured; a separate hosting view with no state also keeps five candidate
  layouts from running five crossfades. (`MenuBarItemView.Layout.measuring`, `measuringView`)
- **Pinned to the leading edge.** A stretched view would re-centre the row and move the text at
  every phase edge.

## Constants

| Constant | Value | Where |
|---|---|---|
| Runway slot cut | under 60 min | `DisplayFormatter.menuBarSlot` |
| Weekly onset pulse | floor 0.55, 1.6 s per cycle, 6 cycles (9.6 s) | `MenuBarReminder.weeklyPulseCycles`, `weeklyPulseSeconds` |
| Reminder length | 7 s | `MenuBarReminder.reminderSeconds` |
| Amber cadence | 60 s / 600 s / 3 600 s | `MenuBarReminder.amberCadence` |
| Cadence phase edges | 3 600 s, 7 200 s after `tierAt` | `decayAfterSeconds`, `secondDecayAfterSeconds` |
| Pulse | floor 0.55, 1.6 s per cycle, 4 cycles | `pulseFloorOpacity`, `pulseCycleSeconds`, `pulseCycles` |
| Crossfade | 0.35 s | `transitionSeconds` |
| Headline cap | 13 pt | `headlineMaxSize` |
| Row text / dot | 9 pt / 5 pt stacked; 11 pt / 6 pt single; headline up to 13 pt / 6 pt | `MenuBarLayers` |
| No-tool mark | 14 × 14 pt | `MenuBarLayers.undetectedMark` |
| Reminder clock tolerance | 50 ms | `AppViewModel.runReminderClock` |

They are judgements about a menu bar, not replay results; the maintainer confirmed them as the
rule on 2026-10-04. The monthly slot's
seven-day cap is [credits'](credits-and-monthly-limits.md#dots-the-menu-bar-and-the-strip).

## Looking at it without a live warning

- `KVOTAR_MENU_BAR_FIXTURE=<name>` forces one long-limit fixture onto the live item, or a
  `pair-…` name forces both rows at once, and the popover follows the forced frames. Read once at
  launch, never stored: a forced tool writes no episode row. It also works in Release builds
  (see Known gaps). The pairs are the steady weekly slot's visual cases: `pair-claude-amber-over-codex-five-hour`,
  `pair-codex-amber-under-claude`, `pair-claude-amber-over-codex-weekly-only`,
  `pair-claude-nine-left-four-days`, `pair-claude-nine-left-three-hours`, `pair-claude-urgent-runway`;
  and the placeholders' cases: `pair-no-window-and-no-reading`, `pair-loading-and-healthy` (the
  loading row and loading tab), `pair-both-no-window`, `pair-codex-red-placeholder`. Every pair name
  forces both rows, and every pair draws as gauges in the gauge styles
  (`WeeklySlotTests.testEveryPairForcesBothRowsAndDrawsAsGauges`).
  A forced tab saves no "since you last looked" comparison and an open records no
  `popover_opens` glance: the header is the fixture's and the retained reading the account's, so
  neither is a look. (`AppViewModel.forcedFixtures`, `noteTabDisplayed`, `glance`; tests
  `WeeklySlotTests.testAForcedFrameSavesNoLastLook`,
  `PopoverGlanceRecordingTests` in the app tests)
  (`AppViewModel.menuBarFixtures`, `persistEpisode`, `renderDisplay`; `Previews/LongLimitFixtures.swift`
  (`LongLimitFixturePair`, `pairs`); tests `testEveryFixtureNameResolvesAndAnUnknownOneDoesNot`,
  `testNoFixtureIsForcedByDefault`, `WeeklySlotTests.testThePairsDrawTheirCases`)
- With debug logging on, every change to the bar while a row can remind writes one `Menu-bar phase`
  line (strings already on the bar, nothing else), plus `Menu-bar transition`, `Menu-bar reminders acknowledged` and
  `Menu-bar reminder clock stopped` lines. Logging itself is [diagnostics'](diagnostics.md).
- `MenuBarSnapshots` writes PNGs of every phase, and of every pair, when `KVOTAR_SNAPSHOT_DIR` is set.

## Rejected alternatives

- **Six modes.** *Hidden* removed the only place to undo it, so it needed a Terminal command to
  recover. *Adaptive* showed one dominant tool behind its own hysteresis and kept a whole
  arbitration subsystem alive. *Compact glyph* (a two-bar gauge) was the one answer for a crowded
  bar, but shared all that machinery; its loss is accepted until a compact mode is designed on its
  own terms.
- **A default mode saved from detection.** It strands a user whose second tool appears later.
- **Dormant gauge types kept for a future compact mode.** Dead code with an open question.
- **A permanent `⚠wk` slot.** It took the five-hour reset off the bar for days and never showed the
  long limit's own reset.
- **The five-hour percent and reset during a weekly block.** The number was irrelevant and the
  reset was not the one that ends the block.
- **A reminder for red.** A red long limit is what will stop you this week; it holds the bar.
- **A flat one-minute reminder.** A warning true for four days repeated about 5 760 times.
- **The reset inside the reminder.** Four things in a headline stop reading at a glance.
- **Hiding the runway when local logs go quiet.** The quota is account-wide; local silence proved
  nothing and let the bar disagree with the verdict.
- **A two-row stack for a single tool.** Reversed after a day: its time slot sat orphaned.
- **Shrinking the item to fit a full bar** is [app lifecycle's](app-lifecycle.md#rejected-alternatives).

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| Stale *Limit nearly spent* | [State Decided 1](state.md#decided) keeps it red while stale; `staleMenuBar` holds only hard blocks | In the agreed issue that closes state's row: keep the red `⚠wk [left]%` shape without a slot, with a test |
| Money glyph dropped while stale | `staleMenuBar` takes no glyph, so the glyph vanishes on any stale render, including a hard block and the launch restore | Question 1 (kept for now) |
| `◔~60m` | The cut tests the unrounded runway, then rounds, so 59.5 to 59.99 minutes prints `◔~60m` | Round before the test, or floor the printed minute |
| Dormant `Fmt.compactReset` | No caller; three `DisplayFormatterWindowGrainTests` pin it | Decided 1: a later agreed issue deletes `Fmt.compactReset` and its three tests |
| Menu-bar fixture works in Release builds | `AppViewModel.menuBarFixtures` reads `KVOTAR_MENU_BAR_FIXTURE` with no `#if DEBUG`, so a shipped build will draw a fake long-limit warning when the variable is set | Gate it to Debug builds, as `AppDelegate` gates `KVOTAR_NOTIFICATION_FIXTURE` |
| Empty item for an undetected single tool | About 8 pt of clickable blank | Question 2 (decide later) |
| Tab dot and bar after a block's window expires | The bar re-classifies a cached reading from the windows still in force, so a spent primary that expired beside a usable monthly greys; the popover's tab dot still reads the original block state before the degradation and can stay red | Maintainer's decision: extend the re-classification to the popover, or keep the popover as it is |
| Popover drops a Codex surface warning after an unrelated expiry | The popover's live re-derivation past a window's reset still classifies with no surface count, so its tab and verdict can lose the amber *several surfaces* warning the bar keeps | Pass the same surface count to the popover's re-derivation, in a change that may touch the popover |
| A cached row with every surface closed and no poll outcome | The row is right at the next render of that tool; with nothing rendering it, it changes at the next poll outcome | None planned: every poll outcome renders the tool |
| Stale comments | `MenuBarDisplay.swift` (`TextLine` doc, `accessibilityLabel`), the variant-D comment in `MenuBarItemView` and `compactReset`'s doc say five seconds; `MenuBarLineView.pulse` says three cycles running past a five-second phase; `loadingMenuBar` and `staleMenuBar` mention a gauge track that no longer exists; `longLimitReading` still names a reached-monthly case that reminds in red; `MenuBarDisplayMode.label`, `MenuBarController` and `AppDelegate` describe a Settings window that does not exist yet (planned, see [product scope Decided 1](product-scope.md#decided)); `PollCoordinator.popoverOpened`, `acknowledgeReminders` and `MenuBarController` call the app window the "quota window"; `testTheReminderIsStableBetweenPolls` speaks of the reminder's compact reset | Fix with the next change to each file |

## Code and tests

- `Packages/KvotarUI/Sources/KvotarUI/Model/`: `MenuBarDisplay.swift`, `MenuBarWidth.swift`,
  `MenuBarReminder.swift`, `ReminderEpisode.swift`; `DisplayFormatter.swift` (`loadingMenuBar`,
  `toolMenuBar`, `staleMenuBar`, `stateInForce`, `placeholderMenuBar`, `placeholderGauge`, `menuBarRender`, `menuBarGauge`, `gaugeWord`, `longLimitMenuBarScope`, `longLimitReading`,
  `reminderString`, `longLimitBlockShape`, `weeklyOwnerShape`, `steadyWeeklySlot`, `menuBarSlot`, `Fmt.moneyGlyphSymbol`,
  `Fmt.compactReset`).
- `Packages/KvotarUI/Sources/KvotarUI/Views/MenuBarItemView.swift`, `Views/MenuBarGaugeView.swift`, `Views/Theme.swift`
  (`menuBarStatus`, `money`), `Views/KvotarMarkView.swift`.
- `Packages/KvotarUI/Sources/KvotarUI/ViewModel/AppViewModel.swift`: `setMenuBarDisplayMode`, the
  reminder schedule, `seedReminderEpisode`, `reminderEpisodesSeeded`, `acknowledgeReminders`,
  the weekly pulse, `menuBarFixtures`.
- `App/MenuBarController.swift` (the status item, `render`, `reservedWidth`, not `contextMenu()`);
  `App/AppDelegate.swift` (the launch read of the mode, `onSelectMode`, the episode persist and
  seed); `App/PollCoordinator.swift` (`popoverOpened`).
- `Packages/KvotarCore/Sources/KvotarCore/Tool.swift` (`menuBarPrefix`);
  `Packages/KvotarCore/Sources/KvotarCore/Storage/SQLiteStore+Migrations.swift`
  (`v21_retire_menu_bar_modes`).
- Tests in `Packages/KvotarUI/Tests/KvotarUITests/`: `MenuBarRenderTests`, `MenuBarGaugeTests`, `MenuBarWidthTests`,
  `MenuBarReminderTests`, `MenuBarMotionTests`, `MenuBarExhaustionAgreementTests`,
  `AppViewModelReminderScheduleTests`, `LongLimitSurfaceAgreementTests`, `WeeklySlotTests`, `DisplayFormatterTests`
  (stale bar, money symbol), `DisplayFormatterMonthlyTests`, `DisplayFormatterWindowGrainTests`
  (`compactReset`), env-gated `MenuBarSnapshots`; in `Packages/KvotarCore/Tests/KvotarCoreTests/`:
  `SQLiteStoreTests.testV21RewritesRetiredMenuBarModes`.
