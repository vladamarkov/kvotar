---
summary: The popover frame, which the app window shares — one 340 pt view, the loading, idle, setup and welcome cards, the tabs and which tab opens, the section order, the one scroll body and its height budget, the recommendation box and its copy, the Codex notes card, the local-activity layout and strings, the History links, the palette tokens, and the glance row each open writes.
read_when: Changing PopoverView, ClaudePopoverContent, CodexPopoverContent, StatusCards (LoadingCardView, IdleCardView, FirstRunCardView), WelcomeView, PopoverViewport, PopoverHeightOverride or the popover height budget in MenuBarController and QuotaWindowController; AppViewModel's selectDefaultTab, selectTab, detectedTools, openSetup or openHistory; PopoverPhase, ClaudeDisplayState or CodexDisplayState; DisplayFormatter.recommendation or RecommendationSectionView; the Codex tier or null-window note; LocalActivitySectionView, LocalActivitySection's titles and strings; Theme or Components (SectionCard); the History footer; the popover_opens glance row.
---

# Popover

## Questions for owner

1. **Where should the Codex notes card sit?** Today it sits between the header and the
   recommendation, because both notes describe the account's own allowance. The record's order
   has the recommendation directly under the header. The maintainer keeps it where it is for now
   and will decide later: keep, or move it below the recommendation?
2. **Term: `Estimated token value`.** Settled by the maintainer's compact-popover approval
   (2026-12-09): the value disclosure is titled `Estimated token value`, subtitled
   `Local usage at published API rates · USD`. The Codex credits section still says
   `Est. token value`; aligning it is not part of that change.
