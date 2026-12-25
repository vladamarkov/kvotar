import Foundation
import KvotarCore

/// The explanation-layer element IDs (UI Spec Part 3 §5.2 — REV-67/D-72, STEP_111; extended to 21 by
/// REV-75/D-89, STEP_128). Stable across tabs: the *label* an element carries differs per tool and
/// per layout, the ID does not. A row or header element that carries one of these becomes a hover
/// card target; everything else is inert.
///
/// **Append-only.** `specID` is the case's index in `allCases`, so inserting anywhere but the end
/// renumbers every later element and breaks the §5.2 table and its fixture test at once.
public enum ExplanationElement: String, CaseIterable, Sendable, Hashable {
    /// E-01 — the primary window row (`5-hour used`, or width-named per D-58) and the D-58 caption.
    case primaryWindow
    /// E-02 — the secondary window row (`Weekly used`).
    case secondaryWindow
    /// E-03 — the primary reset row (`Resets at` / `Resets in`); `Weekly resets` is E-14.
    case reset
    /// E-04 — the header hero `%` on a windowed layout; the monthly layout's hero is E-15.
    case heroPercent
    /// E-05 — the burn card's primary line (`[pill] [%/min]`, or `[%/hr]` on a window a day or
    /// wider — REV-74/D-83). The monthly layout's spend rate is E-21.
    case burn
    /// E-06 — Codex's local-app rows in the Usage breakdown section's project view, on `5-hour`
    /// and `Today` (STEP_197). Was the burn card's `Local source` row until D-67 deleted that
    /// card, leaving this element inert.
    case localSource
    /// E-07 — the `Elsewhere` row of the project view when it carries the window estimate, with
    /// its `—` form (the monthly amount is E-19). The identifier keeps the old word.
    case offMachine
    /// E-08 — verdict line 2. **No fixed card** (REV-75/D-90): the concept changes with the
    /// verdict family, so `card(.verdictDetail)` is nil and the per-family cards land in
    /// STEP_130. Until then the detail line is inert — a nil body makes `.explainable` a no-op.
    case verdictDetail
    /// E-09 — a source tag (`Source: … · exact · 12s ago`, `Total: … (exact) · est. from JSONL`).
    /// The one **state-aware** entry — see `ExplanationRegistry.sourceTagCard`.
    case sourceTag
    /// E-10 — the `This window` / `Last window` / `Today` row of "What it's worth" (title inert).
    case estTokenValue
    /// E-11 — the `Cache hit` row.
    case cacheHit
    /// E-12 — the `Usage credits` row (§2.4a, Claude Pro/Max only).
    case usageCredits
    /// E-13 — the `7-day` and `30-day` rows of "What it's worth" (split out of E-10 in dogfood).
    case rollingHorizons
    /// E-14 — the `Weekly resets` row (split out of E-03 in dogfood).
    case weeklyReset
    /// E-15 — the Enterprise monthly `Used` row **and the monthly-layout hero**, which reads a
    /// money/credit figure rather than E-04's window percent (REV-75/D-89).
    case monthlyUsed
    /// E-16 — the Enterprise monthly `Pace` row.
    case monthlyPace
    /// E-17 — the Enterprise monthly `Resets` row.
    case monthlyReset
    /// E-18 — the monthly attribution split's `This machine` row (REV-47/D-42).
    case thisMachine
    /// E-19 — the `Elsewhere` row of the project view on `This month`, carrying the monthly
    /// split's amount.
    case monthlyOffMachine
    /// E-20 — the monthly split's `Unattributed` row (the residual, hidden at zero).
    case unattributed
    /// E-21 — the burn line on the monthly layout (`~$4.10/hr` / `~14 credits/hr`) — a different
    /// concept from E-05's percent-per-window rate.
    case spendRate
    /// E-22 — a model-scoped limit row (`Fable used`, STEP_134/D-94; since STEP_176 also the
    /// Codex model windows in Other Limits and a model-window hero). The `<model> resets` row
    /// beside the Claude row stays inert — the two resets are one boundary in every capture, so
    /// that row is an exception, not a concept.
    case scopedLimit
    /// E-23 — the project view's summary line, `On this Mac`. What the figures are and what the
    /// session files cannot see; its live line dates the newest request in the period.
    case localActivity
    /// E-24 — the neutral clock beside a project name (STEP_178 — REV-92 §3): *latest observed
    /// usage*, never foreground editor focus and never a running process.
    case projectRecency
    /// E-25 — the Usage breakdown section's title, the one explainable section title. **No
    /// fixed cell**, like E-08: the whole card depends on the period (`·today`, `·fiveHour`,
    /// `·thisMonth`), and the title is inert on every other period.
    case breakdownTitle
    /// E-26 — the project view's `PROJECTS · TOKENS` heading, and the `By project` button of the
    /// view switch.
    case byProject
    /// E-27 — the product view's bar and total. **No fixed cell**, like E-25: the whole card is
    /// the split's (`·live`, `·savedOpen`, `·savedClosed`, `·savedClosedNoMeter`, and Codex's
    /// `·codexWeek`).
    case productTotal
    /// E-28 — a coding-agent product row (`Claude Code`; Codex CLI, desktop and exec). Whole
    /// card `·agent`, filled with the row's name.
    case productAgent
    /// E-29 — a Claude product row reading `<1%` for a reported zero beside a usage share above
    /// zero. Whole card `·lessThanOne`, with both figures.
    case productLessThanOne
    /// E-30 — a product row reading `— not reported`. Whole card `·notReported`.
    case productNotReported
    /// E-31 — the `By product` button of the view switch, on hover only, like E-26's button.
    case byProduct

    /// The spec's row ID (`E-01` …), for tests and logs.
    public var specID: String {
        let index = ExplanationElement.allCases.firstIndex(of: self)! + 1
        return String(format: "E-%02d", index)
    }
}

/// The freeze reason a source-tag card may name (UI Spec Part 3 §5.2 rule 4). Exactly the two
/// reasons the verdict already puts into words — D-33 "Reconnecting…" (a rate-limited freeze) and
/// D-38 "sign-in expired" (an expired Claude credential) — so the card can never say anything the
/// verdict line would not. Set by `DisplayFormatter` from the same `AdapterHealth` fork.
public enum SourceFreeze: Sendable, Equatable {
    case reconnecting
    case signInExpired
    case claudeAppExpired
}

