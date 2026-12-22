import Foundation
import KvotarCore

/// The three user-selected menu-bar display modes (Baseline §14.1, UI Spec §1.0).
/// Supersedes the automatic width-degradation model — width behaviour is per-mode. Raw values
/// are the persisted `settings.menu_bar_display_mode` strings (§17.1).
///
/// `adaptive`, `compact_glyph` and `hidden` were retired by **D-98** (REV-78). A database written
/// by an older build can still hold one: migration `v21_retire_menu_bar_modes` rewrites the row,
/// and `init(rawValue:)` returns nil for it either way, so `AppDelegate`'s read falls through to
/// the `.bothStacked` default.
public enum MenuBarDisplayMode: String, Sendable, CaseIterable {
    case bothStacked = "both_stacked"
    case claudeOnly = "claude_only"
    case codexOnly = "codex_only"

    /// The `settings` table key (Baseline §17.1). An absent row reads as `.bothStacked`.
    public static let settingsKey = "menu_bar_display_mode"

    /// Picker label (interim right-click submenu now; Settings window in Step 30).
    public var label: String {
        switch self {
        case .bothStacked: return "Both"
        case .claudeOnly:  return "Claude only"
        case .codexOnly:   return "Codex only"
        }
    }
}

/// How the menu-bar item draws each tool's reading. Independent of `MenuBarDisplayMode`, which
/// picks *which* tools are drawn. Raw values are the persisted `settings.menu_bar_style` strings;
/// an absent or unknown row reads as `.classic`, today's text.
///
/// - `classic`: the text string, `CL 62% ↻1h52m`, with its status dot.
/// - `paceBars`: per tool, a bar of the quota left with a tick at the time left before the reset.
/// - `paceRings`: per tool, two concentric rings: quota left outside, time left inside.
///
/// The gauge styles draw the same reading as the text: the same owning limit, the same tier
/// colour and the same warning word, taken from `MenuBarGauge`.
public enum MenuBarStyle: String, Sendable, CaseIterable {
    case classic
    case paceBars = "pace_bars"
    case paceRings = "pace_rings"

    /// The `settings` table key. An absent row reads as `.classic`.
    public static let settingsKey = "menu_bar_style"

    /// Picker label in the right-click submenu.
    public var label: String {
        switch self {
        case .classic:   return "Text"
        case .paceBars:  return "Pace Bars"
        case .paceRings: return "Pace Rings"
        }
    }
}

/// The numbers a gauge style draws for one tool, derived from the same reading as the text row.
///
/// `left` is the fraction of the **owning** limit still available: the limit the text row shows
/// (the five-hour window, or the weekly or monthly while it owns the warning). `timeLeft` is the
/// fraction of that limit's window still to run before it resets. Quota past the time mark is on
/// pace to last; the colour, though, is always the reading's own verdict (`tone`), which also
/// weighs the recent burn rate, never the mark.
public struct MenuBarGauge: Sendable, Equatable {
    /// The fill's colour, and the word's unless `wordTone` says otherwise.
    public enum Tone: Sendable, Equatable {
        /// Lasts, or nothing to warn about: the menu bar's own ink.
        case calm
        /// A limit ahead of its pace: amber.
        case ahead
        /// Runs out before the reset, or has: red.
        case critical
        /// A cached reading: grey.
        case stale
    }

    /// What surrounds the gauge, for the states a fill cannot say.
    public enum Frame: Sendable, Equatable {
        /// An ordinary track.
        case plain
        /// A faint empty track with a red outline: a limit is spent, so an empty gauge never
        /// looks calm.
        case blocked
        /// A solid outline in the menu bar's ink: Kvotar knows there is no window right now.
        case noWindow
        /// A dashed grey outline: no reading yet, or none Kvotar can use.
        case noReading
    }

    /// Which ink an outline or a word is drawn in. Decided here rather than in the view, so a
    /// test can read the colour a gauge will draw without rendering it.
    public enum Ink: Sendable, Equatable {
        /// Nothing drawn.
        case clear
        /// The menu bar's own ink.
        case ink
        case grey
        case amber
        case red
    }

