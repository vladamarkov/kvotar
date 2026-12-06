---
summary: What Kvotar is and is not, the two tools and the account kinds it covers, the few terms every other page assumes, and where to read next. A map, not a second README.
read_when: Starting on Kvotar for the first time, proposing a new tool, platform or kind of usage to cover, changing the Tool enum or ProductIdentity's name, tagline or description sentence, or deciding which page or overview owns a question.
---

# Product scope

## Questions for owner

None.

## Decided

The maintainer ruled on this on 2026-10-04 (STEP_248, corrected in STEP_253 and STEP_254). The
code does not follow it yet; its row in *Known gaps* below names the change.

1. **Settings available today live in the right-click menu. A separate Settings window remains
   planned future work, with no release target assigned.** Reason: one place for settings is
   enough until that window is built; it was never cancelled. Separately, the
   [first-run window](first-run-window.md) page keeps the notification switches in the right-click
   menu. Today four code comments still promise the window for "Step 30", a step that shipped
   without one.

## About this page

This page says what Kvotar covers and points to the page that owns each detail. It replaces the
private Implementation Baseline §1 (purpose), §2 (source-of-truth order), §3 (locked scope) and the
parts of §4 (terminology) that quota-readings does not already own. Which document wins is now in
[the spec index](INDEX.md). Change this page in the same commit as the code it describes.

## What Kvotar is

A native macOS menu-bar app that shows how much of your Claude and Codex quota is left, how
fast it is going, and whether it lasts until the reset. It calls itself *Claude Code and Codex
capacity intelligence* (`ProductIdentity.tagline`, shown in the right-click menu and the About
panel).

What it does and what "local" means: [README.md](../../README.md). Scope going forward:
[VISION.md](../../VISION.md). Code layout: [ARCHITECTURE.md](../../ARCHITECTURE.md).

It shows one live account per tool and remembers the others it has seen
([decision 0006](../decisions/0006-accounts.md)). Both tools name their account: a Codex account is
one login in one workspace, a Claude account one login in one organisation. Kvotar follows a
switch in either tool without a restart.

It ships the menu bar and popover, notifications, the History window, the
[first-run window](first-run-window.md), the right-click menu (which holds the settings available today; a separate Settings window is planned future work, Decided 1), the
`kvotar` command-line tool and one local database ([storage](storage.md)).

