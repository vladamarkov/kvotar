import Foundation
import KvotarCore

/// The History window's typed render contract (STEP_159 — REV-84 / D-108; four modes since
/// STEP_182 — REV-93 / D-115): one window, a mode control (`Weekly recap | Explore quota |
/// Explore usage | Hard blocks`) and a provider filter (`All | Claude | Codex`) that is
/// **mode-local on the three evidence modes and absent from Weekly recap**, precomputed from one
/// `HistoryReport` load. SwiftUI renders this and computes nothing: every string, grouping,
/// total, conclusion, empty state, selected-day detail, chart fraction and scoped destination is
/// produced by `HistoryDisplay.experience`.
///
/// `HistoryScreen` next door carries the chart and row primitives (`DayStrip`, `HourChart`,
/// `RankedRow`, `Header`, `DayLegendEntry`): geometry and hover grammar shared by every mode.
///
/// **Provider safety (REV-84 §3.1, unchanged by REV-93).** `All` is not a synthetic third
/// provider. There is no combined token total *field* anywhere in this type — the absence is
/// structural, so a future caller cannot render one by mistake. Dollars may combine (once,
/// subordinate, always under `pricingNote`); tokens, sessions/threads and model rows never do.
/// On `All`, every local-activity chart fraction is normalised against **that provider's own**
/// busiest bucket, and Explore quota stacks one 0–100 % section per provider rather than sharing
/// an axis — two allowances are never drawn as comparable magnitudes.
public struct HistoryExperience: Sendable {

    /// The primary mode control, in display order (UI Spec §6.0). `Weekly recap` is the
    /// ordinary-open default — position 0 here, and the view model may rely on that.
    public enum Mode: Sendable, Hashable, CaseIterable {
        case weeklyRecap
        case exploreQuota
        case exploreUsage
        case hardBlocks

        /// Control label. The exact decided names: `Weekly recap` replaces `Summary` outright
        /// (there is no legacy Summary mode), `Explore usage` is never `Explore days`, and
        /// `Explore quota` is a top-level mode rather than a grain inside usage.
        public var label: String {
            switch self {
            case .weeklyRecap: return "Weekly recap"
            case .exploreQuota: return "Explore quota"
            case .exploreUsage: return "Explore usage"
            case .hardBlocks: return "Hard blocks"
            }
        }

        /// The stable titlebar's second line in the approved Variant A hierarchy. Copy lives
        /// on the typed presentation model, not in SwiftUI.
        public var windowSubtitle: String {
            switch self {
            case .weeklyRecap: return "Weekly recaps and the evidence behind them"
            case .exploreQuota: return "Explore provider-reported quota history"
            case .exploreUsage: return "Explore recorded local activity"
            case .hardBlocks: return "Investigate recorded interruptions"
            }
        }

        /// The evidence-page grounding sentence below the mode name. Weekly recap has its own
        /// editorial lead and therefore never renders this value.
        public var evidenceSubtitle: String? {
            switch self {
            case .weeklyRecap:
                return nil
            case .exploreQuota:
                return "How each provider-reported quota window ended. Current windows are shown separately as “So far.”"
            case .exploreUsage:
                return "Recorded local activity by day, week, project and model."
            case .hardBlocks:
                return "Recorded interruptions and the evidence around them."
            }
        }
    }

    /// One provider-filter position. Same identity space as `HistoryScreen.Tab.Kind`, kept as
    /// its own type so the legacy model can be deleted without touching this one.
    public enum Provider: Sendable, Hashable {
        case all
        case tool(Tool)

        public var label: String {
            switch self {
            case .all: return "All"
            case .tool(let tool): return tool.tabLabel
            }
        }
    }

    // MARK: - Shared panel shapes

    /// One evidence-backed line inside a panel: a wrapping sentence, plus a figure row where the
    /// evidence has one (the REV-72 quota-change figure). Carries facts the surrounding
    /// conclusion did not use — never a duplicate of it.
    public struct Highlight: Sendable {
        public let lede: String
        public let row: LabeledRow?

        public init(lede: String, row: LabeledRow? = nil) {
            self.lede = lede
            self.row = row
        }
    }

    /// One compact measure (STEP_160 — Hard blocks' known consequence): a label, the figure,
    /// and a muted caption saying what the figure is made of. Variant A draws it inline.
    public struct Stat: Sendable, Equatable {
        public let label: String
        public let figure: String
        public let caption: String?

        public init(label: String, figure: String, caption: String? = nil) {
            self.label = label
            self.figure = figure
            self.caption = caption
        }
    }

    /// The allowance panel (REV-84 §4.1 item 2 and §6 item 6): recorded plan/window changes and
    /// the provider-scoped REV-72 quota-change evidence, under one title — `Has your allowance
    /// changed?` on Summary, `Allowance history` on Hard blocks. Context, never causation: the
    /// evidence keeps REV-72's guards and no entry ever claims a change caused a block.
    public struct AllowancePanel: Sendable {
        public let title: String
        /// One verdict per watched provider (named on `All`), with the corrected-rate figure
        /// row only where REV-72's qualifying-cycle floor earned one.
        public let evidence: [Highlight]
        /// Recorded changes, newest first, D-81 row grammar, provider-tagged on `All`; capped
        /// with an honest overflow row rather than silent truncation.
        public let changes: [HistoryScreen.RankedRow]

        public init(title: String, evidence: [Highlight] = [],
                    changes: [HistoryScreen.RankedRow] = []) {
            self.title = title
            self.evidence = evidence
            self.changes = changes
        }
    }

    // MARK: - Weekly recap (REV-93 §2.2 / UI Spec §6.2)

    /// A typed link from a recap insight to the evidence that supports it. The label is the copy
    /// the reader clicks; the destination names the exact mode, provider and week (UI Spec
    /// §6.2 *Evidence links*). Nothing here is a URL and nothing is parsed on the other side.
    public struct RecapLink: Sendable, Equatable {
        public let label: String
        public let destination: HistoryDestination

        public init(label: String, destination: HistoryDestination) {
            self.label = label
            self.destination = destination
        }
    }

    /// The recap's one lead: an eyebrow, the conclusion sentence, and the sentence that grounds
    /// it in what was recorded. `kind` exists so a test can pin the §6.2 priority ladder without
    /// matching prose, and so the view can tint the lead — it is never rendered as a word.
    public struct RecapLead: Sendable, Equatable {
        public enum Kind: String, Sendable, Equatable {
            /// Rung 1 — the week recorded a hard block.
            case blockConsequence
            /// Rung 2 — a plan change or a window added/removed/re-widened. A recurring early
            /// reset is deliberately **not** here (it would lead every recap on an account whose
            /// weekly window resets early every other day); it supports a recap as an insight.
            case allowanceChange
            /// Rung 4 — the week moved outside the ±5 % band against the preceding complete week.
            case usagePattern
            /// Rung 5 — the calm factual summary.
            case calm
            /// Rung 3 — a clipped week nothing stronger leads: the lead names the coverage limit,
            /// since rungs 4 and 5 are whole-week claims the horizon cannot support.
            case partialWeek
        }

        public let eyebrow: String
        public let sentence: String
        public let grounding: String?
        public let kind: Kind