    /// 0…1, or `nil` when there is nothing to fill.
    public let left: Double?
    /// 0…1, or `nil` when the reset is not known or the reading is stale: no time mark.
    public let timeLeft: Double?
    public let tone: Tone
    public let frame: Frame
    /// The word beside the gauge — `~11m`, `↻3h10m`, `↻38h`, `wk`, `wk ↻3d`, `mo ↻17d`,
    /// `€ ↻38h`, `—`, `––`, `…` — or `nil` while the row is calm.
    public let word: String?
    /// The word's colour where it differs from the fill's: red while credits pay beside an
    /// ordinary track, grey for a stale monthly's reset.
    public let wordTone: Tone

    public init(left: Double?, timeLeft: Double?, tone: Tone, frame: Frame = .plain,
                word: String?, wordTone: Tone? = nil) {
        self.left = left.map { min(max($0, 0), 1) }
        self.timeLeft = timeLeft.map { min(max($0, 0), 1) }
        self.tone = tone
        self.frame = frame
        self.word = word
        self.wordTone = wordTone ?? tone
    }

    /// The outline's ink. A placeholder frame takes its warning's colour when the row carries
    /// one (a Codex reading with several surfaces and no window, a spend control with no
    /// number): the frame and its mark stay, drawn amber or red, never the calm frame.
    public var outlineInk: Ink {
        switch frame {
        case .plain:     return .clear
        case .blocked:   return .red
        case .noWindow:  return Self.warningInk(tone) ?? .ink
        case .noReading: return Self.warningInk(tone) ?? .grey
        }
    }

    /// The word's ink: a placeholder's mark matches its outline; otherwise `wordTone`.
    public var wordInk: Ink {
        switch frame {
        case .noWindow, .noReading:
            return outlineInk
        case .plain, .blocked:
            switch wordTone {
            case .calm:     return .ink
            case .ahead:    return .amber
            case .critical: return .red
            case .stale:    return .grey
            }
        }
    }

    private static func warningInk(_ tone: Tone) -> Ink? {
        switch tone {
        case .ahead:           return .amber
        case .critical:        return .red
        case .calm, .stale:    return nil
        }
    }

    /// This gauge while usage credits pay for the spent limit: an ordinary track and tick, so it
    /// does not look blocked — the user can still work — and the word in the charging colour.
    public func paying(word: String) -> MenuBarGauge {
        MenuBarGauge(left: left, timeLeft: timeLeft, tone: .calm, frame: .plain, word: word,
                     wordTone: .critical)
    }
}

/// One long limit as the menu bar reads it (REV-98 §2.3 — STEP_202): which limit, what tier, and
/// which instance of it. `reminderText` is the §2.1 reminder line, or `nil` where the bar knows
/// about this limit and deliberately says nothing about it — under a confirmed block, whose shape
/// *is* the steady string, and under a five-hour warning, which speaks first.
///
/// The tier and the reset are here because the **episode** needs them: `AppViewModel` keys one
/// episode per limit instance and reads its cadence off the tier, and a formatter that handed
/// over strings alone would force the view model to re-derive both.
public struct LongLimitStatus: Sendable, Equatable {
    public let limit: BlockEpisode.Limit
    public let tier: LongLimitAssessment.Tier
    public let resetsAt: Date
    public let reminderText: String?

    public init(limit: BlockEpisode.Limit, tier: LongLimitAssessment.Tier, resetsAt: Date,
                reminderText: String?) {
        self.limit = limit
        self.tier = tier
        self.resetsAt = resetsAt
        self.reminderText = reminderText
    }
}

/// What this render knows about the account's long limits (REV-98 §2.3 — STEP_202).
///
/// **Held and recovered used to be the same silence**, and that is the bug this type exists to
/// remove. Before it, the schedule saw an empty reminder list and cleared its anchor — so a stale
/// poll, a freeze and a genuine recovery were indistinguishable, and the reminder replayed from
/// the top on the next good reading.
///
/// - `unknown`: loading, idle, a null window, a monthly-hero layout, and every stale render.
///   Hold the episode, both clocks and the tier; the dot keeps its colour and the motion stops.
/// - `live`: a fresh reading naming **exactly** the limits that are elevated. Anything not in the
///   list has recovered, and recovery is the tier clearing rather than the percentage falling —
///   a week catching up with its own usage clears at unchanged utilization.
public enum LongLimitReading: Sendable, Equatable {
    case unknown
    case live([LongLimitStatus])