3. **Term: "Spend control" in recommendation copy.** The generic spend-control box reads
   `Spend control limit reached. …`, using the words as a condition, while
   [state](state.md#the-states) names a state *Spend control*. Also one of the open term
   differences; not settled here.

## Decided

The maintainer ruled on these on 2026-10-04. Where the code does not follow one yet, it has a row
in *Known gaps* below, which a later agreed issue closes.

1. **The History footer gets a label that matches what it opens.** Built: it reads `History ›`
   and opens the History page, from closed on `30 days` ([History window](history.md#the-page)). Reason: a link
   must say where it goes. (`PopoverFooterView`, `DisplayFormatter.historyLinkLabel`)
2. **Delete the dead builders and the tests that pin them**, beyond those already in
   [display semantics' Dead builders row](display-semantics.md#known-gaps): `offMachineLive`,
   `modelRows`, `modelTokenSum` and `totalTokens` draw nothing since the current section order shipped, and the `PillView`
   component and `SectionCard`'s `accent` have no caller. Reason: code no screen reads, pinned by
   tests, misleads the next reader about what the popover shows.

## About this page

This page is the specification for the popover's frame: what holds the content, in what order,
and how it fits the screen. The [app window](app-lifecycle.md#when-the-app-window-opens-and-closes)
draws the same view from the same view model, so every rule here holds there too. It replaces
the private Implementation Baseline §15 (Popover baseline: its section lists and the
always-show amendment, kept as history), §15.1 (Unified popover — tabbed layout) and the sizing
part of §15.2 (the approved account and local popover contract); the frame parts of the private
UI Spec's popover scope-and-appearance and readability amendments (layout, local activity,
appearance and fit), Part 1 §0.5–§0.7 (the
layout residue), §2, §2.1, §2.3, §2.5–§2.7, Part 2 §2 with its section, recommendation and
"opened from notification" subsections, and Part 3 §3 (the welcome and the setup card); and the
popover parts of the private records on the usage-credits order, the two-part local card and its
header grammar, the windowed Codex local card, and the not-started window. Change this page in
the same commit as the code it describes.

IDs such as REV-nn or STEP_nnn in code comments are private record IDs;
[REFERENCES.md](../REFERENCES.md) explains them.

**The popover is split across two pages.** The header and `OTHER LIMITS` share one value,
`AccountLimitSelection`, built once per render, so the two cannot name different limits. They
meet the rest of the popover only through two optional fields on each tool's display state,
`header` and `otherLimits`. Everything from the top of the header to the last `OTHER LIMITS` row
— which limit leads, the hero, caption and meter, the verdict lines, detail lines, header facts,
the long-limit strip, model warnings, the plan badge and email, the source tag and every
`OTHER LIMITS` row — is [account summary](account-summary.md). This page owns the frame around them.

What this page does **not** own:

| Topic | Page |
|---|---|
| The header and `OTHER LIMITS` (above) | [account summary](account-summary.md) |
| Percent left, colours (the tab dot's), unknown and stale wording, source-tag grammar, the copy rule | [Display semantics](display-semantics.md) |
| Which state each tool is in and the urgency order | [State](state.md#the-states) |
| When the app window or the popover opens, closes and which one is used | [App lifecycle](app-lifecycle.md#when-the-app-window-opens-and-closes) |
| The **Set up …** and **Open in Window** menu items, the `⋯` button | [Menu actions](menu-actions.md#the-menu-top-to-bottom) |
| The display modes that pin a tab | [menu bar](menu-bar.md) |
| The local figures (what is counted, the Today population, the shown projects) | [Local usage](local-usage.md#todays-local-report) |
| The value rows and the value note | [Estimated value](estimated-value.md#spans-and-where-each-figure-shows) |
| What the credits card and the Codex credits / spend section contain; the monthly near-cap box | [Credits and monthly limits](credits-and-monthly-limits.md) |
| The "since you last looked" line, hover cards, the verdict's anatomy | [explanations](explanations.md) |
| The History window and where a link lands | [History window](history.md) |
| Notification copy, and its **Open Kvotar** action | [notifications](notifications.md) |
| The first-run window, which opens instead of the welcome when a tool is found | [First-run window](first-run-window.md#when-it-opens) |
| The popover footer (rejected) and the Settings window (planned future work, no release target) | [Menu actions](menu-actions.md#rejected-alternatives); [product scope, Decided 1](product-scope.md#decided) |

## One view, two surfaces

- **One SwiftUI view, `PopoverView`, 340 pt wide.** The app window reads the same constant
  (`PopoverView.width`), so the two surfaces cannot disagree about the width. Reason: the app
  window exists so a user who cannot see the menu-bar item can still read the same thing, not a
  second design.
- **An opaque card.** The view paints `Theme.card` under everything, so the vibrant popover
  material never lets the desktop show through.
- **The popover hugs its content.** The hosting controller reports the content's size as its
  preferred size, so a short state is a short popover (up to the height budget below). The
  popover closes when focus leaves it (transient). (`App/AppDelegate.swift`)
- **Views draw; they do not decide.** Each tab body renders one display state
  (`ClaudeDisplayState`, `CodexDisplayState` in
  `Packages/KvotarUI/Sources/KvotarUI/Model/PopoverDisplay.swift`), built by
  `DisplayFormatter.claude` and `DisplayFormatter.codex`. Every string comes from the formatter
  ([display semantics](display-semantics.md#where-strings-are-built)).

## What fills the popover

`PopoverView` picks one of three bodies, in this order:

1. **A setup card**, when **Set up Claude Code…** or **Set up Codex…** asked for one
   (`AppViewModel.transientSetupTool`, set by `openSetup`). It shows that tool's setup card alone.
   The next ordinary open clears it, because the default-tab step clears it first. A setup open
   records no glance row and starts no freshness timer
   (`QuotaSurfaceLifecycle.willOpen`; test `testASetupCardFiresNoOpenHookAndStartsNoFreshnessTimer`).
2. **The welcome**, when neither tool is detected (`AppViewModel.bothUndetected`). It shows the
   Kvotar mark, `Welcome to Kvotar`, one sentence, and both tools' setup cards. It returns to the
   normal view as soon as either tool is detected, with no restart. Reason: a fresh install
   should open to guidance, not to an empty tab bar. (`WelcomeView`; tests
   `testBothUndetectedStillReportsWelcome`, `testDetectionRevertsBothUndetected`)
3. **The tool view:** the tab bar (when there are two tabs) above one scrolling body that holds
   the active tool's content and the History footer.

"Detected" means the tool has a credential or local session logs; a tool not yet classified
counts as detected, so a two-tool Mac keeps two tabs through startup
(`AppViewModel.detectedTools`; tests `testDetectedToolsDefaultsToBothWhileUnclassified`,
`testSingleToolMachineHasSingleDetectedTool`).

### The setup card

`FirstRunCardView`, one per tool, never shared copy between tools:

| | Claude | Codex |
|---|---|---|
| Title | `Claude Code not detected` | `Codex not detected` |
| Action | `Sign in to Claude Code once so its credentials exist, then re-check.` | `Install Codex Desktop and sign in, then re-check.` |
| What was checked | `Looked for the Keychain item “Claude Code-credentials” and session logs in ~/.claude/projects.` | `Looked for ~/.codex/auth.json and session logs in ~/.codex/sessions.` |
| Button | `Re-check` | `Re-check` |

**Re-check** polls that tool at once; why it may bypass the floor is on
[polling](polling.md#extra-polls). (`Packages/KvotarUI/Sources/KvotarUI/Views/StatusCards.swift`;
test `testApplyUndetectedRendersFirstRunPerTool`)

### Claude app connection

Issue #26 adds a formatter-owned connection card to the Claude setup card (including welcome),
the per-tool popover, and a matching right-click action. All actions recheck the
[gate](credentials.md#the-claude-app-connection): a missing or expired Claude Code item, plus
app/config marker presence. Re-check remains a background read and cannot authorize a dialog.

| State, in priority order | Action |
|---|---|
| App or config missing/unknown | None |
| Before connection: app and config present, cache marker absent | None; sign in to the Claude app, then re-check |
| Permission denied/revoked on an actual key read | Retry, if the gate holds |
| Token expired | None; wait for the Claude app to renew it |
| Ambiguous eligible cache | None; not connected, with the reason |
| Changed verified identity | Connect again, if the gate holds; explicitly binds to the new account |
| No eligible entry / ready | Connect Claude app, if the gate holds |
| Read failure | Re-check only |
| Connected | No connection card |
| Valid CLI identity differs or cannot be verified | Keep the app source and explain why |

**Beside an expired Claude Code sign-in** with no app connected (issue #47), the card is titled
`Claude Code sign-in expired` and shows only while an action is offered. Otherwise the Claude app is
not mentioned and the Terminal advice stands alone. It goes away on the next fresh reading.

| State | Text | Action |
|---|---|---|
| Ready | `Run Claude Code in Terminal, or connect the Claude app to see that account’s quota.` | Connect Claude app |
| Permission denied | `Run Claude Code in Terminal, or use the button to ask macOS again for access to the Claude app and see that account’s quota.` | Retry |
| No eligible entry | `Run Claude Code in Terminal. Kvotar cannot find an eligible sign-in in the Claude app.` | Connect Claude app |

An expired item never offers Connect again.

`Retry` is the issue's approved **permission action**, not polling copy; the polling-word list is
unchanged. Connect/Retry carry: “Always Allow avoids repeat prompts while the grant, item and
Kvotar’s signing identity stay unchanged; macOS keeps the grant.” Connect again instead explains
the changed account and offers no permission remedy. Buttons are disabled while connecting.

The source line names Claude app or Claude Code. After the app source stops, its last reading has
an explicit historical-source line. Before connection, a present app and config with an absent
cache marker says: “Kvotar cannot find a saved sign-in in the Claude app. Sign in to the Claude app,
then re-check.” Missing or unknown files keep the unavailable message without claiming the user
is signed out. Neither message sends the user to Claude Code. Local attribution is unchanged.

Copy: `DisplayFormatter+ClaudeApp.swift`, `ExplanationRegistry.swift`. Tests:
`ClaudeAppDisplayTests`, `ClaudeAppSourceTests`.

### Phases of a tool's content

Inside the tool view, each tab renders by its `PopoverPhase`:

| Phase | When | Shows |
|---|---|---|
| `loading` | From launch until the tool's first result | `Connecting…` with a spinner, then `Fetching account data. This takes a few seconds on first launch.` (Claude) or `Starting Codex app-server. This takes a few seconds on first launch.` (Codex) |
| `idle` | No reading at all and the state is Idle | `––` (the menu bar's no-reading mark, `DisplayFormatter.idleCardMark`, the one change this card took when the menu bar dropped `est`), then `No active session, or account data is temporarily unavailable. Local session data appears here when Claude Code is active.` (or `Codex`). With an expired Claude Code sign-in and no connected app, the text is `Claude Code sign-in expired. Run Claude Code in Terminal.` (`claudeIdleDetail`) |
| `content` | Any reading exists, fresh, stale or restored | The sections below |
| `firstRun` | The tool is not detected | The setup card. In practice this branch is not reached from a tab: an undetected tool has no tab, and the active tab moves off a tool that becomes undetected |

- **A stale reading stays on screen.** As long as any reading exists the phase is `content`, with
  the stale wording from [display semantics](display-semantics.md#fresh-and-stale). Only the
  no-data-at-all case is the idle card. Reason: wiping blanked the popover for hours on a run of
  refused polls ([quota readings](quota-readings.md#fresh-and-stale-readings)).
  (`DisplayFormatter.phase(for:)`; the `phase` line in `claude()` and `codex()`)
- Neither card mentions polling ([the copy rule](display-semantics.md#the-copy-rule-no-polling-words)).

## Tabs

- **One tab per detected tool, only when both are detected.** One detected tool: no tab bar, its
  content fills the popover. The bar reappears by itself when the second tool shows up.
  (`PopoverView`: `detectedTools.count > 1`; test `testDetectionAppearingRestoresTabWithoutRestart`)
- **A tab is a status dot and a name: `Claude`, `Codex`.** No percentage and no marker naming the
  tab the default rule picked. Reason: two numbers on one strip invited a comparison between
  limits that are not comparable, and the dot already carries the urgency; a marker would restate
  a choice the reader is looking at the result of. The dot's colour is the tool's status dot
  ([display semantics](display-semantics.md#colours)). (`PopoverView.tabButton`)
- **The active tab** has the card background, semibold primary text and a 2 pt neutral underline
  (`Theme.tabUnderline`). Inactive tabs sit on the chrome band in supporting text, with a hover
  fill. Selection is not a status, so the underline never uses a status hue.
- **VoiceOver** reads the name and the status word, for example `Claude — needs attention`; the
  dot itself is hidden from it.
- **A tab switch is a new look.** It releases a pinned hover card or anatomy
  (`AppViewModel.activeTab` `didSet`); what that means is [explanations](explanations.md)'s.
- **The tab bar stays outside the scroll body,** so the tabs stay visible however far the reader
  has scrolled.

## Which tab opens

Every ordinary open of the popover or the app window runs `AppViewModel.selectDefaultTab`, the
**Open Kvotar** action of a notification included. It decides in this order:

1. **One detected tool:** that tool. Checked first, so a pinned display mode cannot select a tab
   that does not exist.
2. **A single-tool display mode** (`Claude only`, `Codex only`) pins that tool's tab, over the
   pick and over urgency. The other tab can still be tapped.
3. **The remembered pick:** the tab the user last tapped in this session. Tapping the tab already
   open also records it.
4. **Urgency:** the tool whose state is more urgent in [state's](state.md#the-states) urgency
   order (`AppState.priorityRank`); on a tie, the tool with the more recent local activity; with
   no activity on either, Claude.

The pick lives in memory only: a relaunch clears it, a display-mode change clears it, and it is
dropped when its tool becomes undetected. The urgency winner is still computed while a pick
holds (`defaultTab`) and is never shown. A notification opens the default tab, not the tab of the
tool it was about (see *Never built* below).
(`AppViewModel.chooseDefaultTab`, `selectTab`, `setMenuBarDisplayMode`, `setUndetected`; tests
`testDefaultTabOpensMoreUrgentTool`, `testDefaultTabDefaultsToClaudeOnTie`,
`testDefaultTabBothLoadingDefaultsToClaude`, `testDefaultTabTieBrokenByRecentActivity`,
`testDefaultTabTieOneSidedActivityWins`, `testDefaultTabUrgencyStillBeatsActivity`,
`testRememberedPickWinsOverUrgencyButNotDefaultMarker`,
`testDisplayModeOverridesRememberedPickAndUrgency`, `testDisplayModeChangeClearsRememberedPick`,
`testSelectDefaultTabSingleCandidateWinsImmediately`, `testActiveTabMovesWhenItsToolBecomesUndetected`)

Why urgency first: the user should land on the tool that needs them. Why the pick wins once made:
a user who chose a tab should not have it taken away on the next open. The maintainer confirmed
(2026-10-04) that the pick holds for the whole session, even when the other tool is blocked or
red; the older record's "a manual switch is not kept" no longer applies.

## Section order

In the content phase each tab stacks its sections in this order, with no gaps between cards:

| # | Section | Shown | Content owned by |
|---|---|---|---|
| 0 | The "since you last looked" line | Only on the open where it passed its gate | [explanations](explanations.md) |
| 1 | Overview: the header, then every other limit as a row, then `Forecast details` / `Reading details` | Always | [account summary](account-summary.md); the compact layout below |
| 2 | Codex notes card (Codex tab only) | On the low-allowance shape, or a null window without a monthly limit | This page, below |
| 3 | Recommendation | When the builder returns a sentence | This page, below |
| 3a | None: the Plan Check recommendation is part of the plan row below the limits, with no close mark | — | [Plan Check v2](plan-check-v2.md#implementation-status) (rulings 29 c and 37) |
| 4 | `Usage breakdown` disclosure, open by default | Always | [Usage breakdown](usage-breakdown.md); layout notes here |
| 5 | `Estimated token value` disclosure, closed by default | Always, every plan | Layout here; rows and note [estimated value](estimated-value.md#the-value-note) |
| 6 | Credits: `Usage credits` disclosure (Claude) or `Credits / spend` (Codex) | When the reading carries a credits object (Claude), or the Codex plan is `enterprise` | [Credits and monthly limits](credits-and-monthly-limits.md#the-usage-credits-card-claude) |
| 8 | The footer: `History ›` | Always | This page, below |

(`Packages/KvotarUI/Sources/KvotarUI/Views/ClaudePopoverContent.swift`,
`Packages/KvotarUI/Sources/KvotarUI/Views/CodexPopoverContent.swift`, `PopoverView`)

- **The recommendation sits high** — under the header, or under the Codex notes card when it
  shows. Reason: in a critical state the action is the second thing seen, not the last.
- **Credits come last.** For most users credits are off, the least important fact; urgency about
  money is carried by the menu-bar glyph and the verdict, wherever the card sits.
- **Absent means not applicable, not "no data".** The header and the two local sections always
  render, with `—` for a missing value; the other sections are omitted when they have nothing to
  say. The older "always show every core section" rule no longer holds.
- **Section titles are drawn in capitals** by `SectionCard`, whatever case the source string
  uses (`Usage credits` draws as `USAGE CREDITS`). Each card has 13 pt side and 10 pt vertical
  padding and a hairline under it, so the stack reads as one card. (`Packages/KvotarUI/Sources/KvotarUI/Views/Components.swift`)
- **The hover-card context is set per tab** (which tool, the window name, the freeze reason), so
  every explainable row resolves its card for the right tool (`ExplanationContext`).

## One scroll body and the height budget

- **One scroll view.** The content and the History footer scroll together; nothing scrolls inside
  anything else. The tab bar is pinned above it. The hover-card overlay rides inside the scroll
  view, so the wheel still reaches it and a card travels with the row it explains. Reason: beside
  the scroll view, the card swallowed the wheel and the popover stopped scrolling.
- **Hug, then cap.** The body takes its natural height while it fits, and is capped at the budget
  less the tab bar's height once it does not (`PopoverViewport.bodyHeight`). Before the content
  has measured itself, or with no budget at all (previews, snapshots, tests), no frame is applied.
- **Whole points.** The view rounds its own height up to the next whole point, top-aligned, so the
  spare fraction falls on the card below the content. Reason: a window's frame is whole points; at
  a fractional height the app window and its hosting view disagreed by half a point, AppKit resized
  the window on every pass, and the app ended at launch (first seen with Xcode 27.3).
- **The popover's budget** is the room between the menu-bar button's bottom edge and the bottom
  of the screen's visible area (which excludes the Dock), less a 16 pt margin for the arrow and
  shadow, and never below 240 pt (`PopoverViewport.availableHeight`, `bottomMargin`,
  `minimumHeight`). It is measured from the screen actually showing the popover, before every
  open and again when the display set changes while it is up. Reason: a state taller than the
  space under the menu bar made AppKit move the whole popover instead of letting it scroll.
  (`App/MenuBarController.swift`: `measurePopoverHeightBudget`)
- **The app window's budget** is its own screen's visible height, less its title bar and the same
  margin, never below the same floor and never unbounded (`PopoverViewport.windowAvailableHeight`).
  It is measured on every open, when the display set changes and when the window moves to another
  screen. Reason: an unbounded window on a
  short display would itself be unreachable. (`App/QuotaWindowController.swift`: `measureHeightBudget`)
- **Heights are measured with a background geometry reader** writing into the view's state.
  Reason: preference values do not cross a macOS scroll view.
- **`KVOTAR_MAX_POPOVER_HEIGHT`** forces the budget for diagnostics on a tall display. It is read
  once, never stored and never shown; there is no height setting. (`App/PopoverHeightOverride.swift`)

Tests: `PopoverViewportTests` (`testAvailableHeightIsTheRoomUnderTheStatusItem`,
`testAvailableHeightNeverFallsBelowTheFloor`, `testWindowBudgetAlwaysCaps`,
`testShortContentHugs`, `testLongContentIsCappedBelowTheTabBar`,
`testNoTabBarSpendsTheWholeBudget` and the rest), `AppViewModelViewportTests`,
`PopoverWholePointHeightTests`,
`PopoverCompositionSnapshots.testWriteConstrainedViewportSnapshots` (writes images only when
`KVOTAR_SNAPSHOT_DIR` is set).

## While it is open

- **Opening does not poll.** It refreshes the local daily report
  ([polling](polling.md#extra-polls)) and acknowledges the menu-bar reminders ([menu bar](menu-bar.md#acknowledgement)):
  a running weekly pulse stops, and the steady weekly slot stays. (`PollCoordinator.popoverOpened`)
- **The age stamps keep moving.** Each ordinary open re-renders both tools against the current
  time, and a 30-second timer does it again while the surface stays up, so a source tag ages and
  turns amber in place ([display semantics](display-semantics.md#fresh-and-stale)).
  (`QuotaSurfaceLifecycle.freshnessInterval`, `AppViewModel.refreshFreshness`)
- **Every open starts with the explanation layer closed** (no hover card, no pinned anatomy).

## The recommendation

A short piece of advice, one to three sentences, in a tinted box with a warning triangle: red tint for `danger`, amber for
`warning`. It answers "what should I do?" in the advice voice
([display semantics](display-semantics.md#voice)). A link may follow the sentence.
(`DisplayFormatter.recommendation`; `RecommendationSectionView`)

**When it shows.** The builder checks, in order, and the first match wins:

1. **Monthly near-cap** (monthly layout, at least 90 % used, not reached). Copy and link are on
   [credits and monthly limits](credits-and-monthly-limits.md#dots-the-menu-bar-and-the-strip).
2. **Claude, credits paying** (`charging`, defined on
   [credits and monthly limits](credits-and-monthly-limits.md#money-states-claude)): whatever
   the state.
3. **The state**, in the table below. Every other state — Elevated, Limit nearly spent, Limit
   ahead of pace, Healthy, Null window, Idle — has no box. Reason: the header already says what
   those mean; a weekly warning is said by the weekly leading the header (or its coloured row), a
   monthly one by the strip under the verdict, and a box repeating it would be a third copy of one
   fact.

| State or condition | Tool | Severity | Copy |
|---|---|---|---|
| Credits paying | Claude | — | No box since item 14: the overview leads with the charging lead (amount, cap, payer), which is what the box restated. The builder still composes `Operating on usage credits. …`; `claude()` drops it while the lead shows |
| At risk | both | danger | `Finish your current task and pause new prompts.` The stop and reset clocks are the verdict's (item 14) |
| Bad timing | both | danger | `With 13% left and 3h 25m until reset, you risk hitting the limit before your quota refreshes.` |
| Over quota | Codex | danger | `New Codex requests are blocked until the weekly resets.` The time to the reset is the verdict's, stated once (item 14) |
| Over quota, credits used earlier, now off | Claude | danger | `Credits were used earlier this window ($3.20 of $20.00 · last observed). New requests are now blocked.` The window's reset is the verdict's (item 14) |
| Over quota, no credits | Claude | danger | `New requests are blocked until the 5-hour window resets. Any task currently running can complete.` The time to the reset is the verdict's line 2, stated once (item 14) |
| Spend control, monthly layout | Codex | danger | `Monthly workspace limit reached. New requests are blocked until the limit resets Aug 1 — 16d away.` |
| Spend control with a monthly limit | Claude | danger | `Monthly spend limit reached — ask your workspace admin. Resets Aug 1.` |
| Spend control, otherwise | Codex (and, if reachable, Claude without a monthly limit) | danger | `Spend control limit reached. New Codex requests may be blocked until credits are replenished.` |
| Fast burn spike | Claude | warning | `2 subagents running on claude-sonnet-4-6 are driving fast usage. If unexpected, check Claude Code for a runaway tool loop.`; without both a subagent count and a model, `Usage is climbing quickly. If unexpected, check Claude Code for a runaway tool loop.` |
| Fast burn spike | Codex | warning | `Usage jumped +21% since the last check. If unexpected, check Codex for a runaway loop. At this pace the window exhausts in ~38m.` (the figure needs a jump of at least 20 points between the last two checks, the same test that raises the state; otherwise, while the warning is held after the jump, the first sentence reads `Usage jumped recently.`; the pace clause drops out when unknown. Tests `testCodexFastBurnFigureOnlyForAJump`, `testFastBurnDeltaNilOnAStalePair`, `testFastBurnDeltaReportsBelowThresholdRisesFaithfully`) |
| Off-machine burn | Claude | warning | `Claude Code is idle on this machine. Usage may be from Claude Desktop here, claude.ai, mobile, or Claude Code on another machine.` |
| Off-machine burn | Codex | warning | `Codex is idle on all local surfaces. Usage is likely from another machine or Codex Web. 13% left · resets at 4:10 pm.` (the last sentence needs the percent and the reset) |
| Multi-surface | Codex | warning | `Desktop and CLI are both active. Desktop is the primary driver at ~0.8% / min. At this combined pace the window exhausts in ~1h12m.` |

Figures above are invented. The rules behind the copy:

- **A block quotes the blocking limit's reset**, not the five-hour one, and names that limit:
  `the 5-hour window`, `the weekly`, `the monthly limit`, or `the window` for a primary that is
  not five hours wide or when no block episode names one ([state](state.md#blocks-are-episodes)).
  Reason: the five-hour reset frees nothing while a weekly holds.
- **Durations follow the distance:** a time to a reset is the spaced countdown below 48 hours
  (`7h 24m`, `48m`) and whole days spelled out and rounded up from 48 hours (`3 days`). The
  At-risk sentence keeps `[N] minutes`. A projected stop is an estimate, not a countdown, and
  follows the popover's estimate grammar ([compact layout](#the-compact-layout-item-14),
  *Estimates round by magnitude*): `exhausts in ~38m`, `in ~13h`, `around Dec 12`
  (`Fmt.estimatedStop`). The two Codex monthly sentences (reached, near-cap) count to a reset and
  use the compact `16d` (`40h` under two days; `Fmt.dayScale`). Notifications keep their own
  wording ([notifications](notifications.md)).
  ([display semantics](display-semantics.md#time-and-reset-wording))
- **Multi-surface names only the surfaces burning now** — a local event inside the idle gap
  [state](state.md#when-state-is-evaluated) uses — never `Unknown`, and all of them:
  two `are both active`, three or more `are all active`. The rate and pace sentences appear only
  when the primary's rate would print above `0.0` (at least 0.05 % a minute,
  `multiSurfaceMinNamedRate`). With fewer than two surfaces burning now (for example while the
  state is held), the box reads `Multiple Codex surfaces are active simultaneously.`
- **A missing input drops its clause; nothing is invented.**
- **The link is the near-cap link only:** `Manage in Claude web ↗` on Claude, `Request limit
  increase ↗` on Codex, shown when the monthly near-cap test holds.
- **[notifications](notifications.md) links here for this copy rather than restating it.**

Tests: `DisplayFormatterTests` (`testClaudeAtRiskHasRecommendation`,
`testAtRiskRecommendationWithClockTime`, `testBadTimingRecommendationFullSentence`,
`testOverQuotaCase1CreditsAccruing`, `testOverQuotaCase2LastObserved`,
`testOverQuotaCase3HardBlockCanComplete`, `testCodexOverQuotaCopy`,
`testClaudeFastBurnNamesSubagentsAndModel`, `testCodexFastBurnWithDeltaAndExhaustion`,
`testCodexOffMachineNamesPercentAndReset`, `testMultiSurfaceRecommendationNamesSurfaces`,
`testMultiSurfaceIdleDesktopIsNotNamed`, `testMultiSurfaceNeverNamesUnknown`,
`testMultiSurfaceDropsRateThatRoundsToZero`, `testMultiSurfaceThreeActiveAreAllNamed`,
`testHintCountdownBoundaryAt48Hours`, `testBlockBannerSpeaksInHoursBelow48h`,
`testBlockBannerNamesTheBlockingLimit`, `testAtRiskSpellsOutLongWindows`,
`testCodexOverQuotaSpellsOutLongWindows`, `testBadTimingUsesTheSameSpelledOutDayForm`),
`LongLimitSurfaceAgreementTests.testTheBlockHintQuotesTheBlockingLimitsReset`,
`testTheBlockBannerNamesTheWeeklyInHours`, `DisplayFormatterMonthlyTests.testMonthlyReachedPopover`.

## The Codex notes card

A plain card under the Codex header, in caption-size supporting text, holding up to two notes:

- **The tier note**, on the low-allowance shape ([state](state.md#what-is-not-inferred-from-incomplete-evidence))
  and nowhere else: `OpenAI doesn't publish this plan's Codex limit. In practice, one working
  session can use most of it.`, followed by the link `Upgrade plan ↗` to ChatGPT's pricing page.
  Reason: a percentage of a ceiling the provider will not state is unreadable without it, and a
  new user reaches a high percentage within minutes. It states an observation, not a number. It
  has no gate of its own beyond the shape, so it disappears by itself on an upgrade.
  (`CodexDisplayState.unpublishedLimitNote`, `upgradeLinkLabel`; tests
  `DisplayFormatterLowAllowanceTests.testTierNoteRendersVerbatimUnderTheHeader`,
  `testUpgradeLinkAccompaniesTheNote`, `testTierNoteAndLinkAreAbsentOffTheShape`,
  `testTierNoteAndLinkAreAbsentOnPlus`)
- **The null-window note**, when the Codex reading has no window
  ([quota readings](quota-readings.md#null-not-started-and-expired-windows)) and no monthly limit:
  `Account quota windows are null (healthy idle). Showing local token data.`
  (`DisplayFormatter.codex`; test `DisplayFormatterTests.testCodexNullWindow`)

It sits between the header and the recommendation because both notes describe the account's own
allowance, and a single-limit account draws no `OTHER LIMITS` to hang them under (Question 1).
Claude has no notes card.

## The local-activity sections

What the usage breakdown shows, in which period and with which cards, is
[usage breakdown's](usage-breakdown.md#the-section); its figures are
[local usage's](local-usage.md#todays-local-report). This section owns how it is drawn.
(`Packages/KvotarUI/Sources/KvotarUI/Model/LocalActivitySection.swift`,
`Packages/KvotarUI/Sources/KvotarUI/Views/Sections/LocalActivitySectionView.swift`)

**`USAGE BREAKDOWN · <PERIOD>`**, top to bottom:

1. The title row: title, help button (a card on every period), a week's compact dates and the
   chevron, on one line ([usage breakdown](usage-breakdown.md); item 14 hands-on review).
2. The period switch, a small segmented control, always drawn: a reading that offers only
   `Today` shows that one step.
3. In a period that has a split (Claude's weeks; Codex's `Last week` when OpenAI's finished
   week matches it, for a reading proven in this launch), the view switch `By product | By project`,
   the same segmented style. Its `By project` segment carries the `By project` card at its own
   place, on hover only: a click selects the project view and pins nothing. It is not drawn without a split
   or with the off switch off.

   **The product view** replaces everything below the switches: a bar against the whole weekly
   limit, one segment per product in the row's colour; the total `46% used` with
   `of the weekly limit` on the right (a saved split: `46% used · split as of Tue 10 Nov, 2:03 am`
   alone; a Codex finished week: `22% used` with `week ending 11 Nov` on the right); the column heading `Product` and `Weekly limit used` in the sub-heading style; and one
   row per product: a colour chip, the name and a whole percent. The colours come by row
   position from a fixed palette with none of the status colours. The bar and the total open the
   total's card; a row opens its card only when its value has one.

   **The project view** is the rows that follow. A known week with no split puts one muted line
   above it (`No product breakdown available for this week.`, `No saved breakdown for last
   week.`; Codex, `Last week` only: `No breakdown for last week.`). Codex's `This week` has no
   line.
4. The status line in place of the summary (`Loading local activity…`, the nothing-recorded line,
   `Local activity unavailable`), or the summary row `On this Mac` with
   `1.2M tokens · 3 sessions` (Codex: `threads`). After a failed refresh the dated line
   `As of 9:47 pm · couldn’t refresh` sits under the kept totals.
5. On `This month`, the muted `since the limit reset on 1 Nov` line, also when nothing was
   recorded on this Mac and only the Elsewhere estimate is drawn.
6. On `5-hour` and `Today`: Codex's app rows (two or more apps), styled like a project's model
   rows, then `Recent local rate` and `Cache hit`.
7. `PROJECTS · TOKENS` in the small-caps sub-heading style, then up to five projects: name (the
   full path in the tooltip), tokens, and on `5-hour` and `Today` their model rows indented
   beneath.
8. `N more projects ›` in action blue when projects are hidden: in every period, `Today`
   included, it opens the hidden rows in place and disappears. The expansion closes when the
   period changes.
9. The `Elsewhere` row, in the period whose window it measures: a small hatched chip, the label
   and the estimate (`≈4% of limit (est.)`, `≈$12.40 (est.)`, `—`).

The section has no source tag.

**The recency marker** `◷` sits beside at most one project and at most one app: the one with the
newest request in the period, and only on a shown row. It is neutral grey, never a status colour,
and VoiceOver reads it as `Most recently observed activity`. Reason: it means observed recency,
not a running process or editor focus.

**`Estimated token value`** is a disclosure, closed by default, subtitled
`Local usage at published API rates · USD`. Open, it shows the `Today`, `7-day` and `30-day` rows
and the value note under them, on every plan, whatever period the breakdown shows. What the rows
and the note say is [estimated value's](estimated-value.md#spans-and-where-each-figure-shows).

## The compact layout (item 14)

The maintainer approved the compact design on 2026-12-09. Section titles are sentence case in
primary ink, separated by fine dividers on the warm neutral palette, with a 14 pt inset.

- **Overview.** The caption (`Weekly quota left`) is the title above the hero number, the plan is
  quiet text at the right, the email under it. Under the verdict, every other limit is a row:
  label naming its window (`5-hour quota`, `Fable weekly quota`), value saying `left`, reset (and
  any state words) on a muted line beneath. A model window at its warning line or used up is a
  tinted row in its tone; a healthy one is quiet. A warned window reads before its healthy
  companion. These rows replace the `OTHER LIMITS` section and are visible with every disclosure
  closed. (`OverviewLimitsView` in `OtherLimitsSectionView.swift`.)
- **Forecast details / Reading details.** A closed disclosure at the foot of the overview, decided
  as one value by the formatter (`DetailsDisclosure`, `DisplayFormatter.detailsDisclosure`) from
  the verdict that was drawn, the selected limit, its published evidence and its freshness.
  - *Title.* `Forecast details` only where something is forecast: a runway, a pace, a monthly
    daily pace. `Reading details` for a block, a spend stop, a charging lead, a reached monthly,
    a condition (sign-in, reconnecting, idle, measuring) and any stale reading.
  - *Closed.* The reading's age once at the right (`35s ago`, amber when older than expected). A
    stale reading shows its as-of stamp there only when the verdict above does not already say
    when it last knew. Spoken: `Forecast details, Read 35s ago, collapsed`.
  - *Open.* Evidence in its own units — a monthly's `Daily pace` (`~166 credits/day`), `Used`
    (amount of cap) and `Resets` (date and time left); the leading limit's measured burn, only
    when it passes the display-evidence gate (a separately measured hourly monthly rate keeps its
    own units); the verdict's inputs with the raw rate row removed, so a rate is printed once or
    not at all; then the technical source line. The closed age steps aside when open.
  - *Evidence.* An exhaustion runway states how far short of the reset it falls
    (`Short of the reset by ~1h40m`). The weekly anatomy reads the same assessment the headline
    was chosen from, so a reopen as the calendar catches up cannot contradict a retained verdict.
    A weekly block states its real cause — the whole allowance used — not the 90 % line.
- **Charging lead.** While credits are confirmed paying on a fresh reading the overview opens on
  `Usage credits · Charging now`, the amount used this month, the cap, who pays, and the cap's
  reset where known (`ChargingLead`). The spent quota follows as a row with its reset; other rows
  say `Included usage resumes at the weekly reset` instead of `blocked`. A spent cap, credits off,
  armed credits, a prepaid balance alone and any stale or historical reading keep the quota lead.
  The lead and the menu bar's currency slot read one decision (`DisplayFormatter.confirmsCharging`)
  on the effective reading: a spent window past its reset no longer confirms charging, and a
  historical reading (the Claude app source stopped) takes the bar's slot back at once
  (`ToolMenuBarDisplay.chargingUnderlay`, `AppViewModel.retainedMenu`). Past any window's reset
  the whole live presentation — the bar, its glyph (the reset bypasses the hold) and spoken label,
  the popover's verdict, recommendation and credit status — is re-read from the windows still in
  force and the engine's own classifier (`AppViewModel.effectiveLive`), at the latest render's
  time; a historical reading keeps its own policy. A missing amount reads
  `Amount not reported` — with the reported cap — on the lead and in the credit details alike.
- **Disclosures.** `Usage breakdown` opens expanded; `Token details` (recent local rate, cache
  hit), `Estimated token value` and `Forecast details` start closed. The Claude credits card is a
  disclosure titled `Usage credits · <status>` (`Usage credit details` while charging, since the
  lead already says it) that keeps a reported prepaid balance visible while closed and spoken
  (`Usage credits · Off, Prepaid $30.24`). It opens by default only when credits are on **and
  about to pay** — a crossing forecast before the reset on a fresh reading
  (`CreditsCardSection.aboutToPay`); a calm enabled meter stays closed. Open or closed is
  transient view state, reset with the tab; nothing is stored.
- **Header rows and help.** The whole disclosure row — title, trailing fact, chevron — toggles on
  click and from the keyboard; its title and subtitle take the free width first. Where a section
  title has an explanation (`Usage breakdown`), a small info button beside it shows the card on
  hover and pins it on click or by its accessibility action (`About Usage breakdown`). Every
  explained element also offers `Show explanation` as an accessibility action. Spoken strings
  live in `CompactSpoken`.
- **Estimates round by magnitude** (hands-on review, 2026-12-09). An estimated runway or stop in
  the popover — verdict, Forecast details, credits sub-line, advice, and the monthly forecast on
  its verdict, meta line and strip — keeps hours and minutes under 6 h (`~1h56m`, `~38m`), is
  whole hours from 6 h to under 48 h (`~13h`), and from 48 h is the stop's date
  (`around Dec 12`) or whole days for a span (`about 3 days`), one approximate marker each
  (`Fmt.estimatedSpan`, `approxSpan`, `estimatedStop`). A monthly that runs out early reads
  `At this pace, runs out around Jul 18 — about 14 days before reset`; its lead before the reset
  is a span with its own marker. A line 1 that names the stop's date drops line 2's `stops`
  clock. Reset clocks, countdowns, the menu bar (`◔~5d`), notifications (`~11 min`) and the
  forecast's own minutes are unchanged.
- **A calm week with a short-term projection** (hands-on review). When the hero is a long primary
  (a weekly-only plan's seven-day week) whose own weekly assessment is calm, the verdict would be
  green and the recent burn still projects exhaustion before the reset, the overview has no
  verdict line: the percentage and `Resets Dec 16` once. Forecast details keeps the evidence
  (weekly used, week elapsed, weekly reset) and `At the recent usage rate, quota could run out
  around Dec 12.` (`calmWeekProjectedRunway`, `HeaderSection.projection`). A runway short enough
  for the menu bar's `◔` slot is never quietened; amber and red weekly warnings, blocks, charging
  and stale readings keep their own lines.
- **One model, one amount.** A project with a single model whose amount is the project's own
  keeps the model's name and drops the repeated figure.
- **Segmented choices.** The period and `By product | By project` switches are buttons on a
  recessed track; the selected one is medium gray with white text (`CompactSegments`).

Tests: `DisplayFormatterLocalActivityTests`, `DisplayFormatterElsewhereRowTests`,
`UsageBreakdownPeriodsTests`, `UsageBreakdownOverflowTests`, `AppViewModelUsageBreakdownTests`.

## Links to History

The footer is the popover's one link to History. It closes the active surface (popover or app
window) before History opens, after reading where that surface is: History opens against it
([where it opens](history.md#opening-and-living)). (`App/AppDelegate.swift`: `viewModel.onOpenHistory`)

- **The footer** is one band on the chrome band, in supporting text: `History ›`, the word from
  `DisplayFormatter.historyLinkLabel` and one chevron drawn by the view, one button with its own
  hit and hover area, darker blue under the pointer (`PopoverFooterView`). It sits inside the
  scroll body, also on the loading and idle cards, and not under a setup card or the welcome. It
  opens the History page, from closed on `30 days`, as the menu item does; an open History is
  raised with its period kept (`AppViewModel.openHistory`;
  `HistoryWindowController.show`). The footer holds no Plan Check link: the plan row below the
  limits opens Plan Check on that tool's page when the window is closed; an open or minimised
  window is brought forward as it is ([Plan Check v2](plan-check-v2.md#implementation-status),
  ruling 37).
- **`N more projects ›`** opens nothing: on every period, `Today` included, it expands the list in
  place ([Usage breakdown](usage-breakdown.md#by-project)).

What History shows is the [History window](history.md#the-page)'s.

## Palette

The popover uses its own reviewed light and dark palette; each token is a dynamic colour that
follows the Mac's appearance, with no appearance setting. What the status hues mean is
[display semantics'](display-semantics.md#colours). (`Packages/KvotarUI/Sources/KvotarUI/Views/Theme.swift`)

| Group | Tokens | Used for |
|---|---|---|
| Surfaces | `card`, `sectionFill`, `border`, `borderLight`, `hoverFill`, `rowHighlight`, `tabUnderline`, `meterTrack` | Base, chrome band (tab bar, footer), dividers, hover, the `OTHER LIMITS` row the long-limit strip is about, the active tab's underline, the meter track |
| Text | `textPrimary`, `textSecondary`, `textTertiary` | Primary, supporting, provenance |
| Status hues | `green`, `amber`, `red`, `blue`, `blueHover`, `grey` | Status text and dots; blue is action and information (links) |
| Tints | `greenBg`, `amberBg`, `redBg`, `blueBg` | Recommendation boxes and other status-tinted fills |
| Badge | `badgeText`, `badgeFill` | The neutral plan badge |

- **The chrome band takes supporting text, not tertiary.** Tertiary reads too faint on
  `sectionFill`, so the inactive tab labels and the footer use `textSecondary`.
- **Each tint is the strongest tint of its hue that still keeps that hue's text readable,** and the
  recommendation box gets its edge from a hairline in the severity hue rather than a darker fill.
- **Contrast is a test, not a review.** `ThemeContrastTests` resolves every token in both
  appearances and checks 4.5:1 for text (`testBodyTextOnThePopoverBase`,
  `testChromeBandTextIsSupportingNotTertiary`, `testEachTintCarriesItsOwnText`,
  `testTabUnderlineIsNeutralAndVisible`, `testEveryTokenResolvesDifferentlyInDarkMode` and the
  rest). Change a fill and its text together.
- The menu bar uses system colours instead; History has its own palette (`HistoryTheme`, and the
  page's fixed dark `HistoryPageTheme`).

## The glance row

Each ordinary open, on either surface, writes one `popover_opens` row once the default tab is
chosen: the time, the tab shown, and per tool the state and the primary window's used percent as
the render showed it (after expired windows are dropped). The used percent is the primary's even
when the header names another limit, so the column keeps one meaning. A setup card writes none. A
failed write is logged and never blocks the open. The app never reads the table back; the CLI's
starter queries do. Retention is [storage's](storage.md#tables-by-purpose).
(`AppViewModel.glance`; `App/AppDelegate.swift`: `lifecycle.onOpen`; `SQLiteStore.writePopoverOpen`;
tests `AppViewModelGlanceTests`, `SQLiteStoreDiscontinuityTests`)

## Never built

- **Highlighting the section a notification was about.** The record listed, per notification, the
  sections to highlight when the popover opened from it. Nothing was built: an open carries only
  "default tab" or "setup card for a tool" (`QuotaDestination`), and a notification's open is an
  ordinary open. [notifications](notifications.md) links here for this.
- **A footer with a Settings gear, a pause switch and Quit.** Rejected
  ([menu actions](menu-actions.md#rejected-alternatives)).
- **A Settings window.** Not built yet; it remains planned future work with no release target,
  and settings available today live in the right-click menu
  ([product scope, Decided 1](product-scope.md#decided)).
- **A "window has reset, full quota available" recommendation.** Listed in the record; no state
  or copy produces it.

## Rejected alternatives

- **The inactive tab's percentage beside its dot.** Removed: two numbers on one strip compared
  limits that are not comparable.
- **An `auto` marker on the tab the default rule picked.** It restated the choice and, after a
  manual switch, sat on the other tab claiming something untrue.
- **A fixed popover height.** It left short states with a large empty area.
- **Nested scrolling** (for example a projects list that scrolls on its own). One body scrolls.
- **Releasing a hover card when its row scrolls out of view.** Dropped once the card moved inside
  the scroll body: a card glued to its row cannot be left behind.
- **An appearance picker.** The popover follows the Mac.
- **A weekly-elevated recommendation.** Retired with that state; a weekly that owns the menu-bar
  warning now leads the header ([account summary](account-summary.md#which-limit-is-the-hero)).
- **Always showing every core section with dashes.** A dogfooding rule (absence meant a bug); the
  current order shows a section only when it has something to say, except the header and the two
  local sections.

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| More dead builders and components | `quotaRows`, `quotaRowLabel` and `windowAccountingRows` are the [display semantics](display-semantics.md#known-gaps) row "Dead builders". Besides those, `offMachineLive` (pinned by `DisplayFormatterTests`), `modelRows`, `modelTokenSum` and `totalTokens` in `DisplayFormatter` have no production caller, and `PillView` and `SectionCard`'s `accent` have none either | Decided 2: delete them with the display-semantics row's builders, and the tests that pin only them, after moving any rule those tests still guard to the current builders |
| Codex content comment | `CodexPopoverContent` says the recommendation sits directly under the header; on Codex the notes card can sit between | Fix with Question 1's answer |
| Two recommendation arms ignore staleness | The monthly near-cap box and the Claude credits-paying box are checked before the state and read the stale reading as if current; every other state-driven box goes, because a stale reading is Idle unless a block survives ([state](state.md#what-is-not-inferred-from-incomplete-evidence)) | Decide whether a stale reading may show them; if not, skip both arms while stale, with a test |
| Generic spend-control box names Codex | Claude in Spend control with no monthly limit falls through to `Spend control limit reached. New Codex requests may be blocked …`. The code comment says Claude reaches Spend control only with a monthly limit, so it may be unreachable | Give that arm a tool-neutral sentence, or assert it unreachable in a test |
| Tab-bar height survives the tab bar | The cap subtracts the last measured tab-bar height even after the bar disappears (the second tool goes undetected, or a setup card or the welcome replaces the tabs), so the body is capped that much short. Untested | Reset the measured height when the tab bar is not drawn |
| Null-window note says "null" | `Account quota windows are null (healthy idle).` puts an internal word in user copy | Reword in plain language, for example "No quota window is open right now." |
| `.info` box never produced | `RecommendationSectionView` has an info icon and `HintSeverity.info` a blue tint, but the builder returns only `danger` and `warning`. The `info` comment names null-window and credits cases that are drawn elsewhere | Keep for the credits card's sub-line (which uses it) and say so in the comment |
| Glance comment | `SQLiteStore+Discontinuities.swift` says `popover_opens` is read only by the History window; nothing in the app reads it | Fix the comment with the next change to that file |

## Code and tests

- Frame: `Packages/KvotarUI/Sources/KvotarUI/Views/PopoverView.swift` (`PopoverView`, `width`,
  `scrollingBody`, `tabBar`, `PopoverFooterView`); `PlanCheckLineView.swift`; `ClaudePopoverContent.swift`,
  `CodexPopoverContent.swift`; `StatusCards.swift`; `WelcomeView.swift`.
- State and tabs: `Packages/KvotarUI/Sources/KvotarUI/ViewModel/AppViewModel.swift`
  (`detectedTools`, `bothUndetected`, `transientSetupTool`, `selectDefaultTab`, `selectTab`,
  `openSetup`, `openHistory`, `popoverMaxHeight`, `glance`);
  `Packages/KvotarUI/Sources/KvotarUI/Model/PopoverDisplay.swift` (`PopoverPhase`, `HintSeverity`,
  `ClaudeDisplayState`, `CodexDisplayState`).
- Builders: `DisplayFormatter.claude`, `codex`, `phase(for:)`, `recommendation` in
  `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter.swift`;
  `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+LocalActivity.swift`
  (`localActivitySection`).
- Sizing: `Packages/KvotarUI/Sources/KvotarUI/Model/PopoverViewport.swift`;
  `App/PopoverHeightOverride.swift`; `App/MenuBarController.swift`; `App/QuotaWindowController.swift`.
- Look: `Packages/KvotarUI/Sources/KvotarUI/Views/Theme.swift`, `Components.swift`,
  `Packages/KvotarUI/Sources/KvotarUI/Views/Sections/RecommendationSectionView.swift`,
  `LocalActivitySectionView.swift`.
- Tests: `AppViewModelTests` (default tab, detection, setup), `PopoverViewportTests`,
  `AppViewModelViewportTests`, `PopoverWholePointHeightTests`, `AppViewModelGlanceTests`,
  `DisplayFormatterLocalActivityTests`, `DisplayFormatterLowAllowanceTests`, the recommendation
  tests in `DisplayFormatterTests`, `ThemeContrastTests`,
  `AppTests/QuotaSurfacePresenterTests.swift`; env-gated `PopoverCompositionSnapshots`
  (`KVOTAR_SNAPSHOT_DIR`).