        public init(eyebrow: String, sentence: String, grounding: String? = nil, kind: Kind) {
            self.eyebrow = eyebrow
            self.sentence = sentence
            self.grounding = grounding
            self.kind = kind
        }
    }

    /// One cell of the `This week` table: the figure, and the comparison against the provider's
    /// own previous complete week where one is allowed (`↓86% vs 917.0M`).
    public struct RecapTableCell: Sendable, Equatable {
        public let text: String
        public let comparison: String?

        public init(text: String, comparison: String? = nil) {
            self.text = text
            self.comparison = comparison
        }
    }

    /// One row of the `This week` table — a label and one cell per column, index-aligned with
    /// `RecapTable.columns`.
    public struct RecapTableRow: Sendable, Equatable {
        public let label: String
        public let cells: [RecapTableCell]

        public init(label: String, cells: [RecapTableCell]) {
            self.label = label
            self.cells = cells
        }
    }

    /// The `This week` block (REV-104 §2.3): one column per provider with activity, three rows,
    /// never a token total across providers. The combined Est. token value is a line under it,
    /// subordinate and beside the not-a-bill note (UI Spec §6.1).
    public struct RecapTable: Sendable, Equatable {
        public let title: String
        public let columns: [Tool]
        public let rows: [RecapTableRow]
        /// `Together about $303 · Priced at published API rates for each model. Not a bill.` —
        /// the note alone with one column.
        public let valueNote: String
        /// `Claude includes models priced at a fallback rate.` where a value cell carries `≈`.
        public let fallbackNote: String?
        public let link: RecapLink

        public init(title: String, columns: [Tool], rows: [RecapTableRow], valueNote: String,
                    fallbackNote: String? = nil, link: RecapLink) {
            self.title = title
            self.columns = columns
            self.rows = rows
            self.valueNote = valueNote
            self.fallbackNote = fallbackNote
            self.link = link
        }
    }

    /// One weekly limit that reset inside the week: `Claude overall · Sep 25` and `43% used`.
    public struct RecapLimitLine: Sendable, Equatable {
        public let provider: Tool
        /// `Claude overall · Sep 25`, `Codex · Sep 12 (reset early)`.
        public let label: String
        /// `43% used`, `58% used*`, `reached the limit`.
        public let value: String

        public init(provider: Tool, label: String, value: String) {
            self.provider = provider
            self.label = label
            self.value = value
        }
    }

    /// The `Weekly limits that reset <span>` block (REV-104 §2.4). Absent — no empty heading —
    /// when no weekly limit ended inside the week.
    public struct RecapWeeklyLimits: Sendable, Equatable {
        public let title: String
        public let lines: [RecapLimitLine]
        /// One per asterisked line; empty when every reading was taken close to its reset.
        public let footnotes: [String]
        public let link: RecapLink

        public init(title: String, lines: [RecapLimitLine], footnotes: [String] = [],
                    link: RecapLink) {
            self.title = title
            self.lines = lines
            self.footnotes = footnotes
            self.link = link
        }
    }

    /// One observation: consequence first, evidence link last (UI Spec §6.2). `provider`
    /// names the account only where the fact belongs to one — the recap is cross-provider and
    /// does not tag what does not need tagging.
    public struct RecapInsight: Sendable, Equatable {
        public let provider: Tool?
        public let sentence: String
        /// States the coverage limit **next to the conclusion it bounds** (§6.2 *Evidence
        /// quality*). Present only where the week's evidence is genuinely clipped.
        public let coverageNote: String?
        public let link: RecapLink?

        public init(provider: Tool? = nil, sentence: String, coverageNote: String? = nil,
                    link: RecapLink? = nil) {
            self.provider = provider
            self.sentence = sentence
            self.coverageNote = coverageNote
            self.link = link
        }
    }

    /// The at-most-one `Next week` action. Present **only when the week recorded a hard block**
    /// (owner ruling 2026-09-10): a block is the one outcome that names a change worth making,
    /// and every softer trigger would be advice the evidence does not carry. Omitted entirely
    /// otherwise — a calm week ends without one.
    public struct RecapAction: Sendable, Equatable {
        public let title: String
        public let sentence: String
        /// What the sentence is drawn from, so the reader can check it.
        public let evidence: String?

        public init(title: String, sentence: String, evidence: String? = nil) {
            self.title = title
            self.sentence = sentence
            self.evidence = evidence
        }
    }

    /// One completed local **Monday–Sunday** week (UI Spec §6.2). The current partial week never
    /// produces one of these — that exclusion is structural, not a display filter.
    public struct RecapWeek: Sendable, Equatable, Identifiable {
        /// Local Monday 00:00 — the week's own start, and its stable identity.
        public let id: Date
        public let end: Date
        /// `Last completed week` on the newest, `Week of Sep 1` on an older one.
        public let title: String
        /// `Sep 1 – Sep 7`.
        public let span: String
        public let isLatest: Bool
        /// Names the horizon limit when the week is only partly inside the fixed 30 days, or
        /// when Kvotar was not watching for all of it. Every conclusion that needs whole-week
        /// totals is suppressed while this is set.
        public let coverageNote: String?
        public let lead: RecapLead
        /// `This week` — nil on a clipped week and on a week with no local activity.
        public let table: RecapTable?
        /// `Weekly limits that reset …` — nil when none ended inside the week.
        public let weeklyLimits: RecapWeeklyLimits?
        /// At most two (REV-104 §2.5); empty slots are omitted, never padded.
        public let observations: [RecapInsight]
        public let action: RecapAction?

        public init(id: Date, end: Date, title: String, span: String, isLatest: Bool,
                    coverageNote: String? = nil, lead: RecapLead,
                    table: RecapTable? = nil, weeklyLimits: RecapWeeklyLimits? = nil,
                    observations: [RecapInsight] = [], action: RecapAction? = nil) {
            self.id = id
            self.end = end
            self.title = title
            self.span = span
            self.isLatest = isLatest
            self.coverageNote = coverageNote
            self.lead = lead
            self.table = table
            self.weeklyLimits = weeklyLimits
            self.observations = Array(observations.prefix(RecapWeek.maxObservations))
            self.action = action
        }

        /// The REV-104 §2.5 budget, enforced by the type rather than by the builder alone.
        public static let maxObservations = 2

        /// Every evidence link on the page, top to bottom — one per block (§6.2).
        public var links: [RecapLink] {
            [table?.link, weeklyLimits?.link].compactMap { $0 } + observations.compactMap(\.link)
        }
    }

    /// Weekly recap answers: **what mattered in the last completed week, and is there one useful
    /// change to make next week?** Always cross-provider — there is no provider-filtered recap
    /// payload, and the absence is what stops a provider control appearing on this mode.
    public struct RecapSection: Sendable, Equatable {
        /// Completed weeks intersecting the fixed 30-day horizon, **newest first**. The first
        /// entry is the one an ordinary open lands on.
        public let weeks: [RecapWeek]
        /// Replaces the page when the horizon holds no completed week at all.
        public let emptyMessage: String?

        public init(weeks: [RecapWeek] = [], emptyMessage: String? = nil) {
            self.weeks = weeks
            self.emptyMessage = emptyMessage
        }
    }