    /// The elevated limits, worst-ranked first, or `[]` where there is no reading. Callers that
    /// must distinguish "none" from "cannot tell" pattern-match instead.
    public var statuses: [LongLimitStatus] {
        if case let .live(statuses) = self { return statuses }
        return []
    }
}

/// What a menu-bar row reads: a value, or one of three placeholders, each with one mark that
/// means one thing in Text, Pace Bars and Pace Rings. Decided once, by the formatter; the Text
/// mark, the gauge frame and the spoken label all derive from it rather than from the string.
///
/// - `value`: a percentage, a held `⚠wk` / `⚠mo` shape, a monthly balance.
/// - `noWindow`: the provider says no window is open — a known fact. `CL —`, a solid dot in the
///   menu bar's ink.
/// - `noReading`: no usable reading — idle or fallback, a not-started reading that newer
///   evidence withdrew, a cached reading whose window has ended. `CL ––`, a hollow grey ring.
/// - `loading`: before the first poll. `CL …`, a hollow grey ring.
///
/// No placeholder has a time slot.
public enum MenuBarReadingKind: Sendable, Equatable {
    case value
    case noWindow
    case noReading
    case loading

    /// The mark the percentage slot shows, or `nil` for a value.
    public var mark: String? {
        switch self {
        case .value:     return nil
        case .noWindow:  return "—"
        case .noReading: return "––"
        case .loading:   return "…"
        }
    }

    /// The placeholder as words, for VoiceOver. Spoken only.
    var spoken: String? {
        switch self {
        case .value:     return nil
        case .noWindow:  return "no active window"
        case .noReading: return "no reading"
        case .loading:   return "loading"
        }
    }
}

/// What the time slot is saying, so the view can give the weekly its own ink and motion
/// without reading it back out of a string.
///
/// - `plain`: the five-hour reset `↻…`, the urgent runway `◔~…`, a monthly day slot.
/// - `weekly`: the **steady weekly slot** `wk30%` — a secondary weekly ahead of its pace, drawn in
///   amber in place of the five-hour countdown for as long as the warning lasts (owner ruling
///   2026-12-08). The five-hour countdown is still one click away in the popover.
/// - `runway`: the urgent runway `◔~20m`, drawn in its tool's dot colour — red or amber — so
///   the text says what the dot says (owner ruling 2026-12-08).
public enum MenuBarSlotTone: Sendable, Equatable {
    case plain
    case weekly
    case runway
}

/// The percentage's ink (owner ruling 2026-12-08). Red text belongs to the weekly's held shapes
/// alone — `⚠wk 9%` and `⚠wk 0%` — so the colour of the words means "this week is nearly or
/// wholly gone". Every other percentage, the monthly's `⚠mo` and a weekly-only plan's own
/// `CX 9%` included, keeps ordinary ink; the dot carries the tier.
public enum MenuBarPercentTone: Sendable, Equatable {
    case plain
    case alert
    /// The percentage slot shows the account's currency symbol because usage credits are
    /// confirmed paying (item 14). Drawn in the charging colour; spoken as charging.
    case money
}