/// Which live line an element is showing (UI Spec Part 3 §5.2 rule 4 — REV-75/D-88, STEP_130).
/// The raw value is the spec row's suffix: a row `E-02·weeklyTighter` is this element's
/// `.weeklyTighter` template. `live` is the single-line case; everything else names a state.
///
/// The E-08 cases (`resetsFirst` … `monthlyRunsOut`) are the **verdict families** of D-90, whose
/// rows are whole cards rather than trailing lines. They are `LiveVariant` cases and not
/// `VerdictFamily` ones because the two do not line up: `VerdictFamily.held` shares the
/// `resetsFirst` card, `.overQuota` splits into `overQuota` / `onCredits`, and `.monthly` splits
/// into `monthlyOnPace` / `monthlyRunsOut`. The formatter picks the variant at the branch that
/// already knows which case it is, so nothing has to be mapped back out of a coarser family.
public enum LiveVariant: String, CaseIterable, Sendable {
    case live, notStarted                       // E-01, E-07, E-23
    case unknown                                // E-07: the whole card of the `—` form
    case today, fiveHour, thisMonth             // E-25: the whole title card per period
    case primaryTighter, weeklyTighter          // E-02
    /// The long-limit tiers (REV-96 §3.9 — STEP_194). E-02 on the weekly, E-15/E-16 on the
    /// monthly meter: one variant per tier that has something to say, so the card explains the
    /// verdict the strip and the row are already showing rather than restating which window is
    /// tighter. `.onPace` has no variant — a card that says "nothing is wrong" is a card nobody
    /// opened for a reason.
    case aheadOfPace, nearlySpent
    case runway, pace                           // E-04 (`remaining` retired — REV-77 rule 8)
    case resetsFirst, exhaustion, nothingBurning, measuring, weeklyElevated,
         overQuota, onCredits, monthlyOnPace, monthlyRunsOut     // E-08 (D-90)
    case on, off, orgManaged                    // E-12 (`orgManaged` — REV-102, STEP_220)
    // E-27 (`live` above is the live split's card): the saved split's cards, the closed week's
    // without its meter sentence when no last reading is known.
    case savedOpen, savedClosed, savedClosedNoMeter
    /// E-27 for a Codex finished week from OpenAI's weekly history.
    case codexWeek
    case agent                                  // E-28
    case lessThanOne                            // E-29
    case notReported                            // E-30
}

/// Why a live line was not shown. **Diagnostics only** — the view never reads it; it exists so
/// `explanation-snapshot.json` can say "dropped: noBurn" instead of leaving a silent gap
/// (REV-75/D-93, STEP_133). Rule 4 is that the card shows its concept text alone: never a
/// placeholder, never a dash.
public enum LiveDropReason: String, Sendable {
    case noTemplate       // the spec cell for this (element, variant, tool) reads "—"
    case noWindow, noReset, noBurn, noRunway, noPace, noSecondary
    case noAttribution, noBalance
    case stale, monthlyLayout, placeholderHero
}

/// A card's live line as the formatter resolved it. `nil` (the absence of this value) means the
/// element has no live line at all on this render — an inert target — which is a different fact
/// from `.dropped`, and STEP_133 records only the latter.
public enum ExplanationLive: Sendable, Equatable {
    case shown(String)
    case dropped(LiveDropReason)

    /// What the view renders — `nil` on a drop.
    public var text: String? {
        if case .shown(let line) = self { return line }
        return nil
    }
}

/// The explanation registry as data (UI Spec Part 3 §5.2, D-72). One entry per element, one copy
/// column per tool (D-11); a `nil` cell means the element is inert on that tab. **Copy is the spec's,
/// byte for byte** — `ExplanationRegistryTests` reads the §5.2 table out of the UI Spec and asserts
/// equality — and it is a *dictionary*: concept cards do not change with state. The one exception is
/// the source-tag card, assembled per rule 4 from what the tag is currently showing.
///
/// **Voice is verdict tier since REV-75/D-87 (STEP_128)** — rule 7: one idea per sentence, "you /
/// your" where natural, and never "we"; the app has no first person.
///
/// Rendered as inline markdown (`**bold lead.**`, `*emphasis*`, `` `~` ``) by `ExplanationCardView`,
/// exactly as the anatomy's flip line already is.
public enum ExplanationRegistry {

    // MARK: Concept cards (rules 1–3, 5, 7)

    /// The local-activity card's last sentence for an identified account: the figures are that
    /// account's sessions, and for the first account also the sessions that name none (decision
    /// record 0006), so the sentence names the grouping, not who started each session.
    public static func accountGroupingSentence(tool: Tool) -> String {
        switch tool {
        case .claude: return "Activity is grouped by Claude account."
        case .codex: return "Activity is grouped by Codex account."
        }
    }