    // MARK: - Explore quota (REV-93 §2.3 / UI Spec §6.3)

    /// One provider-observed quota window, drawn as one point. Everything here is already
    /// decided: the shape to draw, the copy to print, the spoken value, and the detail pinned
    /// when the reader selects it.
    ///
    /// **`fraction` is `% used`** — the narrow REV-77/D-97 retrospective exception (§6.1). Every
    /// live surface in the app stays `% left`, and no chart mixes the two.
    public struct QuotaPoint: Sendable, Equatable, Identifiable {
        /// How much of the window Kvotar watched — the shape's meaning, not a quality score.
        public enum Kind: String, Sendable, Equatable {
            /// Seen to its end: `Ended at N% used` is an outcome. A filled dot.
            case completedFull
            /// Abandoned before its reset: `N%` is a **lower bound**. The same dot, faded; the
            /// hover and the detail say why.
            case completedPartial
            /// The window still open: a hollow ring at its last recorded reading, labelled `So
            /// far` in place. Excluded from every completed count, median, comparison and
            /// conclusion (§6.3).
            case current
        }

        /// `QuotaWindowOutcome.id` — stable across reloads, so a pinned selection survives one.
        public let id: String
        public let provider: Tool
        /// The window's own reset instant — the same date `x` is derived from. Present so a
        /// scoped arrival can tell which points belong to the week a recap link named
        /// (STEP_183); the alternative was parsing `detail.title`, which is the string parsing
        /// this contract exists to prevent. Nothing displays it.
        public let at: Date
        public let kind: Kind
        /// The window was observed at or above 100 %. Drawn as its own mark, never colour alone.
        public let hitLimit: Bool
        /// Geometry: utilization ÷ 100, clamped 0…1. The view multiplies it by a height.
        public let fraction: Double
        /// Geometry: where the window's reset sits across the report period, clamped 0…1 — or,
        /// for the open window, where its last recorded reading sits. Nothing is drawn at now:
        /// the reading is the last thing Kvotar knows.
        public let x: Double
        /// `Ended at 87% used` / `Reached at least 62% used` / `So far 41% used`.
        public let label: String
        /// The words written beside the mark where the chart finds room: `So far` on the open
        /// window, `Hit the limit` on a diamond, nil otherwise. There is no legend; a mark that
        /// means something names itself. Which side, or whether at all, is
        /// `QuotaSection.inPlaceLabelSides(plotWidth:)`'s answer.
        public let inPlaceLabel: String?
        /// Provider, span, width, ending/lower-bound utilization, completion and block state as
        /// plain text (§6.0 accessibility) — no markdown, so VoiceOver never reads punctuation.
        public let accessibilityValue: String
        public let detail: QuotaDetail
        /// The hover card's markdown — the window's weekday, date and span in bold, then its
        /// result — in the day strip's register. Pre-formatted here; the view renders it and
        /// parses nothing.
        public let hoverBody: String
        /// A window from a tool's own records, from before Kvotar watched: never counted, never
        /// pinned by a recap link.
        public let isPast: Bool

        public init(id: String, provider: Tool, at: Date, kind: Kind, hitLimit: Bool,
                    fraction: Double, x: Double, label: String, accessibilityValue: String,
                    detail: QuotaDetail, hoverBody: String = "", inPlaceLabel: String? = nil,
                    isPast: Bool = false) {
            self.isPast = isPast
            self.id = id
            self.provider = provider
            self.at = at
            self.kind = kind
            self.hitLimit = hitLimit
            self.fraction = min(max(fraction, 0), 1)
            self.x = min(max(x, 0), 1)
            self.label = label
            self.accessibilityValue = accessibilityValue
            self.detail = detail
            self.hoverBody = hoverBody
            self.inPlaceLabel = inPlaceLabel
        }
    }

    /// What is pinned under the chart when a point is selected (§6.3): the window's own facts,
    /// then the local work that happened alongside it — labelled context, never cause.
    public struct QuotaDetail: Sendable, Equatable {
        /// `Claude · Sep 3, 2 pm – 7 pm`, or the reset alone where the width was never recorded.
        public let title: String
        /// Width, used percentage or lower bound, coverage, reset behaviour, nearby local work.
        /// A fact with no defensible value is **omitted**, never printed as a dash.
        public let rows: [LabeledRow]
        /// The context disclaimer, present whenever a local-activity row is.
        public let note: String?
        /// The hard block recorded inside this window, where one was.
        public let blockLink: RecapLink?

        public init(title: String, rows: [LabeledRow] = [], note: String? = nil,
                    blockLink: RecapLink? = nil) {
            self.title = title
            self.rows = rows
            self.note = note
            self.blockLink = blockLink
        }
    }

    /// A run of points the chart may draw as one connected series. A gap in observation, a change
    /// of reported width, and any ending other than the window's own reset all **break** the
    /// segment — an unlike window is not the continuation of the one before it (§6.3, REV-64).
    public struct QuotaSegment: Sendable, Equatable, Identifiable {
        public let id: String
        /// `5-hour windows` / `Weekly windows`, or nil where no row in the run recorded a width.
        /// Named with the app's own grain vocabulary, so this chart, the popover and the block
        /// rows cannot call one width by two names.
        public let widthLabel: String?
        /// **Whether a line may be drawn through these points at all.** A window whose width was
        /// never recorded has no defensible start (STEP_181: a legacy row never borrows a
        /// neighbour's width), so nothing can establish that it abuts the window before it — and
        /// a line asserting exactly that is the interpolation §6.3 forbids. Such a run stays one
        /// labelled group of separate points, which is what the evidence supports.
        public let connects: Bool
        /// Why this run starts where it does — `Gap in observation`, `Window width changed`,
        /// `Reset early`, `Withdrawn by the provider`. Nil on the first run of a section.
        public let boundaryNote: String?
        /// One section-level evidence note, attached to its first segment: either why unresolved
        /// points are not joined or how legacy widths were recovered.
        public let widthNote: String?
        /// Point ids in time order. The points themselves live once, on the section.
        public let pointIDs: [String]
        /// The points the line runs through, in time order: the run's ended windows where
        /// `connects`, else none. The open window stands at its last reading, not at a reset,
        /// so it is never on the line.
        public let joinedIDs: [String]

        public init(id: String, widthLabel: String?, connects: Bool, boundaryNote: String?,
                    widthNote: String? = nil, pointIDs: [String], joinedIDs: [String] = []) {
            self.id = id
            self.widthLabel = widthLabel
            self.connects = connects
            self.boundaryNote = boundaryNote
            self.widthNote = widthNote
            self.pointIDs = pointIDs
            self.joinedIDs = joinedIDs
        }
    }

    /// One mark on the chart's date axis. A labelled tick is a weekly reset of the provider (or
    /// a local Monday where the provider has none in the period): the view draws a faint gridline,
    /// a 7 pt tick and the label. An unlabelled tick is a local midnight: a 3 pt tick and nothing
    /// else. The instants and the words are the model's; the view decides nothing.
    public struct QuotaAxisTick: Sendable, Equatable, Identifiable {
        public let id: String
        /// Where the instant sits across the report period, clamped 0…1.
        public let x: Double
        /// `Fri Sep 18`, or nil for a midnight tick.
        public let label: String?