/// Menu-bar presentation for a single tool. Pure formatted values — no logic (Baseline §14).
/// The §1.1 string grammar (`[dot] [prefix] [percentText] [timeSlot]`) is the canonical string
/// form reused inside every display mode (D-29-3).
///
/// - Loading:         `percentText = "…"`,   `timeSlot = nil`   → `CL …`    (`kind = .loading`)
/// - No reading:      `percentText = "––"`,   `timeSlot = nil`   → `CL ––`   (`kind = .noReading`)
/// - No window:       `percentText = "—"`,    `timeSlot = nil`   → `CX —`    (`kind = .noWindow`)
/// - Normal:          `percentText = "62%"`,  `timeSlot = "↻1h52m"` / `"◔~24m"`
/// - Long-limit block: `percentText = "⚠wk 0%"`, `timeSlot = "↻3d"` (REV-97 §2.5 — STEP_198)
/// - Steady weekly:   `percentText = "82%"`,  `timeSlot = "wk30%"`, `timeSlotTone = .weekly`
///
/// `percentText` is **remaining** — `100 − utilization`, floored at 0 (REV-77 / D-97, §0.1 /
/// §1.1); the conditions that pick a mode are still evaluated on utilization.
public struct ToolMenuBarDisplay: Sendable, Equatable {
    public let prefix: String
    public let dot: StatusDot
    public let percentText: String
    public let timeSlot: String?
    /// What the row reads: a value or one of the placeholders (`MenuBarReadingKind`).
    public let kind: MenuBarReadingKind
    /// §1.6 money glyph — an amber/red `$` appended after the time slot (Claude only; `.none`
    /// otherwise). Rendered in its own colour by the view, not baked into `fullString`, so it
    /// reads "money trajectory" independent of the line's quota-tier colour. REV-29.
    public let glyph: MoneyGlyph
    /// The character the §1.6 glyph is drawn with — the account's currency symbol (REV-102
    /// §2.5 — STEP_219), `$` where the currency has none of its own or none is known.
    public let moneySymbol: String
    /// What this render knows about the account's long limits (REV-98 §2.3 — STEP_202). The
    /// reminder strings are a projection of it, so the bar's cycle and the episode's lifetime
    /// cannot be computed from two different readings.
    public let longLimits: LongLimitReading
    /// What the time slot says — `.weekly` for the steady weekly slot, `.plain` otherwise.
    public let timeSlotTone: MenuBarSlotTone
    /// The percentage's ink — `.alert` (red) on the weekly's held shapes only.
    public let percentTone: MenuBarPercentTone
    /// The strings the slot column reserves its width against besides its own: on a reading whose
    /// weekly could take the slot, the widest countdown and the widest weekly slot, on **both**
    /// sides of the warning, so the item keeps one width from the countdown to the weekly slot
    /// and back. Empty otherwise.
    public let timeSlotReserve: [String]
    /// Item 14: what the percentage slot read before the confirmed-charging replacement put the
    /// currency symbol there — `nil` on every other render. Kept so the view model can take the
    /// replacement back the moment its evidence ends between polls (the reading turns historical,
    /// or the spent window passes its reset) without waiting for the next poll to rebuild the bar.
    public var chargingUnderlay: ChargingUnderlay?

    /// The quota reading under a confirmed-charging slot (see `chargingUnderlay`).
    public struct ChargingUnderlay: Sendable, Equatable {
        public let percentText: String
        public let glyph: MoneyGlyph
        public let percentTone: MenuBarPercentTone
        /// The quota gauge under the replacement, for the gauge styles.
        public var gauge: MenuBarGauge? = nil
    }

    /// This render with the charging replacement taken back: the percentage, its ink and the
    /// held trailing glyph exactly as the quota reading drew them. Unchanged when not replaced.
    public func withoutChargingReplacement() -> ToolMenuBarDisplay {
        guard let under = chargingUnderlay else { return self }
        return ToolMenuBarDisplay(prefix: prefix, dot: dot, percentText: under.percentText,
                                  timeSlot: timeSlot, glyph: under.glyph,
                                  moneySymbol: moneySymbol, longLimits: longLimits,
                                  timeSlotTone: timeSlotTone, timeSlotReserve: timeSlotReserve,
                                  percentTone: under.percentTone, kind: kind)
            .with(gauge: under.gauge)
    }

    /// The same reading as numbers, for the gauge styles (`MenuBarStyle`). Set by the formatter;
    /// `nil` on a display built by hand (previews, tests), which the gauge styles draw as text.
    public private(set) var gauge: MenuBarGauge?

    /// This display with its gauge attached.
    public func with(gauge: MenuBarGauge?) -> ToolMenuBarDisplay {
        var copy = self
        copy.gauge = gauge
        return copy
    }