    /// The card for `element` on `tool`, or `nil` where the spec cell reads "—" (inert) and for
    /// E-08, which has no fixed cell (D-90). `grain` is the D-58 window-grain word (`5-hour` /
    /// `Weekly` / `Monthly`) that fills the Codex placeholders — the tab's primary row is
    /// width-named, so the three cells that name it are too. `groupedByAccount` adds one
    /// sentence to either tool's local-activity card when its figures are one account's own
    /// sessions (decision record 0006); every other card ignores it.
    public static func card(_ element: ExplanationElement, tool: Tool, grain: String? = nil,
                            groupedByAccount: Bool = false) -> String? {
        switch (element, tool) {
        case (.primaryWindow, .claude):
            return "**5-hour window.** The clock starts with your first message, not at a fixed time, so the reset moves with when you started. Usage returns to zero at the reset."
        case (.primaryWindow, .codex):
            return filled(codexPrimaryWindowTemplate, grain: grain)

        case (.secondaryWindow, .claude):
            return "**Weekly window.** A second quota beside the 5-hour; both need room. Running ahead or nearly spent, it leads while the menu bar shows it; spent, it blocks."
        case (.secondaryWindow, .codex):
            return filled(codexSecondaryWindowTemplate, grain: grain)

        case (.reset, .claude):
            return "**Reset.** When this window ends and usage goes back to zero. The time comes from the account and is exact. Using Claude doesn't push it later — after the reset, your next message simply starts a new window."
        case (.reset, .codex):
            return "**Reset.** When this window ends and usage goes back to zero. The time comes from the account and is exact. Using Codex doesn't push it later — after the reset, your next turn simply starts a new window."

        case (.heroPercent, .claude), (.heroPercent, .codex):
            return "**Percent left.** How much of this window's quota you still have, straight from your account."

        case (.burn, .claude), (.burn, .codex):
            return "**Burn.** How fast you're using the quota, averaged over recent readings — per minute, or per hour on a long window. The account only reports whole percents, so when you're quiet it can't tell slow from stopped — it shows *Measuring…* until it can."

        case (.localSource, .claude):
            return "**Local apps.** What on this Mac used the quota in this period. A *subagent* is a helper that Claude Code starts for part of a task; its tokens count inside Claude Code's own figure. They all share one quota."
        case (.localSource, .codex):
            return "**Local apps.** Which Codex apps on this Mac used the quota in this period: the desktop app, the CLI, the editor extension. An app's figure includes its helper threads. *Unknown app* is one this Mac hasn't seen before. ◷ marks the most recent."

        case (.offMachine, .claude):
            return "**Elsewhere.** The account meter rose when Kvotar saw no Claude Code activity on this Mac. It can miss usage elsewhere while you're coding here."
        case (.offMachine, .codex):
            return "**Elsewhere.** The account meter rose when Kvotar saw no Codex activity on this Mac. It can miss usage elsewhere while you're coding here."

        case (.verdictDetail, .claude), (.verdictDetail, .codex):
            // No fixed cell (D-90) — the card is one per verdict family and lands in STEP_130.
            return nil

        case (.sourceTag, _):
            // State-aware — assembled by `sourceTagCard`. The full glossary is `sourceTagGlossary`.
            return nil

        case (.estTokenValue, .claude), (.estTokenValue, .codex):
            return "**Est. token value.** What this work would have cost if you paid per token at the public API prices. Not a bill — it shows how much work you're getting for what you pay."

        case (.cacheHit, .claude), (.cacheHit, .codex):
            return "**Cache hit.** How much of the model's input in this period was reused from a cache instead of read fresh. Cached input is much cheaper at API prices. High is normal in long sessions."

        case (.usageCredits, .claude):
            return "**Usage credits.** Optional prepaid money that lets you keep working after you hit 100%, paying API prices until the reset."
        case (.usageCredits, .codex):
            return nil   // "—": no usage-credits concept on the Codex tab; the row is inert.

        case (.rollingHorizons, .claude), (.rollingHorizons, .codex):
            return "**7-day and 30-day.** The same estimate for the last 7 and 30 calendar days, from this Mac's session logs. Nothing to do with your quota windows, and still not a bill — good for spotting a trend."

        case (.weeklyReset, .claude):
            return "**Weekly reset.** When the weekly quota goes back to zero. The date comes from the account and is exact. The 5-hour window has its own, separate reset. Using Claude doesn't push this one later."
        case (.weeklyReset, .codex):
            return filled(codexWeeklyResetTemplate, grain: grain)

        case (.monthlyUsed, .claude):
            return "**Left this month.** How much of your organisation's monthly limit is still there, from the account. The limit is set by your admin. It resets on the date shown."
        case (.monthlyUsed, .codex):
            return "**Left this month.** How much of your organisation's monthly credit limit is still there, from the account. Credits aren't money. It resets on the date shown."

        case (.monthlyPace, .claude):
            return "**Pace.** Your spend per day so far this month, and where that lands against the limit — on pace, or running out before the reset. Worked out from the account's own meter, not from local sessions."
        case (.monthlyPace, .codex):
            return "**Pace.** Your credits per day so far this month, and where that lands against the limit — on pace, or running out before the reset. Worked out from the account's own meter, not from local sessions."

        case (.monthlyReset, .claude):
            return "**Reset.** When the monthly limit goes back to zero. The date comes from the account and is exact. Using Claude doesn't move it."
        case (.monthlyReset, .codex):
            return "**Reset.** When the monthly limit goes back to zero. The date comes from the account and is exact. Using Codex doesn't move it."

        case (.thisMachine, .claude):
            return "**This machine.** The part of this month's spend that happened while Claude Code was active on this Mac. The meter is exact; which bucket each step lands in is an estimate."
        case (.thisMachine, .codex):
            return "**This machine.** The part of this month's credits used while a Codex app was active on this Mac. The meter is exact; which bucket each step lands in is an estimate."

        case (.monthlyOffMachine, .claude):
            return "**Elsewhere.** Money spent while Kvotar saw no Claude Code work on this Mac in the last eight minutes. If Kvotar missed part of the cycle, that part is not counted here."
        case (.monthlyOffMachine, .codex):
            return "**Elsewhere.** Credits used while Kvotar saw no Codex work on this Mac in the last eight minutes. If Kvotar missed part of the cycle, that part is not counted here."

        case (.unattributed, .claude):
            return "**Unattributed.** Spend that was already on the meter before Kvotar was watching this month — after an install mid-month, or a long gap. It isn't guessed into either bucket."
        case (.unattributed, .codex):
            return "**Unattributed.** Credits already on the meter before Kvotar was watching this month — after an install mid-month, or a long gap. They aren't guessed into either bucket."

        case (.spendRate, .claude):
            return "**Spend rate.** How fast this month's limit is being used right now, averaged over the last hour, from the account's own meter. Blank until there are enough readings to average."
        case (.spendRate, .codex):
            return "**Spend rate.** How fast this month's credits are being used right now, averaged over the last hour, from the account's own meter. Blank until there are enough readings to average."

        case (.scopedLimit, .claude):
            return "**Model limit.** A weekly cap on this model alone, on top of the weekly limit above. Use it all and that model stops until the weekly reset. Everything else keeps running on whatever the weekly limit has left."
        case (.scopedLimit, .codex):
            return "**Model limit.** A separate cap on this model alone, with its own windows. Use it all and that model stops until its reset. Everything else keeps running on the account's own limit."

        case (.localActivity, .claude):
            let card = "**On this Mac.** Claude Code work on this Mac, read from its session files. Shows tokens and sessions, not percent of the limit. Other computers are not included."
            return groupedByAccount ? card + " " + accountGroupingSentence(tool: tool) : card
        case (.localActivity, .codex):
            let card = "**On this Mac.** Codex work on this Mac, read from its session files. Shows tokens and threads, not percent of the limit. Other computers are not included."
            return groupedByAccount ? card + " " + accountGroupingSentence(tool: tool) : card

        case (.projectRecency, .claude), (.projectRecency, .codex):
            return "**Most recent.** This project has the newest logged activity in this period. It doesn't mean the project is open or anything is running now."

        case (.breakdownTitle, _):
            // No fixed cell: the whole card is the period's (`breakdownTitleCard`).
            return nil

        case (.byProject, .claude), (.byProject, .codex):
            return "**By project.** Tokens recorded on this Mac in this period, by project folder. Says nothing about other computers or about percent of the limit."

        case (.byProduct, .claude):
            return "**By product.** Anthropic's split of the weekly limit: each row is a percent of the whole limit, across every computer and app signed in to this account."
        case (.byProduct, .codex):
            return "**By product.** OpenAI's report for a finished week: each row is a percent of that week's limit, across every computer signed in to this account."

        case (.productTotal, _), (.productAgent, _), (.productLessThanOne, _),
             (.productNotReported, _):
            // No fixed cell: each is a whole card filled from the split (`productCard`).
            return nil
        }
    }