        public init(id: String, x: Double, label: String?) {
            self.id = id
            self.x = min(max(x, 0), 1)
            self.label = label
        }
    }

    /// One `% used` gridline and its gutter label. The limit (100) and the floor (0) are drawn
    /// solid, the halfway hint faint; the view reads `prominent` rather than deciding by value.
    public struct QuotaValueLabel: Sendable, Equatable {
        public let fraction: Double
        public let label: String
        public let prominent: Bool

        public init(fraction: Double, label: String, prominent: Bool) {
            self.fraction = min(max(fraction, 0), 1)
            self.label = label
            self.prominent = prominent
        }
    }

    /// Which of a section's two charts something belongs to: the weekly burn-up above, or the
    /// short-window strip below it.
    public enum QuotaChart: Sendable, Equatable {
        case weekly, strip
    }

    /// One recorded reading on a weekly curve, placed: where it sits across the period, how high
    /// it reads, and the card for the pointer resting on it.
    public struct QuotaSample: Sendable, Equatable {
        public let x: Double
        public let fraction: Double
        /// `**Wed Sep 16, 3:00 pm**` over `42% used · week ending Fri Sep 18, 9:00 am`.
        public let hoverBody: String

        public init(x: Double, fraction: Double, hoverBody: String) {
            self.x = min(max(x, 0), 1)
            self.fraction = min(max(fraction, 0), 1)
            self.hoverBody = hoverBody
        }
    }

    /// One weekly window drawn as its own climb: a curve through that week's recorded readings
    /// only, from the first to the last inside the period, with a light area under it. Nothing
    /// joins one week to the next, and a curve is never extended past its last reading — not to
    /// now and not to the scheduled reset. The window's own mark (`QuotaSection.weeklyPoints`,
    /// by `pointID`) sits on the sample at `markIndex`: the first reading at the limit where it
    /// hit, else the last one.
    public struct QuotaCurve: Sendable, Equatable, Identifiable {
        public let id: String
        /// The weekly window this curve draws — its point in `QuotaSection.weeklyPoints`.
        public let pointID: String
        /// Oldest first; never empty.
        public let samples: [QuotaSample]
        /// A partly seen week: drawn at lower opacity, with the fact written at its end.
        public let faded: Bool
        /// Written at the mark: the week's figure, `74%`, or `So far · 54%` on the open week.
        /// Nil only where there is nothing to say.
        public let endLabel: String?
        /// An early ending or a withdrawal: a dashed boundary at the event's time, which may be
        /// later than the last reading the curve ends at. Nil for a week that reached its reset.
        public let boundaryX: Double?
        public let markIndex: Int

        public init(id: String, pointID: String, samples: [QuotaSample], faded: Bool,
                    endLabel: String?, boundaryX: Double?, markIndex: Int) {
            self.id = id
            self.pointID = pointID
            self.samples = samples
            self.faded = faded
            self.endLabel = endLabel
            self.boundaryX = boundaryX.map { min(max($0, 0), 1) }
            self.markIndex = min(max(markIndex, 0), max(samples.count - 1, 0))
        }

        /// The sample the window's mark sits on.
        public var mark: QuotaSample? { samples.indices.contains(markIndex) ? samples[markIndex] : nil }
    }

    /// What the pointer over one of a section's charts is resting on: on the strip the window
    /// nearest on x, on the weekly chart the recorded reading nearest on x. Resolved by the
    /// model from the pointer's fraction; the view draws one cursor line at `cursorX` through
    /// both of the provider's charts, rings `ringX`/`ringFraction` on the chart the pointer is
    /// over, and shows `body` in the day strip's card.
    public struct QuotaHover: Sendable, Equatable {
        /// What the card is keyed by: the window id on the strip, the window id and the sample's
        /// place on the weekly chart.
        public let id: String
        public let provider: Tool
        public let chart: QuotaChart
        /// The window the pointer rests on — what a click selects; a dot's own id where the
        /// pointer rests on a dot, which selects nothing.
        public let pointID: String
        /// The cursor's x, snapped to the ringed mark or reading. Clamped 0…1.
        public let cursorX: Double
        public let ringX: Double
        public let ringFraction: Double
        public let body: String

        public init(provider: Tool, chart: QuotaChart, pointID: String, cursorX: Double,
                    ringFraction: Double, body: String, sampleIndex: Int? = nil,
                    key: String? = nil) {
            self.id = key ?? sampleIndex.map { "\(pointID)@\($0)" } ?? pointID
            self.provider = provider
            self.chart = chart
            self.pointID = pointID
            self.cursorX = min(max(cursorX, 0), 1)
            self.ringX = self.cursorX
            self.ringFraction = min(max(ringFraction, 0), 1)
            self.body = body
        }
    }

    /// The selected window's local day, laid out by reset time on a 0–24 h baseline, so the
    /// three to five short windows a busy day stacks inside a few points of the strip's axis
    /// stand apart. One mark per window of that day with its figure above it, the selected one
    /// ringed; a click on a mark selects that window. Built for every local day that has a
    /// short window on the strip; a window a day wide or wider, or of unknown width, belongs to
    /// no lens. The model lays the day out and the view multiplies by a width.
    public struct QuotaDayLens: Sendable, Equatable, Identifiable {
        /// One window of the day — its point is in `QuotaSection.points` by `id`.
        public struct Mark: Sendable, Equatable, Identifiable {
            public let id: String
            /// Where the window stands across the local day, 0…1: its reset, or the open
            /// window's last reading, as on the strip.
            public let x: Double
            /// The figure alone, `49%`, or `So far 13%` on the open window. The mark's shape
            /// says the rest, as it does on the strip and the weekly chart.
            public let label: String

            public init(id: String, x: Double, label: String) {
                self.id = id
                self.x = min(max(x, 0), 1)
                self.label = label
            }
        }

        /// The local day, `2026-08-11`.
        public let id: String
        /// `Aug 11 · 5 windows`.
        public let title: String
        /// The day's windows in time order.
        public let marks: [Mark]
        /// The hour axis: a labelled tick every six hours (`12 am`, `6 am`, `12 pm`, `6 pm`,
        /// `12 am`), an unlabelled one every three.
        public let ticks: [QuotaAxisTick]
        /// Where the day sits across the report period, so a click on the strip's axis band can
        /// find the day under the pointer.
        public let periodRange: ClosedRange<Double>
        /// The window the lens is open on, ringed. Set by `QuotaSection.dayLens(selecting:)`.
        public let selectedID: String?
        /// What VoiceOver calls the lens: `Claude · Aug 11 · 5 windows`.
        public let accessibilityLabel: String

        public init(id: String, title: String, marks: [Mark], ticks: [QuotaAxisTick],
                    periodRange: ClosedRange<Double>, selectedID: String? = nil,
                    accessibilityLabel: String? = nil) {
            self.id = id
            self.title = title
            self.marks = marks
            self.ticks = ticks
            let lower = min(max(periodRange.lowerBound, 0), 1)
            self.periodRange = lower...max(lower, min(periodRange.upperBound, 1))
            self.selectedID = selectedID
            self.accessibilityLabel = accessibilityLabel ?? title
        }