    /// The §2.1 reminder strings this tool cycles through while a long limit carries a warning
    /// tier — `CL ⚠wk 8%` — **most severe first** (REV-97 §2.3). Empty is the ordinary case:
    /// no warning, no cycle, and the bar shows `fullString` and nothing else.
    ///
    /// Each entry is a whole line including the prefix, because the reminder is a different
    /// *shape* from the steady string rather than a different slot inside it (§3.1). A confirmed
    /// block carries none — its shape is the steady string and it holds (§2.4/§2.5) — and neither
    /// does a stale render, whose reading is `unknown`.
    public var reminders: [String] { longLimits.statuses.compactMap(\.reminderText) }

    /// Whether a step **into** this reading crossfades or lands at once (REV-98 §2.4a —
    /// STEP_203). A projection of the reading, like `reminders` — the three exemptions are
    /// exactly the three shapes the reading already distinguishes, so nothing new is decided
    /// here and the fade cannot disagree with the line it is fading to.
    ///
    /// - `.unknown` — a **missing or pending reading**: loading, no reading, no window, a stale
    ///   render. Immediate.
    /// - `.live`, non-empty, and **not one of them reminds** — a **confirmed block** or an
    ///   **urgent** five-hour state that outranks the long limit. Immediate: a fade is a
    ///   softening, and nothing about arriving at a block should be soft. A steady weekly slot
    ///   lands here too (owner ruling 2026-12-08): it reminds about nothing, so it has no phase
    ///   to fade into, and its onset is marked by its own pulse instead.
    /// - everything else, `.live([])` recovery included. Animated.
    public var transition: MenuBarRender.TextLine.Transition {
        guard case let .live(statuses) = longLimits else { return .immediate }
        guard !statuses.isEmpty else { return .animated }
        return statuses.contains(where: { $0.reminderText != nil }) ? .animated : .immediate
    }

    public init(prefix: String, dot: StatusDot, percentText: String, timeSlot: String?,
                glyph: MoneyGlyph = .none, moneySymbol: String = "$",
                longLimits: LongLimitReading = .unknown,
                timeSlotTone: MenuBarSlotTone = .plain, timeSlotReserve: [String] = [],
                percentTone: MenuBarPercentTone = .plain, kind: MenuBarReadingKind = .value) {
        self.prefix = prefix
        self.kind = kind
        self.dot = dot
        self.percentText = percentText
        self.timeSlot = timeSlot
        self.glyph = glyph
        self.moneySymbol = moneySymbol
        self.longLimits = longLimits
        self.timeSlotTone = timeSlotTone
        self.percentTone = percentTone
        self.timeSlotReserve = timeSlotReserve
    }

    /// The full §1.1 string, e.g. `CL 38% ↻1h52m` (the dot and the §1.6 money glyph are rendered
    /// separately, each in its own colour).
    public var fullString: String {
        timeSlot.map { "\(prefix) \(percentText) \($0)" } ?? "\(prefix) \(percentText)"
    }
}

/// Everything the status item renders — one value per rebuild (Baseline §14.1). Built by
/// `DisplayFormatter.menuBarRender` from the per-tool displays; `Equatable` so the controller
/// re-measures the item width only when the content changed (width stability, §1.0).
public struct MenuBarRender: Sendable, Equatable {
    /// One text line. `dot` present → leading status dot (stacked / single-tool).
    ///
    /// D-98 (REV-78) removed `tier`: it was set at exactly two sites, both inside the Adaptive and
    /// Compact-glyph arms, and the surviving modes colour their row from `dot`.
    /// A line has **two phases** since STEP_198 (REV-97 §2.1): the ordinary reading, and — while
    /// a long limit carries a warning tier — a five-second reminder naming that limit. `steady`
    /// and `reminders` are both carried on every render so the item can reserve the wider of
    /// them once, at the state transition, and not move again (§2.6).
    public struct TextLine: Sendable, Equatable {
        /// Whether a change *into* this line crossfades or lands at once (REV-98 §2.4a —
        /// STEP_203).
        ///
        /// Three states change immediately, and they are a rule rather than a detail: a
        /// **confirmed block**, an **urgent** state, and a **missing or pending reading**. A fade
        /// is a softening, and nothing about arriving at a block should be soft. The formatter
        /// already tests all three to decide what the line *says*, so it states the answer here
        /// too rather than leaving the view to re-derive it from the strings.
        public enum Transition: Sendable, Equatable {
            case animated
            case immediate
        }