    /// The header fact's period-specific burn explanation (REV-94). It keeps derivation and
    /// whole-percent uncertainty in the card after the visible `(derived)` marker is removed.
    public static func burnFactCard(tool: Tool, period: String, monthly: Bool) -> String {
        if monthly {
            let noun = tool == .claude ? "limit" : "credit limit"
            return "**Quota burn.** How fast the \(period.lowercased()) \(noun) is being used right now, averaged over recent account readings. The rate is derived from changes in the account meter; tiny positive rates use a less-than bound instead of rounding to zero."
        }
        return "**Quota burn.** How fast the \(period.lowercased()) quota is being used, averaged over recent account readings. The rate is derived from changes in the account meter. The account reports whole percents, so very small changes are bounded rather than shown as zero."
    }

    // MARK: The Codex grain templates (the `[Width]` / `[grain]` cells; tests compare these)

    /// The Codex E-01 cell with its `[Width]` placeholder intact.
    static let codexPrimaryWindowTemplate =
        "**[Width] window.** The account sets the length. The clock starts with your first turn, not at a fixed time, so the reset moves with when you started. Usage returns to zero at the reset."

    /// The Codex E-02 cell with its `[grain]` placeholder intact.
    static let codexSecondaryWindowTemplate =
        "**Weekly window.** A second quota beside the [grain]; both need room. Running ahead or nearly spent, it leads while the menu bar shows it; spent, it blocks."

    /// The Codex E-14 cell with its `[grain]` placeholder intact.
    static let codexWeeklyResetTemplate =
        "**Weekly reset.** When the weekly quota goes back to zero. The date comes from the account and is exact. The [grain] window has its own, separate reset. Using Codex doesn't push this one later."

    /// Fill a Codex grain placeholder. One substitution for both spellings — `[Width]` leads its
    /// sentence, `[grain]` sits inside one — so a cell can never be rendered half-filled. An
    /// unreported width reads `5-hour`, never a literal placeholder.
    private static func filled(_ template: String, grain: String?) -> String {
        let word = grain ?? "5-hour"
        return template
            .replacingOccurrences(of: "[Width]", with: word)
            .replacingOccurrences(of: "[grain]", with: word)
    }

    // MARK: Live lines (rule 4 as amended — REV-75/D-88 + D-90, STEP_130)