        /// The same lens, open on `id`.
        public func selecting(_ id: String) -> QuotaDayLens {
            QuotaDayLens(id: self.id, title: title, marks: marks, ticks: ticks,
                         periodRange: periodRange, selectedID: id,
                         accessibilityLabel: accessibilityLabel)
        }

        /// Whether `x` falls in the day: from its midnight up to, not including, the next — an
        /// instant exactly at midnight belongs to the day that starts there.
        func holds(x: Double) -> Bool {
            x >= periodRange.lowerBound && x < periodRange.upperBound
        }

        /// The mark nearest on x — what a click on the lens selects. A tie goes to the later one.
        public func nearestMark(atX x: Double) -> Mark? {
            var best: Mark?
            for mark in marks where best == nil || abs(mark.x - x) <= abs(best!.x - x) {
                best = mark
            }
            return best
        }

        /// How far `x` lies outside the day's span across the period; zero inside it.
        func distance(toX x: Double) -> Double {
            if periodRange.contains(x) { return 0 }
            return x < periodRange.lowerBound ? periodRange.lowerBound - x : x - periodRange.upperBound
        }
    }

    /// One past reading placed in no window — the Claude desktop app's file names no reset —
    /// drawn as a small dot at its own time on its chart: the highest of its clock hour. Hover
    /// shows its card; a click selects nothing, because there is no window to select.
    public struct QuotaDot: Sendable, Equatable, Identifiable {
        public let id: String
        public let chart: QuotaChart
        public let x: Double
        /// `% used` ÷ 100, drawn at the 100 line when the reading is above it.
        public let fraction: Double
        /// `**Fri Sep 18, 2:10 pm**` over `44% used · From the Claude desktop app's records`.
        public let hoverBody: String

        public init(id: String, chart: QuotaChart, x: Double, fraction: Double,
                    hoverBody: String) {
            self.id = id
            self.chart = chart
            self.x = min(max(x, 0), 1)
            self.fraction = min(max(fraction, 0), 1)
            self.hoverBody = hoverBody
        }
    }

    /// An earlier 100 % in one of Kvotar's own windows, read before Kvotar was watching: a small
    /// red diamond at its own time, on the chart that draws the window. The window's own mark
    /// stays as it is; a click on the diamond selects that window.
    public struct QuotaEarlierHit: Sendable, Equatable, Identifiable {
        public let id: String
        /// The own window it belongs to — what a click selects.
        public let pointID: String
        public let chart: QuotaChart
        public let x: Double
        public let fraction: Double
        /// `**Wed Dec 2, 1:20 pm**` over `Hit the limit · From Codex's own records`.
        public let hoverBody: String
        /// What VoiceOver reads for it.
        public let accessibilityLabel: String

        public init(id: String, pointID: String, chart: QuotaChart, x: Double,
                    fraction: Double = 1, hoverBody: String, accessibilityLabel: String) {
            self.id = id
            self.pointID = pointID
            self.chart = chart
            self.x = min(max(x, 0), 1)
            self.fraction = min(max(fraction, 0), 1)
            self.hoverBody = hoverBody
            self.accessibilityLabel = accessibilityLabel
        }
    }

    /// One provider's quota charts, full width: the weekly window's burn-up first where the
    /// provider has one, then the short-window strip, sharing one date axis and one hover
    /// cursor. On `All` the sections stack, Claude then Codex; they never sit side by side and
    /// never share an axis or a summary (§6.3).
    public struct QuotaSection: Sendable, Equatable, Identifiable {
        public let provider: Tool
        /// `Claude` — the charts under it name their own windows.
        public let title: String
        /// The weekly chart's eyebrow, `Weekly window · % used`; nil where the provider reported
        /// no weekly limit in the period and the chart is absent.
        public let weeklyTitle: String?
        /// The strip's eyebrow: `5-hour windows · % used`, or `Main account window · % used`
        /// where widths vary or were never recorded; nil where every main window is a week wide
        /// (a plan with only a weekly) and the strip is absent.
        public let stripTitle: String?
        /// The one factual sentence above the chart — counts of Kvotar's own windows only, no
        /// advice and no pattern language. Weekly recap owns interpretation. Nil where Kvotar has
        /// no window of its own yet and the section shows only past readings.
        public let summary: String?
        /// Where Claude's limit history starts, under the title, while the period shown reaches
        /// back before it: `Claude limit history starts Dec 2, when Kvotar began watching. …`.
        public let historyNote: String?
        /// `Not enough completed windows to show a pattern yet.` below the sparse floor. The
        /// points are still drawn.
        public let sparseNote: String?
        public let segments: [QuotaSegment]
        /// Every point on the strip in time order, oldest first: the main windows that are not
        /// a week wide.
        public let points: [QuotaPoint]
        /// The weekly windows, oldest first — one per curve, standing on the curve's mark. A
        /// selection or a hover on the weekly chart is one of these.
        public let weeklyPoints: [QuotaPoint]
        /// The weekly chart's curves, oldest first.
        public let curves: [QuotaCurve]
        /// Past readings placed in no window, oldest first, on either chart.
        public let dots: [QuotaDot]
        /// Earlier run-outs in own windows, oldest first, on either chart.
        public let earlierHits: [QuotaEarlierHit]
        /// The one line VoiceOver reads for each chart's dots: that chart's count and the source.
        /// No entry for a chart without dots.
        public let dotsAccessibilityLabels: [QuotaChart: String]
        /// The date axis, by x. Labelled ticks at the provider's weekly resets (or Mondays),
        /// unlabelled ones at every other local midnight.
        public let ticks: [QuotaAxisTick]
        /// The `% used` gridlines: 100, 50, 0.
        public let valueLabels: [QuotaValueLabel]
        /// One lens per local day with a short window on the strip, oldest first.
        public let dayLenses: [QuotaDayLens]
        /// What VoiceOver calls each plot: `Claude weekly chart`, `Claude window chart`.
        public let weeklyChartLabel: String
        public let stripChartLabel: String
        /// `Account not identified` under the title in that mode; nil otherwise.
        public let caption: String?

        public var id: Tool { provider }

        /// The dots one chart draws.
        public func dots(on chart: QuotaChart) -> [QuotaDot] { dots.filter { $0.chart == chart } }
        /// What VoiceOver reads for one chart's dots; nil when it has none.
        public func dotsAccessibilityLabel(on chart: QuotaChart) -> String? {
            dotsAccessibilityLabels[chart]
        }
        /// The earlier run-outs one chart draws.
        public func earlierHits(on chart: QuotaChart) -> [QuotaEarlierHit] {
            earlierHits.filter { $0.chart == chart }
        }

        /// The lens for the day of the selected window, open on it — nil for a weekly window, a
        /// window of unknown width, or a selection this section does not hold.
        public func dayLens(selecting id: String) -> QuotaDayLens? {
            dayLenses.first { lens in lens.marks.contains { $0.id == id } }?.selecting(id)
        }