        /// The steady string's three columns, kept apart so the view can line the percentages
        /// and the slots of both rows up, and give the steady weekly slot its own ink and pulse
        /// without touching the percentage beside it. `steady` is always these joined by spaces.
        public struct Fields: Sendable, Equatable {
            public let prefix: String
            public let percent: String
            public let slot: String?
            public let slotTone: MenuBarSlotTone
            public let percentTone: MenuBarPercentTone
            /// The strings the slot column reserves its width against besides its own
            /// (`ToolMenuBarDisplay.timeSlotReserve`).
            public let slotReserve: [String]

            public init(prefix: String, percent: String, slot: String?,
                        slotTone: MenuBarSlotTone = .plain, slotReserve: [String] = [],
                        percentTone: MenuBarPercentTone = .plain) {
                self.prefix = prefix
                self.percent = percent
                self.slot = slot
                self.slotTone = slotTone
                self.percentTone = percentTone
                self.slotReserve = slotReserve
            }
        }

        /// The ordinary string for this reading: `CL 64% ↻3h46m`. Also the whole line in every
        /// state that does not remind, which is nearly all of them.
        public let steady: String
        /// `steady` as columns, or `nil` for a line built from a bare string (previews, tests).
        public let fields: Fields?
        /// When the steady weekly slot's onset pulse ends — an **absolute** instant taken from the
        /// warning's episode, so a poll, a popover open or a runway override that re-renders the
        /// row cannot restart it; a late paint only shortens it. Set by the schedule, never by
        /// the formatter, and only for an episode known to be new.
        public let pulseUntil: Date?
        /// Every reminder this line can show, most severe first (§2.3). Empty = no cycle.
        public let reminders: [String]
        /// Which phase is drawn now — `nil` is steady, otherwise an index into `reminders`.
        /// Set by the schedule, not by the formatter: STEP_198 always produces `nil` and the
        /// bar shows the steady phase until STEP_199 adds the clock.
        public let reminderIndex: Int?
        public let dot: StatusDot?
        /// §1.6 money glyph appended after the text, in its own amber/red colour (`.none` = absent).
        public let glyph: MoneyGlyph
        /// The §1.6 glyph's character — see `ToolMenuBarDisplay.moneySymbol`.
        public let moneySymbol: String
        /// How a step **into** this line is drawn (§2.4a). `.animated` is the ordinary case.
        public let transition: Transition
        /// The reading as numbers, for the gauge styles. `nil` on a line built from a bare string.
        public let gauge: MenuBarGauge?
        /// What the row reads (`MenuBarReadingKind`); the spoken label is built from it.
        public let kind: MenuBarReadingKind

        /// What the view draws. An out-of-range index falls back to steady rather than trapping:
        /// the schedule and the reminder list are computed on different cycles, and a menu bar
        /// is not worth a crash.
        public var text: String {
            guard let i = reminderIndex, reminders.indices.contains(i) else { return steady }
            return reminders[i]
        }

        /// Every string this line can render **without a state change** — what §2.6 reserves the
        /// item's width against. The controller measures these once when the render changes; it
        /// never re-measures at a phase edge.
        public var phaseStrings: [String] { [steady] + reminders }

        public init(text: String, dot: StatusDot? = nil, glyph: MoneyGlyph = .none,
                    moneySymbol: String = "$", transition: Transition = .animated) {
            self.init(steady: text, reminders: [], reminderIndex: nil, dot: dot, glyph: glyph,
                      moneySymbol: moneySymbol, transition: transition)
        }