    /// The live-line template for `(element, variant)` on `tool`, placeholders intact, or `nil`
    /// where the spec cell reads "—". **One table**: `verdictDetailCard` is a name for a slice of
    /// it, not a second copy.
    ///
    /// Placeholder vocabulary, pinned by `ExplanationRegistryTests`: `[start] [reset] [wkReset]
    /// [left] [wkLeft] [used] [grain] [runway] [countdown] [stops] [elapsed] [period] [pace]
    /// [balance] [limit] [days] [diff] [line] [age]` — plus `[Width]`, which belongs to the
    /// fixed Codex E-01 cell above and to no live template. `[left]` / `[wkLeft]` are remaining
    /// (REV-77 / D-97); `[used]` survives in the bridge line.
    ///
    /// **`[pace]` names two different things**, deliberately (REV-75 §4.2's implementer note):
    /// in `E-04·pace` it takes one of `over pace` / `under pace` / `on pace` (the anatomy's Pace-row
    /// vocabulary — "ahead of the calendar" read as good news and named no subject), and in the two
    /// monthly E-08 rows it takes the per-day amount. One name, two elements — a second
    /// placeholder would have to be kept in step with the same vocabulary test for no gain.
    public static func liveTemplate(_ element: ExplanationElement, variant: LiveVariant,
                                    tool: Tool) -> String? {
        let cells: (claude: String?, codex: String?)
        switch (element, variant) {
        case (.primaryWindow, .live):   // E-01·live
            let both = "*This one started at [start] and resets at [reset].*"
            cells = (both, both)
        case (.primaryWindow, .notStarted):   // E-01·notStarted — both tools since REV-80 / D-101
            let both = "*Not started yet — your first turn starts the clock.*"
            cells = (both, both)
        case (.secondaryWindow, .primaryTighter):   // E-02·primaryTighter
            cells = ("*Right now the 5-hour window is the tighter one — [left]% left, against [wkLeft]% on the weekly.*",
                     "*Right now the [grain] window is the tighter one — [left]% left, against [wkLeft]% on the weekly.*")
        case (.secondaryWindow, .weeklyTighter):   // E-02·weeklyTighter
            cells = ("*Right now the weekly window is the tighter one — [wkLeft]% left, against [left]% on the 5-hour.*",
                     "*Right now the weekly window is the tighter one — [wkLeft]% left, against [left]% on the [grain] window.*")
        case (.secondaryWindow, .aheadOfPace):   // E-02·aheadOfPace
            let both = "*[used]% of the week used with [elapsed]% of it gone — [diff] points ahead.*"
            cells = (both, both)
        case (.secondaryWindow, .nearlySpent):   // E-02·nearlySpent
            // The line and the week, named. Since the owner ruling of 2026-12-08 the weekly is
            // red only past the line *and* ahead of its week, so a reader at 92 % with four days
            // left is told both — and a spent weekly, which shares this line, is both too.
            let both = "*At [used]%, past the [line]% line and ahead of the week — [elapsed]% of it gone.*"
            cells = (both, both)
        case (.monthlyUsed, .aheadOfPace):   // E-15/E-16·aheadOfPace
            cells = ("*[used]% spent, [elapsed]% of the month gone — [diff] points ahead of even pace.*",
                     "*[used]% used, [elapsed]% of the month gone — [diff] points ahead of even pace.*")
        case (.monthlyUsed, .nearlySpent):   // E-15/E-16·nearlySpent
            cells = ("*[used]% spent, past the [line]% line — that sets the verdict whatever the pace.*",
                     "*[used]% used, past the [line]% line — that sets the verdict whatever the pace.*")
        case (.heroPercent, .runway):   // E-04·runway
            let both = "*About [runway] of usage left at today's speed.*"
            cells = (both, both)
        case (.heroPercent, .pace):   // E-04·pace
            let both = "*[elapsed]% of the [period] gone — you're [pace].*"
            cells = (both, both)
        case (.offMachine, .live):   // E-07·live — the limit the estimate is a share of
            let both = "*Estimate · of the [period] limit*"
            cells = (both, both)
        case (.offMachine, .unknown):   // E-07·unknown — the whole card of the `—` row
            let both = "**Elsewhere.** Kvotar doesn't have a current estimate for this window."
            cells = (both, both)
        case (.localActivity, .live):   // E-23·live — the newest request of the period
            let both = "*Newest request here: [age].*"
            cells = (both, both)
        case (.breakdownTitle, .today):   // E-25·today
            cells = ("**Usage breakdown.** Today shows Claude Code activity recorded on this Mac since midnight.",
                     "**Usage breakdown.** Today shows Codex activity recorded on this Mac since midnight.")
        case (.breakdownTitle, .fiveHour):   // E-25·fiveHour
            cells = ("**Usage breakdown.** Anthropic splits usage by product for the week only. Here you see what this Mac recorded.",
                     "**Usage breakdown.** OpenAI splits usage by product for the week only. Here you see what this Mac recorded.")
        case (.breakdownTitle, .thisMonth):   // E-25·thisMonth
            cells = ("**Usage breakdown.** Money spent in this billing cycle, from your account. Tokens and sessions are Claude Code work on this Mac since the reset. Elsewhere is an estimate.",
                     "**Usage breakdown.** Credits used in this billing cycle, from your account. Tokens and threads are Codex work on this Mac since the reset. Elsewhere is an estimate.")
        case (.verdictDetail, .resetsFirst):   // E-08·resetsFirst
            let both = "**Runway.** How long you can keep going at this speed before the quota runs out. *Yours: about [runway] — longer than the [countdown] to the reset, so the reset comes first.* The `~` means estimate. Reset times are exact."
            cells = (both, both)
        case (.verdictDetail, .exhaustion):   // E-08·exhaustion
            let both = "**Runway.** How long you can keep going at this speed before the quota runs out. *Yours: about [runway] — shorter than the [countdown] to the reset, so you'd stop at ~[stops].* The `~` means estimate. Reset times are exact."
            cells = (both, both)
        case (.verdictDetail, .nothingBurning):   // E-08·nothingBurning
            let both = "**Runway.** How long you can keep going at this speed before the quota runs out. *Nothing is burning right now, so the reset comes first.* Reset times are exact."
            cells = (both, both)
        case (.verdictDetail, .measuring):   // E-08·measuring
            let both = "**Runway.** How long you can keep going at this speed before the quota runs out. *Not measured yet — it shows once the account's number has moved.* Reset times are exact."
            cells = (both, both)
        case (.verdictDetail, .weeklyElevated):   // E-08·weeklyElevated
            cells = ("**Two resets.** The weekly limit is what's tight, so its reset is the one that matters — the 5-hour reset won't free anything up. *Weekly resets [wkReset]; the 5-hour window at [reset].*",
                     "**Two resets.** The weekly limit is what's tight, so its reset is the one that matters — the [grain] reset won't free anything up. *Weekly resets [wkReset]; the [grain] window at [reset].*")
        case (.verdictDetail, .overQuota):   // E-08·overQuota
            cells = ("**Blocked.** You've used 100% of this window. Nothing runs until the reset at [reset] — unless usage credits are on.",
                     "**Blocked.** You've used 100% of this window. Nothing runs until the reset at [reset].")
        case (.verdictDetail, .onCredits):   // E-08·onCredits
            cells = ("**On credits.** You're past 100%, so every token is now paid from your prepaid balance at API prices, until the reset at [reset].",
                     nil)
        case (.verdictDetail, .monthlyOnPace):   // E-08·monthlyOnPace
            cells = ("**Pace.** Your spend per day so far this month, against the limit. *~[pace] a day — at that rate the month ends before you reach [limit].*",
                     "**Pace.** Your credits per day so far this month, against the limit. *~[pace] a day — at that rate the month ends before you reach [limit].*")
        case (.verdictDetail, .monthlyRunsOut):   // E-08·monthlyRunsOut
            cells = ("**Pace.** Your spend per day so far this month, against the limit. *~[pace] a day — at that rate you'd reach [limit] about [days] before the reset.*",
                     "**Pace.** Your credits per day so far this month, against the limit. *~[pace] a day — at that rate you'd reach [limit] about [days] before the reset.*")
        case (.usageCredits, .off):   // E-12·off
            cells = ("*Yours are off — at 100%, Claude stops and waits for the reset.*",
                     nil)
        case (.usageCredits, .orgManaged):   // E-12·orgManaged
            cells = ("*Yours are paid by your organization — past 100%, work is charged at API prices against its [limit] monthly cap.*",
                     nil)
        case (.usageCredits, .on):   // E-12·on
            cells = ("*Yours are on — past 100%, work is paid from your [balance] balance until the reset.*",
                     nil)
        case (.productTotal, .live):   // E-27·live — the bar and total, a live split
            cells = ("**[used]% used.** How much of the weekly limit this account has used. \(productAgeSentence) Rows are rounded, so they may not add up.",
                     nil)
        case (.productTotal, .savedOpen):   // E-27·savedOpen — a saved split, the week still open
            cells = ("**[used]% used.** \(productAsOfSentence) Rows are rounded, so they may not add up to the total.",
                     nil)
        case (.productTotal, .savedClosed):   // E-27·savedClosed — a saved split, a closed week
            cells = ("**[used]% used.** \(productAsOfSentence) Last meter reading before the week closed: [meter]% at [meterAt]. Rows are rounded, so they may not add up to the total.",
                     nil)
        case (.productTotal, .savedClosedNoMeter):   // E-27·savedClosedNoMeter — no last reading known
            cells = ("**[used]% used.** \(productAsOfSentence) Rows are rounded, so they may not add up to the total.",
                     nil)
        case (.productTotal, .codexWeek):   // E-27·codexWeek — a Codex finished week, OpenAI's report
            cells = (nil,
                     "**[used]% used.** OpenAI's numbers for the week ending [weekEnd]\(codexDataUpToClause). \(codexApproximateSentence) Rows are rounded, so they may not add up.")
        case (.productAgent, .agent):   // E-28·agent — a coding-agent product row
            cells = ("**[product].** Reported by Anthropic. Includes [product] on every computer signed in to this account.",
                     "**[product].** Reported by OpenAI. Includes [product] on every computer signed in to this account.")
        case (.productLessThanOne, .lessThanOne):   // E-29·lessThanOne — a Claude `<1%` row
            cells = ("**[product].** Anthropic reported 0% of the weekly limit and [share]% of this week's usage.",
                     nil)
        case (.productNotReported, .notReported):   // E-30·notReported — a `— not reported` row
            cells = ("**[product].** Anthropic sent no figure for this product.",
                     "**[product].** OpenAI sent no figure for this product.")
        default:
            return nil
        }
        return tool == .claude ? cells.claude : cells.codex
    }