        /// The lens for the day under fraction `x` of the strip's axis — the day whose span
        /// holds `x` (midnight belongs to the day it starts), else the nearest day that has one,
        /// so a click on a quiet day still opens something. Nil only where the section has no
        /// lens at all.
        public func dayLens(atX x: Double) -> QuotaDayLens? {
            if let held = dayLenses.first(where: { $0.holds(x: x) }) { return held }
            return dayLenses.min { $0.distance(toX: x) < $1.distance(toX: x) }
        }

        /// Which side of its mark an in-place label is written on.
        public enum LabelSide: Sendable, Equatable {
            case right, left
        }

        /// The margin the chart keeps free to the right of the period's end, so the open
        /// window's `So far` always has room beside its ring, however late its last reading.
        public static let rightMargin: CGFloat = 84
        /// The room an in-place label needs: the gap from the mark, the longest label (`Hit the
        /// limit`) and the clearance before the next mark.
        public static let inPlaceLabelGap: CGFloat = 9
        public static let inPlaceLabelWidth: CGFloat = 68
        public static let inPlaceLabelClearance: CGFloat = 8

        /// Where each labelled mark writes its words at the chart's own scale, by point id. The
        /// open window's label always goes to the right: that is what the margin is for. Any
        /// other label goes to the right of its mark when no other mark stands within the
        /// clearance of the box the words would fill, else to the left on the same condition,
        /// else nowhere — a dense strip drops the words and keeps the diamond, which the hover
        /// and the sentence still name. Judged on x alone: a mark far above or below the words
        /// still counts as in the way, which drops a label it might have kept, never the reverse.
        public func inPlaceLabelSides(plotWidth: CGFloat) -> [String: LabelSide] {
            let gap = Self.inPlaceLabelGap, width = Self.inPlaceLabelWidth
            let clearance = Self.inPlaceLabelClearance
            var sides: [String: LabelSide] = [:]
            for point in points where point.inPlaceLabel != nil {
                if point.kind == .current {
                    sides[point.id] = .right
                    continue
                }
                let px = CGFloat(point.x) * plotWidth
                let others = points.filter { $0.id != point.id }.map { CGFloat($0.x) * plotWidth }
                let rightBox = (px + gap - clearance)...(px + gap + width + clearance)
                let leftBox = (px - gap - width - clearance)...(px - gap + clearance)
                let rightClear = rightBox.upperBound <= plotWidth + Self.rightMargin
                    && !others.contains { rightBox.contains($0) }
                let leftClear = leftBox.lowerBound >= 0
                    && !others.contains { leftBox.contains($0) }
                if rightClear {
                    sides[point.id] = .right
                } else if leftClear {
                    sides[point.id] = .left
                }
            }
            return sides
        }

        /// The room one tick label needs on the chart. Two resets closer than this (an early
        /// ending beside a scheduled one) would print over each other.
        public static let tickLabelWidth: CGFloat = 72

        /// Where a tick's label is centred on a plot `plotWidth` wide: on the tick, pulled in
        /// at either edge so the label stays inside the plot. The view places labels with this
        /// and the spacing rule below judges them with it, so the two cannot disagree.
        public static func tickLabelCenter(x: Double, plotWidth: CGFloat) -> CGFloat {
            let half = tickLabelWidth / 2
            return min(max(CGFloat(x) * plotWidth, half), max(plotWidth - half, half))
        }

        /// Which labelled ticks print their label at the chart's own scale: walking left to
        /// right, a label is shown only when its centre, as placed, is at least
        /// `tickLabelWidth` from the last shown one. The tick and its gridline are drawn either
        /// way; only the words give way.
        public func labelledTickIDs(plotWidth: CGFloat) -> Set<String> {
            var shown: Set<String> = []
            var lastCenter: CGFloat?
            for tick in ticks where tick.label != nil {
                let center = Self.tickLabelCenter(x: tick.x, plotWidth: plotWidth)
                if let lastCenter, center - lastCenter < Self.tickLabelWidth { continue }
                shown.insert(tick.id)
                lastCenter = center
            }
            return shown
        }

        public init(provider: Tool, title: String, weeklyTitle: String? = nil,
                    stripTitle: String? = nil, summary: String?, sparseNote: String? = nil,
                    segments: [QuotaSegment] = [], points: [QuotaPoint] = [],
                    weeklyPoints: [QuotaPoint] = [], curves: [QuotaCurve] = [],
                    ticks: [QuotaAxisTick] = [], valueLabels: [QuotaValueLabel] = [],
                    dayLenses: [QuotaDayLens] = [],
                    weeklyChartLabel: String? = nil, stripChartLabel: String? = nil,
                    caption: String? = nil, historyNote: String? = nil,
                    dots: [QuotaDot] = [], earlierHits: [QuotaEarlierHit] = [],
                    dotsAccessibilityLabels: [QuotaChart: String] = [:]) {
            self.provider = provider
            self.historyNote = historyNote
            self.dots = dots
            self.earlierHits = earlierHits
            self.dotsAccessibilityLabels = dotsAccessibilityLabels
            self.caption = caption
            self.title = title
            self.weeklyChartLabel = weeklyChartLabel ?? "\(title) weekly chart"
            self.stripChartLabel = stripChartLabel ?? "\(title) window chart"
            self.weeklyTitle = weeklyTitle
            self.stripTitle = stripTitle
            self.summary = summary
            self.sparseNote = sparseNote
            self.segments = segments
            self.points = points
            self.weeklyPoints = weeklyPoints
            self.curves = curves
            self.ticks = ticks
            self.valueLabels = valueLabels
            self.dayLenses = dayLenses
        }
    }

    /// Explore quota answers: **how did the provider-reported quota windows end?** Provider
    /// truth over the fixed 30 days — not a grain of local token activity (§6.3).
    public struct QuotaPage: Sendable, Equatable {
        /// `All providers · quota windows` / `Claude · quota windows`.
        public let eyebrow: String
        /// Names the coverage in plain language: the main account window only, and why the
        /// history starts when it does. Never implies secondary or model limits have the same
        /// history.
        public let scopeNote: String
        public let sections: [QuotaSection]
        /// The fresh-install sentence, or the scoped no-evidence one. Replaces the body.
        public let emptyMessage: String?
        /// Whether the page has a window to select, on either chart; dots and a sentence alone
        /// give nothing to select.
        public var hasSelectableWindow: Bool {
            sections.contains { !$0.points.isEmpty || !$0.weeklyPoints.isEmpty }
        }

        public init(eyebrow: String, scopeNote: String, sections: [QuotaSection] = [],
                    emptyMessage: String? = nil) {
            self.eyebrow = eyebrow
            self.scopeNote = scopeNote
            self.sections = sections
            self.emptyMessage = emptyMessage
        }
    }

    // MARK: - Explore usage (REV-84 §5)