        public init(steady: String, reminders: [String] = [], reminderIndex: Int? = nil,
                    dot: StatusDot? = nil, glyph: MoneyGlyph = .none,
                    moneySymbol: String = "$", transition: Transition = .animated,
                    fields: Fields? = nil, pulseUntil: Date? = nil, gauge: MenuBarGauge? = nil,
                    kind: MenuBarReadingKind = .value) {
            self.steady = steady
            self.kind = kind
            self.reminders = reminders
            self.reminderIndex = reminderIndex
            self.dot = dot
            self.glyph = glyph
            self.moneySymbol = moneySymbol
            self.transition = transition
            self.fields = fields
            self.pulseUntil = pulseUntil
            self.gauge = gauge
        }

        /// Whether the steady weekly slot is what this line shows right now.
        public var showsWeeklySlot: Bool { reminderIndex == nil && fields?.slotTone == .weekly }

        /// What VoiceOver reads for this row — **the warning in both phases** (REV-97 §2.8 —
        /// STEP_199).
        ///
        /// The reminder is visible for five seconds in sixty; a reader who hears the row at the
        /// wrong moment would otherwise have to wait out the cycle to learn which limit is in
        /// trouble, so in the steady phase the reminders are spoken after the ordinary reading.
        /// In the reminder phase `text` already is the warning and nothing is appended.
        ///
        /// The bar's glyphs are read out as words here (`⚠wk` → "weekly limit", `↻` → "resets
        /// in"): without a label VoiceOver reads the raw string, and "clockwise open circle
        /// arrow 3h46m" is not a reading of anything. **Spoken only** — this string reaches no
        /// visible surface and is not UI Spec copy (the `StatusDot.accessibilityStatusWord`
        /// precedent).
        ///
        /// A placeholder row is said from its kind, once, in every style: "Claude, no active
        /// window", "Codex, no reading", "Claude, loading" — with its warning word after it when
        /// the row carries one, and never a second "unknown" from the dot.
        public var accessibilityLabel: String {
            if let placeholder = kind.spoken {
                let prefix = fields?.prefix ?? String(steady.prefix(2))
                var parts = [Self.spoken(prefix + " ").trimmingCharacters(in: .whitespaces),
                             placeholder]
                if let dot, dot == .amber || dot == .red { parts.append(dot.accessibilityStatusWord) }
                if fields?.percentTone == .money || glyph == .charging {
                    parts.append("extra usage charging")
                } else if glyph == .armed {
                    parts.append("extra usage may start")
                }
                return parts.joined(separator: ", ")
            }
            var parts = [Self.spoken(text)]
            if let dot { parts.append(dot.accessibilityStatusWord) }
            if reminderIndex == nil { parts.append(contentsOf: reminders.map(Self.spoken)) }
            if fields?.percentTone == .money { parts.append("extra usage charging") }
            switch glyph {
            case .none:     break
            case .armed:    parts.append("extra usage may start")
            case .charging: parts.append("extra usage charging")
            }
            return parts.joined(separator: ", ")
        }

        /// One menu-bar string as words. Order matters — the two-character limit names must be
        /// replaced before the bare `⚠` could be.
        private static func spoken(_ text: String) -> String {
            var out = text
            for (glyph, word) in [("CL ", "Claude "), ("CX ", "Codex "),
                                  ("⚠wk ", "weekly limit "), ("⚠mo ", "monthly limit "),
                                  (" wk", " weekly limit "),
                                  ("◔~", "runs out in about "), ("↻", "resets in "),
                                  ("——", "no active window"), ("––", "no reading"),
                                  ("—", "no active window"), ("…", "loading")] {
                out = out.replacingOccurrences(of: glyph, with: word)
            }
            return out
        }

        /// This line in a given phase. Nothing else about it moves — the dot keeps the account's
        /// colour through both phases (§2.4), and the strings were both decided when the render
        /// was built.
        public func showingReminder(_ index: Int?) -> TextLine {
            TextLine(steady: steady, reminders: reminders, reminderIndex: index,
                     dot: dot, glyph: glyph, moneySymbol: moneySymbol, transition: transition,
                     fields: fields, pulseUntil: pulseUntil, gauge: gauge, kind: kind)
        }