    /// The whole E-08 card for a verdict family (D-90) — lead, sentence and live segment in one
    /// string, because the segment sits *inside* the card rather than under it. `card(.verdictDetail)`
    /// is nil by the same decision, so this is the only body that element ever has. Filled by
    /// `liveLine` exactly like any other template.
    public static func verdictDetailCard(family: LiveVariant, tool: Tool) -> String? {
        liveTemplate(.verdictDetail, variant: family, tool: tool)
    }

    /// The Usage breakdown title's card on a week (E-25·week, item 14 hands-on review): what the
    /// week is and its dates, then what each view drawn counts — the selected view first. With no
    /// view switch the period has no provider split on screen, and the card names none.
    ///
    /// - `dates`: the header's compact dates (`Dec 10–16`), or `nil` when the bounds are unknown.
    /// - `assumed`: a `Last week` with no record of the previous cycle — said outright.
    /// - `view`: the view drawn when the period has a split (`nil`: no switch, projects only).
    public static func breakdownWeekCard(period: LocalReportPeriod, tool: Tool, dates: String?,
                                         assumed: Bool,
                                         view: LocalActivitySection.View?) -> String? {
        let datesClause = dates.map { ", \($0)" } ?? ""
        let lead: String
        switch period {
        case .thisWeek:
            lead = "This week is the account's current weekly quota cycle\(datesClause), up to its reset."
        case .lastWeek where assumed:
            lead = "Last week is assumed\(datesClause): no record shows when the previous weekly cycle ran, so it is taken as the seven days before this week started."
        case .lastWeek:
            lead = tool == .codex
                ? "Last week is the latest finished weekly cycle Kvotar knows of\(datesClause)."
                : "Last week is the previous weekly quota cycle\(datesClause)."
        default:
            return nil
        }
        let agent = tool == .claude ? "Claude Code" : "Codex"
        let projects = "By project counts tokens \(agent) recorded on this Mac, by project folder; other computers aren't included."
        let products: String
        switch tool {
        case .claude:
            products = "By product is Anthropic's split: each row is a percent of the whole weekly limit, which covers every computer and app signed in to this account."
        case .codex:
            products = "By product is OpenAI's report for that finished week: each row is a percent of that week's limit, across every computer signed in to this account."
        }
        let body: [String]
        switch view {
        case .product?: body = [products, projects]
        case .project?: body = [projects, products]
        case nil:
            body = ["It shows tokens \(agent) recorded on this Mac, by project folder. Other computers and percent of the limit aren't included."]
        }
        return (["**Usage breakdown.** \(lead)"] + body).joined(separator: " ")
    }

    /// The Usage breakdown title's whole card (E-25) for a period, or `nil` on a week, whose card
    /// depends on its dates and view (`breakdownWeekCard`).
    public static func breakdownTitleCard(period: LocalReportPeriod, tool: Tool) -> String? {
        switch period {
        case .today: return liveTemplate(.breakdownTitle, variant: .today, tool: tool)
        case .fiveHour: return liveTemplate(.breakdownTitle, variant: .fiveHour, tool: tool)
        case .thisMonth: return liveTemplate(.breakdownTitle, variant: .thisMonth, tool: tool)
        case .thisWeek, .lastWeek: return nil
        }
    }

    /// E-27·live's age sentence, left out when the provider sent no time for the split: Kvotar's
    /// own read time is never shown as the provider's.
    static let productAgeSentence = "Reported by Anthropic [age]."
    /// The saved split's "as of" sentence in E-27, left out when the provider sent no time.
    static let productAsOfSentence = "Anthropic's split as of [asOf]."
    /// E-27·codexWeek's "data up to" clause, left out when OpenAI sent no time for its data.
    static let codexDataUpToClause = ", with data up to [dataUpTo]"
    /// E-27·codexWeek's sentence, left out unless OpenAI marked the report approximate: the
    /// value `approximate` is present only then.
    static let codexApproximateSentence = "OpenAI calls them approximate."