    /// One provider's share of a selected day: tokens, value, activity and models, all
    /// provider-native. On `All` there is one of these per provider with work that day —
    /// **never** a combined tokens or sessions figure across them.
    public struct DaySection: Sendable {
        public let provider: Tool
        /// Displayed tokens under this provider's own rule, e.g. `88.8M`.
        public let tokens: String
        /// Est. token value for this provider's day, e.g. `$12.40`.
        public let value: String
        /// `5 sessions` / `3 threads` — provider-native noun, singular at one.
        public let activity: String
        /// Per-model rows for exactly this day: `Opus 4.8` / `1.2M` — displayed tokens only
        /// (REV-84 §5.1 as amended 2026-09-01; the day's value is the section's own `value`).
        /// Day grain only — the 30-day model rows live in `Breakdown` and the two never mix.
        public let models: [LabeledRow]
        /// Per-project rows for exactly this day: `kvotar` / `1.0M` — displayed tokens only
        /// (STEP_178 — REV-92 §2 decision 6). This is where the popover's `N more projects ›`
        /// lands, and it is grouped on the same provider-wide path set the popover uses, so the
        /// overflow count and this list agree. Day grain only, like `models`.
        public let projects: [LabeledRow]

        public init(provider: Tool, tokens: String, value: String, activity: String,
                    models: [LabeledRow] = [], projects: [LabeledRow] = []) {
            self.provider = provider
            self.tokens = tokens
            self.value = value
            self.activity = activity
            self.models = models
            self.projects = projects
        }
    }

    /// Everything the corpus can honestly say about one selected day (REV-84 §5.1), fully
    /// formatted. An absent optional group is an **empty array or nil — the view omits it**;
    /// the detail never becomes a grid of `—`.
    public struct DayDetail: Sendable {
        /// `Aug 12`.
        public let title: String
        /// `Partial day` on the clipped oldest sliver, `No activity` on a known-empty day,
        /// nil on an ordinary day with work.
        public let status: String?
        /// One per provider with work that day, report order.
        public let sections: [DaySection]
        /// The day's combined Est. token value — `All` only, only when both providers worked,
        /// rendered once and subordinate, under the experience's `pricingNote`.
        public let combinedValue: String?
        /// Recorded hard blocks on this day, REV-73 row grammar, provider-tagged on `All`.
        public let blocks: [HistoryScreen.RankedRow]
        /// Recorded critical-state observations — `At risk · 3:34 pm` with the stored
        /// utilization rendered as `% left` where kept (`—` where not). Instants, never
        /// intervals.
        public let observations: [HistoryScreen.RankedRow]
        /// Recorded plan/window changes on this day, the existing D-81 row grammar.
        public let changes: [HistoryScreen.RankedRow]
        /// The once-per-detail honesty sentence (REV-84 §5.1) — always present.
        public let evidenceNote: String

        public init(title: String, status: String? = nil, sections: [DaySection] = [],
                    combinedValue: String? = nil, blocks: [HistoryScreen.RankedRow] = [],
                    observations: [HistoryScreen.RankedRow] = [],
                    changes: [HistoryScreen.RankedRow] = [], evidenceNote: String) {
            self.title = title
            self.status = status
            self.sections = sections
            self.combinedValue = combinedValue
            self.blocks = blocks
            self.observations = observations
            self.changes = changes
            self.evidenceNote = evidenceNote
        }
    }

    /// One selectable column of the 31-day strip: the drawn point and the **already-typed**
    /// detail revealed on selection. The view indexes by `id` and calculates nothing — a day
    /// selection is transient presentation state over precomputed content.
    public struct DayEntry: Sendable, Identifiable {
        /// Stable day identity: the day's `start` (local midnight; the clipped oldest day's
        /// slot starts at `periodStart`).
        public let id: Date
        public let point: HistoryScreen.DayPoint
        public let detail: DayDetail

        public init(id: Date, point: HistoryScreen.DayPoint, detail: DayDetail) {
            self.id = id
            self.point = point
            self.detail = detail
        }
    }

    /// One week of one provider's *Week by week*: span, tokens **and** Est. token value
    /// (REV-84 §5.2), with the bar measured against the same provider's busiest week.
    public struct WeekRow: Sendable {
        /// `Aug 9 – Aug 16`.
        public let label: String
        /// `12.4M`, or `No activity` when the zero is known.
        public let tokens: String
        /// `$18.20` — `$0.00` only on a known-zero week.
        public let value: String
        /// Geometry: this week's share of the same provider's busiest week, clamped 0…1.
        public let fraction: Double
        /// `Partial week` on the clipped oldest bucket; nil otherwise.
        public let note: String?

        public init(label: String, tokens: String, value: String, fraction: Double,
                    note: String? = nil) {
            self.label = label
            self.tokens = tokens
            self.value = value
            self.fraction = min(max(fraction, 0), 1)
            self.note = note
        }
    }

    /// One provider's weekly rows. On `All` there is one of these per active provider —
    /// charts stay separate, scales stay the provider's own.
    public struct ProviderWeekly: Sendable {
        public let provider: Tool
        public let rows: [WeekRow]

        public init(provider: Tool, rows: [WeekRow]) {
            self.provider = provider
            self.rows = rows
        }
    }

    /// One provider's visible 30-day total (REV-84 §5.2): tokens, activity and value. Cache
    /// hit moved to the provider Summary's Local-tokens caption (§7 as amended 2026-09-01).
    /// `All` shows one per provider — there is no combined-token variant.
    public struct ProviderTotal: Sendable {
        public let provider: Tool
        /// `Claude total`.
        public let title: String
        public let tokens: String
        /// `133 sessions` / `16 threads`.
        public let activity: String
        public let value: String

        public init(provider: Tool, title: String, tokens: String, activity: String,
                    value: String) {
            self.provider = provider
            self.title = title
            self.tokens = tokens
            self.activity = activity
            self.value = value
        }
    }

    /// One provider's 30-day model rows — kept per provider on `All` (REV-84 §5.1's grouping
    /// rule): model token conventions differ, so the lists are never merged into one ranking.
    public struct ModelGroup: Sendable {
        public let provider: Tool
        /// `Opus 4.8` / `1.2B · $840.12`, each with its track fraction against the same
        /// provider's largest model (STEP_162 — the prototype's ranked-list bars).
        public let rows: [HistoryScreen.RankedRow]

        public init(provider: Tool, rows: [HistoryScreen.RankedRow]) {
            self.provider = provider
            self.rows = rows
        }
    }

    /// The lower explorer, explicitly headed `30-day breakdown` (REV-84 §5.3) so day selection
    /// cannot silently change what its rows mean — structurally: nothing here takes a day.
    public struct Breakdown: Sendable {
        public let title: String
        /// `ProjectGrouping` ranking; on `All`, one provider's rows after the other's, each
        /// group on its own scale and under its own cap, provider-tagged only when both
        /// providers contribute.
        public let projects: [HistoryScreen.RankedRow]
        public let models: [ModelGroup]
        /// The session/thread ranking, grouped and tagged the same way as `projects`.
        public let largestWork: [HistoryScreen.RankedRow]

        public init(title: String, projects: [HistoryScreen.RankedRow] = [],
                    models: [ModelGroup] = [], largestWork: [HistoryScreen.RankedRow] = []) {
            self.title = title
            self.projects = projects
            self.models = models
            self.largestWork = largestWork
        }
    }