        /// This line with the steady weekly slot's onset pulse ending at `until`.
        public func pulsing(until: Date?) -> TextLine {
            TextLine(steady: steady, reminders: reminders, reminderIndex: reminderIndex,
                     dot: dot, glyph: glyph, moneySymbol: moneySymbol, transition: transition,
                     fields: fields, pulseUntil: until, gauge: gauge, kind: kind)
        }
    }

    /// What the status item is showing. Two genuinely different things, named rather than
    /// inferred — the whole point of the enum is that `nothing detected` and `nothing to say`
    /// cannot be confused by a future reader, because before STEP_118 they were the same value
    /// (an empty render) and the difference between them was invisible in the type.
    /// *(D-98 dropped a third case, `.hidden` — the status item is now always visible.)*
    public enum Content: Sendable, Equatable {
        /// **No tool is detected** — D-78 (REV-71 §3.3). One neutral Kvotar mark and nothing else:
        /// no text,
        /// no percentage, no `——` and no tool prefix, because every one of those would assert
        /// something about a tool the app has not found. The mark names no tool and
        /// carries no tool's data; it is the app being findable and clickable, which is the one
        /// thing that *is* true. Before this case existed the item rendered `EmptyView()` and was
        /// sized to it — about 8 pt of padding, invisible but still clickable, which is how a
        /// user reached the welcome screen on 2026-08-17: by clicking a blank patch of menu bar.
        ///
        /// This does not contradict §1.0's "an undetected tool renders nothing" — that rule
        /// governs what a *tool* renders, and no tool renders here.
        case nothingDetected
        /// At least one tool is detected. `lines` is up to 2 (stacked) or 0–1 (single-tool).
        /// **`lines` may legitimately be empty with a tool detected** — a single-tool mode whose
        /// chosen tool is the undetected one — and that is *not* `nothingDetected`.
        case tools(lines: [TextLine])
    }

    public let content: Content
    /// How each line is drawn (`MenuBarStyle`). Part of the value, so a style change re-measures
    /// the item like any other change.
    public let style: MenuBarStyle

    public init(content: Content, style: MenuBarStyle = .classic) {
        self.content = content
        self.style = style
    }

    /// The ordinary case — at least one tool detected.
    public init(lines: [TextLine], style: MenuBarStyle = .classic) {
        self.content = .tools(lines: lines)
        self.style = style
    }

    /// Whether the lines are drawn as gauges: a gauge style, and every line carrying its numbers.
    /// A line built by hand has none, and falls back to text rather than drawing an empty gauge.
    public var drawsGauges: Bool {
        guard style != .classic, case .tools(let lines) = content, !lines.isEmpty else { return false }
        return lines.allSatisfy { $0.gauge != nil }
    }

    /// Text lines — empty in every non-`tools` state.
    public var lines: [TextLine] {
        if case .tools(let lines) = content { return lines }
        return []
    }

    /// A copy with one line's phase set (REV-97 §2.1). The **only** way a phase is chosen: the
    /// formatter builds a render with every line steady, and the schedule turns one line's
    /// reminder on and off from there. STEP_199 drives this from the clock; STEP_198's tests and
    /// previews use it to look at the phase the bar will show.
    ///
    /// A line index the render does not have is a no-op — a display mode can drop a tool between
    /// the schedule's tick and this call, and that is not worth a crash.
    public func showingReminder(_ index: Int?, on lineIndex: Int) -> MenuBarRender {
        guard case .tools(let lines) = content, lines.indices.contains(lineIndex) else { return self }
        var updated = lines
        updated[lineIndex] = lines[lineIndex].showingReminder(index)
        return MenuBarRender(lines: updated, style: style)
    }

    /// A copy with one line's steady weekly slot pulsing until `until` — the schedule's other
    /// write, beside `showingReminder`. An out-of-range line is a no-op for the same reason.
    public func pulsing(until: Date?, on lineIndex: Int) -> MenuBarRender {
        guard case .tools(let lines) = content, lines.indices.contains(lineIndex) else { return self }
        var updated = lines
        updated[lineIndex] = lines[lineIndex].pulsing(until: until)
        return MenuBarRender(lines: updated, style: style)
    }
}