    /// A product view card (E-27 to E-30), whole, for `variant`: the template filled from
    /// `values`. A value that is `nil` for `[age]` or `[asOf]` leaves out the sentence that names
    /// it; any other missing value, or a template the tool has none of, gives `nil`.
    public static func productCard(_ element: ExplanationElement, variant: LiveVariant,
                                   tool: Tool, values: [String: String?]) -> String? {
        productCardText(element, variant: variant, tool: tool, values: values)?.text
    }

    /// A card whose values are kept apart from its markup: the template's own Markdown is parsed,
    /// a value never is. `markup` holds the template with each value replaced by a token that
    /// Markdown leaves alone; `rendered` parses that markup and only then puts each value in as
    /// literal text, in the style of the place it fills. So a provider's name shows exactly as
    /// sent whatever it contains, with no list of characters to escape.
    public struct CardText: Sendable, Equatable {
        public let markup: String
        public let literals: [String]
        /// The card as plain text, every value filled in as sent, built in the same single pass
        /// over the template that built `markup`: no value is ever searched.
        public let text: String

        /// The token that stands for `literals[index]` in `markup`: private-use characters
        /// around a number, which no Markdown construct reads. Templates never contain them.
        static func token(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }

        /// The card as drawn: the markup alone parsed as inline Markdown; every token's place is
        /// found in that parse **before** any value goes in, and the card is then assembled once,
        /// left to right, from slices of the parse and the values, each value unparsed with the
        /// attributes of the token it stands in for. Nothing is searched after a value is in, so
        /// a value can never be read as a token, loop, or change another value.
        public func rendered() -> AttributedString {
            let parsed = (try? AttributedString(
                markdown: markup,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                ?? AttributedString(markup)
            var places: [(range: Range<AttributedString.Index>, value: String)] = []
            for (index, value) in literals.enumerated() {
                if let range = parsed.range(of: Self.token(index)) { places.append((range, value)) }
            }
            places.sort { $0.range.lowerBound < $1.range.lowerBound }
            var drawn = AttributedString()
            var cursor = parsed.startIndex
            for place in places where place.range.lowerBound >= cursor {
                drawn += parsed[cursor..<place.range.lowerBound]
                let attributes = parsed[place.range].runs.first?.attributes ?? AttributeContainer()
                drawn += AttributedString(place.value, attributes: attributes)
                cursor = place.range.upperBound
            }
            drawn += parsed[cursor...]
            return drawn
        }
    }

    /// `productCard`'s fill with its values kept apart (`CardText`).
    public static func productCardText(_ element: ExplanationElement, variant: LiveVariant,
                                       tool: Tool, values: [String: String?]) -> CardText? {
        guard var template = liveTemplate(element, variant: variant, tool: tool) else { return nil }
        for (name, sentence) in [("age", productAgeSentence), ("asOf", productAsOfSentence)]
        where template.contains("[\(name)]") && (values[name] ?? nil) == nil {
            template = template.replacingOccurrences(of: sentence + " ", with: "")
        }
        if template.contains(codexDataUpToClause), (values["dataUpTo"] ?? nil) == nil {
            template = template.replacingOccurrences(of: codexDataUpToClause, with: "")
        }
        if template.contains(codexApproximateSentence), (values["approximate"] ?? nil) == nil {
            template = template.replacingOccurrences(of: codexApproximateSentence + " ", with: "")
        }
        // One pass over the template, so a value that happens to contain a bracketed word (a
        // product named by the provider) is never read as a placeholder.
        // Each placeholder of the template is resolved exactly once, here: the markup gets its
        // token and the plain text gets the value, side by side.
        assert(!template.contains("\u{E000}") && !template.contains("\u{E001}"),
               "a template must not contain the token characters")
        var markup = ""
        var text = ""
        var literals: [String] = []
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "[") {
            markup += rest[..<open]
            text += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "]") else { break }
            let name = String(rest[rest.index(after: open)..<close])
            guard name.allSatisfy(\.isLetter), !name.isEmpty else {
                markup += rest[open...close]
                text += rest[open...close]
                rest = rest[rest.index(after: close)...]
                continue
            }
            guard let value = values[name] ?? nil else { return nil }
            markup += CardText.token(literals.count)
            text += value
            literals.append(value)
            rest = rest[rest.index(after: close)...]
        }
        markup += rest
        text += rest
        return CardText(markup: markup, literals: literals, text: text)
    }

    /// A live-line value as literal text (a currency code inside a money amount): the characters
    /// that open emphasis, code or a link are escaped. The product view's cards do not use it:
    /// their values are kept out of the parse entirely (`CardText`). `<` is escaped only where it
    /// could open a link (`<` then a letter), so `<1` stays as it is.
    static func literal(_ value: String) -> String {
        var out = ""
        var chars = value.makeIterator()
        var next = chars.next()
        while let char = next {
            next = chars.next()
            if "\\*_`[]~".contains(char) || (char == "<" && next?.isLetter == true) {
                out.append("\\")
            }
            out.append(char)
        }
        return out
    }

    /// Fill a live template from the values `DisplayFormatter` supplies (rule 4). The registry
    /// owns the words and this rule; the formatter owns the values and never assembles prose.
    ///
    /// - a cell reading "—" ⇒ `.dropped(.noTemplate)`
    /// - **any** value `nil` ⇒ `.dropped(missing)` — the whole line goes, without trace
    /// - otherwise every `[name]` is replaced and the result is `.shown`
    ///
    /// A DEBUG assertion fires if a bracket survives, which is the only way a placeholder typo
    /// can reach a card: the vocabulary test pins the template side, this pins the fill side.
    public static func liveLine(_ element: ExplanationElement, variant: LiveVariant, tool: Tool,
                                values: [String: String?] = [:],
                                missing: LiveDropReason) -> ExplanationLive {
        guard let template = liveTemplate(element, variant: variant, tool: tool) else {
            return .dropped(.noTemplate)
        }
        var line = template
        for (name, value) in values {
            guard let value else { return .dropped(missing) }
            line = line.replacingOccurrences(of: "[\(name)]", with: literal(value))
        }
        assert(line.range(of: "\\[[A-Za-z]+\\]", options: .regularExpression) == nil,
               "\(element.specID)·\(variant.rawValue) \(tool): unfilled placeholder in \(line)")
        // A template writes its own sign after the placeholder (`[used]% used`), so a value
        // formatted with `Fmt.percent` renders `40%%`. Caught live on the first six fills; pinned
        // here because the next one will be written the same way. `Fmt.percentNumber` is the fill.
        assert(!line.contains("%%"),
               "\(element.specID)·\(variant.rawValue) \(tool): doubled sign in \(line)")
        return .shown(line)
    }