    /// Explore usage answers: **how did local usage break down?** Three grains inside one mode
    /// — selected day, week by week, 30-day breakdown (REV-84 §5).
    public struct ExplorePage: Sendable {
        /// 31 selectable columns, oldest first, aligned with the drawn strip.
        public let days: [DayEntry]
        /// The initially selected day: newest day with activity, else today (the last column).
        /// Nil only when there are no columns at all.
        public let initialSelection: Date?
        public let legend: [HistoryScreen.DayLegendEntry]
        /// The strip's footer (busiest-day line), same grammar as Summary's strip.
        public let stripFooter: String
        /// Each lane's scale — the provider's busiest-day figure — printed at the lane's top.
        public let stripScaleHints: [Tool: String]
        /// Visible 30-day totals, one per active provider.
        public let totals: [ProviderTotal]
        /// Combined 30-day Est. token value — `All` only, both providers active, once,
        /// subordinate, under `pricingNote`. There is no combined-token counterpart.
        public let combinedValue: String?
        public let weekly: [ProviderWeekly]
        public let breakdown: Breakdown
        public let emptyMessage: String?

        public init(days: [DayEntry] = [], initialSelection: Date? = nil,
                    legend: [HistoryScreen.DayLegendEntry] = [], stripFooter: String = "",
                    stripScaleHints: [Tool: String] = [:],
                    totals: [ProviderTotal] = [], combinedValue: String? = nil,
                    weekly: [ProviderWeekly] = [],
                    breakdown: Breakdown, emptyMessage: String? = nil) {
            self.days = days
            self.initialSelection = initialSelection
            self.legend = legend
            self.stripFooter = stripFooter
            self.stripScaleHints = stripScaleHints
            self.totals = totals
            self.combinedValue = combinedValue
            self.weekly = weekly
            self.breakdown = breakdown
            self.emptyMessage = emptyMessage
        }
    }

    // MARK: - Hard blocks (REV-84 §6)

    /// The line under the hour chart, typed by what it says. Above `claimedRhythmFloor` a
    /// pattern is **claimed** and drawn as the amber card; below it the note states the sample
    /// and is drawn like any other panel note — the amber card over `Not enough recorded
    /// blocks` read as a warning about nothing. The view switches on `state`, never on the
    /// words.
    public struct PatternNote: Sendable, Equatable {
        public enum State: Sendable, Equatable {
            /// Twelve or more blocks, more than half of them in one four-hour band.
            case claimed
            /// Fewer blocks than the floor, or no band holding more than half: nothing claimed.
            case belowFloor
        }
        public let state: State
        public let text: String

        public init(state: State, text: String) {
            self.state = state
            self.text = text
        }
    }

    /// Hard blocks answers: **what happened when access stopped, and how does it relate to my
    /// activity?** Investigative and provider-honest: unknown durations stay excluded with the
    /// denominator named, and the pattern claim stays behind the REV-73 floor.
    public struct HardBlocksPage: Sendable {
        /// `All providers · hard blocks` / `Claude · hard blocks`.
        public let eyebrow: String
        /// The conclusion lead: recorded count per provider and the last block. The lockout
        /// aggregate moved into `consequence` (STEP_160 — the companion's card), so the two
        /// never repeat each other.
        public let conclusion: String
        /// The known-consequence card: total known lockout as the figure, the recovery
        /// denominator and longest lockout as the caption — `Unknown` when blocks exist but
        /// no reset was recovered; nil with no blocks at all.
        public let consequence: Stat?
        /// Block history, **newest first** — REV-73 row grammar; `All` merges chronologically
        /// with provider tags. This view always lists rows; the conclusion is the aggregate.
        public let rows: [HistoryScreen.RankedRow]
        /// Activity by hour with every short-window block drawn as its own mark under its
        /// provider's lane. On `All`, each bar's fraction is against its own provider's busiest
        /// hour. The caption describes local token activity — never effort or productivity.
        public let chart: HistoryScreen.HourChart?
        /// `Most often 2–6 pm` above `claimedRhythmFloor`, as a claim; below it, the
        /// investigative sample note — which Summary must never borrow as a conclusion — as a
        /// plain note. Nil without blocks.
        public let patternNote: PatternNote?
        /// Watching-since plus the honest gaps: a block is recorded only while the Over quota
        /// notifications are on, and an unknown reset means an unknown lockout, not zero.
        public let coverageNote: String
        /// `Allowance history` (REV-84 §6 item 6): the same provider-filtered recorded
        /// allowance/window context Summary carries, after the investigation — structural
        /// context near an event, never a claimed cause.
        public let allowance: AllowancePanel?
        /// Replaces the page body when this provider has neither work nor watching history.
        public let emptyMessage: String?

        public init(eyebrow: String = "", conclusion: String, consequence: Stat? = nil,
                    rows: [HistoryScreen.RankedRow] = [],
                    chart: HistoryScreen.HourChart? = nil, patternNote: PatternNote? = nil,
                    coverageNote: String, allowance: AllowancePanel? = nil,
                    emptyMessage: String? = nil) {
            self.eyebrow = eyebrow
            self.conclusion = conclusion
            self.consequence = consequence
            self.rows = rows
            self.chart = chart
            self.patternNote = patternNote
            self.coverageNote = coverageNote
            self.allowance = allowance
            self.emptyMessage = emptyMessage
        }
    }

    // MARK: - Root

    /// One provider filter position with its three **evidence** mode payloads. Weekly recap is
    /// not among them: it is cross-provider by contract (§6.2), so it lives once at the root and
    /// a provider filter has nothing to select on it. Every combination exists up front —
    /// switching either control is instant and reads precomputed content.
    public struct ProviderPages: Sendable, Identifiable {
        public let provider: Provider
        public let quota: QuotaPage
        public let explore: ExplorePage
        public let hardBlocks: HardBlocksPage

        public var id: Provider { provider }

        public init(provider: Provider, quota: QuotaPage, explore: ExplorePage,
                    hardBlocks: HardBlocksPage) {
            self.provider = provider
            self.quota = quota
            self.explore = explore
            self.hardBlocks = hardBlocks
        }
    }

    public let header: HistoryScreen.Header
    /// The cross-provider Weekly recap — the ordinary-open mode, held once rather than per
    /// provider (§6.2).
    public let recap: RecapSection
    /// `[.all]` then one per tool, report order — the provider control's data source.
    public let pages: [ProviderPages]
    /// `Local Claude Code and Codex records on this Mac · evidence horizons vary · prices …`.
    public let footer: String
    /// `Priced at published API rates for each model. Not a bill.` — rendered wherever an
    /// Est. token value is visible.
    public let pricingNote: String
    /// The whole-report empty state (controls stay visible above it); nil when any provider
    /// has content.
    public let emptyMessage: String?

    public init(header: HistoryScreen.Header, recap: RecapSection, pages: [ProviderPages],
                footer: String, pricingNote: String, emptyMessage: String? = nil) {
        self.header = header
        self.recap = recap
        self.pages = pages
        self.footer = footer
        self.pricingNote = pricingNote
        self.emptyMessage = emptyMessage
    }

    public var providers: [Provider] { pages.map(\.provider) }

    /// The pages for a filter position, or the first (`.all`) when the kind is not present —
    /// the same fallback rule `HistoryScreen.tab(_:)` has.
    public func pages(_ provider: Provider) -> ProviderPages {
        pages.first { $0.provider == provider } ?? pages[0]
    }
}