The Claude app can supply account quota after an explicit connection when no Claude Code credential
exists ([credentials](credentials.md#the-claude-app-connection), issue #26). Its chat usage has no
local session-log attribution and remains Elsewhere.

## What Kvotar is not

Beyond the limits README and VISION state (two tools, macOS 14 or newer, no telemetry, and no cloud
sync or Kvotar server receiving your usage, for now), three rules shape every page:

| Not | Why |
|---|---|
| A tracker of API-key or gateway billing | Quota comes from each tool's subscription sign-in |
| A multi-account or team view | One live account per tool, the one it is signed in to now; the others are remembered with their own history but shown nowhere yet. A Team, Business or Enterprise seat is one person's seat (`App/AppDelegate.swift`) |
| Something that acts for you | It never pauses, stops or changes a session; the user decides when to push or pace ([VISION.md](../../VISION.md)) |

What Kvotar never does with credentials and content is the four safety rules in
[AGENTS.md](../../AGENTS.md#the-four-safety-rules), each with its record in
[docs/decisions/](../decisions/).

## The two tools

Kvotar knows exactly two tools, `Tool.claude` and `Tool.codex`; the raw values are stored in the
database's `tool` columns. (`Packages/KvotarCore/Sources/KvotarCore/Tool.swift`)

| Tool | Menu-bar prefix | Popover tab | Quota and its reading | Credential |
|---|---|---|---|---|
| Claude | `CL` | Claude | [Claude account](claude-account.md) | [credentials](credentials.md) |
| Codex | `CX` | Codex | [Codex account](codex-account.md) | [credentials](credentials.md) |

Each tool has its own [polls](polling.md) and [state](state.md). A tool that is
[not detected](state.md#what-is-not-inferred-from-incomplete-evidence) shows a setup prompt
instead (`DetectionStatus.classify`; [first-run window](first-run-window.md)).

## Account kinds

| Tool | Kinds covered |
|---|---|
| Claude | Pro, Max, Team, Enterprise |
| Codex | Free, Go, Plus, Pro, Business, Enterprise |

Accounts differ in shape: windows, monthly limits, credits. No window rule branches on the plan name
([quota readings](quota-readings.md)); the one carve-out is the Codex low-allowance shape for Free
and Go ([state](state.md)).

How each kind is recognized and labelled is on the account pages; a Claude Team seat's label is a
Known gap on [Claude account](claude-account.md#known-gaps). Monthly limits and credits: the
[credits and monthly limits](credits-and-monthly-limits.md) page.

## Terms a newcomer needs

Most terms live on the shared pages: reading, window, reset, used percent, stale in
[quota readings](quota-readings.md#the-vocabulary); state and severity in [state](state.md);
percent left in [display semantics](display-semantics.md); poll, refusal and hold in
[polling](polling.md#terms-used-here). Only these are defined here:

| Term | Meaning |
|---|---|
| **Tool** | Claude or Codex: one of the two `Tool` cases |
| **Login** | The person signed in to a tool: one email, one user id |
| **Workspace** | What a login works under: personal, or a Business organisation. One login can hold several |
| **Account** | One login in one workspace (Codex) or organisation (Claude). It has the quota, and Kvotar keeps history for it. The live account is the one the tool is signed in to now; Kvotar remembers the others by a digest ([decision 0006](../decisions/0006-accounts.md)). Kvotar has no account of its own |
| **Plan** | A property of an account (`pro`, `team`, …). It can change without the account changing; a change of login or workspace is an account switch, not a plan change |
| **Surface** | A local app that spends a tool's quota on this Mac. Claude has one, Claude Code. Codex has `Desktop`, `CLI` and `IDE extension`; an unmapped one is `Unknown`. (`CodexSurface.bucket`; `SurfaceWorkSplit.claudeMainAgent`) |
| **Local activity** | Token use read from a tool's own session logs on this Mac (with Codex's local metadata). Kvotar does not decode or store message, prompt, or code content; it scans raw error-flagged lines for quota markers. Owned by [local usage](local-usage.md) |
| **Elsewhere** | Quota use no local activity on this Mac explains: Claude Desktop chat (no session log), the web, a phone, another computer. Estimated, not measured. The popover header says `Not seen locally`; identifiers say `offMachine` |
| **Est. token value** | What local tokens would cost at published API prices. An estimate, never "cost" ([estimated value](estimated-value.md)) |

The naming rules for code and copy are in [PATTERNS.md — Naming
conventions](../../PATTERNS.md#naming-conventions-baseline-4). Window names belong to
[quota readings](quota-readings.md), which wins where the PATTERNS table differs.

## Rejected alternatives

From the private scope record; reopening any needs the maintainer's approval: more tools (Cursor,
Copilot, Windsurf); API or gateway usage; several accounts per tool side by side with live numbers; telling editor hosts apart
beyond `IDE extension`; syncing session logs between machines; a dashboard, a team view, automatic
intervention or blocking.

## Known gaps

| Gap | Today | Proposed |
|---|---|---|
| Comments promise the window for "Step 30" | `MenuBarController`, `AppDelegate`, `AppViewModel` and `MenuBarDisplay` say Step 30's settings window absorbs the display picker; Step 30 shipped without one | Replace the obsolete "Step 30" promise: settings available today live in the right-click menu; a separate Settings window remains planned future work, with no release target assigned (Decided 1) |
| PATTERNS naming table fixes window names | Fixed `5-hour` and `Weekly`; quota-readings names windows from their width | Point the two PATTERNS rows at quota-readings |
| Only the live account is shown | Remembered accounts have their own history, shown nowhere; nothing says another account was used ([decision 0006](../decisions/0006-accounts.md)) | Proposals, each its own decision: a History account picker, a "last seen" line for an inactive account, a way to forget an account; live reading of the other workspace under the same login |
| A Claude switch is tested with synthetic data only | The maintainer has one Claude organisation, so a real Claude account switch has not been seen ([decision 0006](../decisions/0006-accounts.md)) | Check on a real second organisation when one is available |
| `off-machine` in shipped copy | The since-last-look line says `+N% off-machine` (`DeltaLine.swift`); PATTERNS bans it | Say `elsewhere` ([explanations Decided 2](explanations.md#decided)) |
| "Elsewhere" names a header fact that is to go | *Terms a newcomer needs* says the popover header says `Not seen locally` | Ruled 2026-12-06, not built: the estimate is shown as the `Elsewhere` row of the usage breakdown section ([usage breakdown](usage-breakdown.md#the-elsewhere-row)). Its step D |

## Code and test pointers

- `Packages/KvotarCore/Sources/KvotarCore/Tool.swift`: `Tool`, `menuBarPrefix`, `tabLabel`. Test:
  `AppViewModelTests` (rendered `CL` / `CX` lines).
- `Packages/KvotarCore/Sources/KvotarCore/ProductIdentity.swift`: `productName`, `tagline`,
  `descriptionSentence` (file locations and the former name: [storage](storage.md)). Test:
  `ProductIdentityTests`.
- `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift`: `DetectionStatus.classify`.
  Test: `DetectionStatusTests`.
- `Packages/KvotarCore/Sources/KvotarCore/Attribution/CodexSurface.swift`: the Codex surfaces.
- `Packages/KvotarCore/Sources/KvotarCore/Accounts/AccountKey.swift`: the account key. Test:
  `AccountKeyTests`.