    // MARK: The bridge line (rule 8 — REV-77/D-97, STEP_139)

    /// The first line of every card on an element that shows a quota percentage — the hero
    /// (E-04 / E-15), the Account-quota rows, the weekly row, the D-94 scoped row. Prose in the
    /// spec (rule 8), not a table row, so it is **not** a `LiveVariant`: one template, filled
    /// from the utilization the element was drawn from. `[used]` is the raw figure, **uncapped**
    /// — an over-quota card reads *`0% left · 106% used`* — and this is the only place the app
    /// shows a used figure (§0.1).
    public static let bridgeTemplate = "*[left]% left · [used]% used*"

    /// Fill the bridge line. `nil` utilization (a null / unknown window) drops it like any live
    /// line — the card shows its concept text alone.
    public static func bridgeLine(utilization: Double?, asOf: String? = nil) -> ExplanationLive {
        guard let utilization else { return .dropped(.noWindow) }
        let figures = bridgeTemplate
            .replacingOccurrences(of: "[left]", with: Fmt.percentNumber(Fmt.remaining(utilization)))
            .replacingOccurrences(of: "[used]", with: Fmt.percentNumber(utilization))
        // A stale row's figures are dated (owner ruling 2026-12-08): the card says when the
        // numbers were true, and nothing about now.
        guard let asOf else { return .shown(figures) }
        return .shown(datedBridgeTemplate
            .replacingOccurrences(of: "[figures]", with: figures)
            .replacingOccurrences(of: "[t]", with: asOf))
    }

    /// The stale form of the bridge line: the last figures and the time they were read.
    public static let datedBridgeTemplate = "[figures] · at [t]"

    // MARK: Source-tag card (rule 4 — the one state-aware entry)

    /// The E-09 glossary segments, verbatim from the spec cell. The card shows the segments whose
    /// term the tag is currently displaying, plus the freeze sentence when a reason is known. The
    /// `est.` sentence names the tool whose logs it means, so it is per column (STEP_128).
    public static let claudeAppAccountChanged = "The Claude app is signed in to a different account than the one Kvotar connected. Connect again to follow it."
    public static let claudeCodeIdentityDiffers = "Claude Code uses a different account or organization, or its identity could not be confirmed. Kvotar is keeping the connected Claude app source."

    private static let exactSegment = "**exact:** straight from your account."
    private static func estSegment(tool: Tool) -> String {
        switch tool {
        case .claude: return "**est.:** estimated from Claude Code's session logs on this Mac."
        case .codex: return "**est.:** estimated from Codex's session logs on this Mac."
        }
    }
    private static let asOfSegment = "**as of [t]:** the last good reading — nothing fresher was available."
    private static let reconnectingSentence = "*Reconnecting…* — the account isn't answering right now."
    private static let claudeAppExpiredSentence = "*sign-in expired* — waiting for the Claude app to renew it."
    private static let signInExpiredSentence = "*sign-in expired* — run Claude Code in Terminal to renew it."

    /// The whole E-09 cell for `tool` — the spec's glossary form, every term and every freeze
    /// reason. Not rendered as such; it pins the segments byte-for-byte against the spec.
    public static func sourceTagGlossary(tool: Tool, source: QuotaSource? = nil) -> String {
        switch tool {
        case .claude:
            let expirySentence = source == .claudeApp ? claudeAppExpiredSentence : signInExpiredSentence
            return [exactSegment, estSegment(tool: tool), asOfSegment, reconnectingSentence, expirySentence]
                .joined(separator: " ")
        case .codex:
            return [exactSegment, estSegment(tool: tool), asOfSegment, reconnectingSentence].joined(separator: " ")
        }
    }

    /// The card for a source tag, assembled from what the tag currently shows (rule 4): the
    /// `exact:` sentence when the tag claims `· exact` / `(exact)`, `est.:` when it carries an
    /// `est.` token, `as of [t]:` — with `[t]` filled from the tag — when it is the stale-keep form,
    /// then the freeze sentence when a reason is known. `nil` when nothing applies: a tag that shows
    /// none of the three terms (the local JSONL tag, the "Priced at…" note) is inert.
    public static func sourceTagCard(tool: Tool, tag: SourceTag, freeze: SourceFreeze?) -> String? {
        var segments: [String] = []
        let base = tag.base
        if base.contains("· exact") || base.contains("(exact)") {
            segments.append(exactSegment)
        }
        if base.contains("est.") {
            segments.append(estSegment(tool: tool))
        }
        if let range = base.range(of: " · as of ") {
            let stamp = String(base[range.upperBound...])
            segments.append(asOfSegment.replacingOccurrences(of: "[t]", with: stamp))
        }
        // A tag showing none of the three terms is not an account claim (the local JSONL tag, the
        // "Priced at…" note) — it stays inert even under a freeze, which is about the account.
        guard !segments.isEmpty else { return nil }
        switch (freeze, tool) {
        case (.reconnecting?, _):
            segments.append(reconnectingSentence)
        case (.claudeAppExpired?, _):
            segments.append(claudeAppExpiredSentence)
        case (.signInExpired?, .claude):
            segments.append(signInExpiredSentence)
        case (.signInExpired?, .codex), (nil, _):
            // The Codex cell names one reason only; the credential freeze is a Claude concept
            // (D-38) and the formatter never sets it for Codex — nothing is said rather than a
            // reason the verdict would not.
            break
        }
        return segments.joined(separator: " ")
    }
}
