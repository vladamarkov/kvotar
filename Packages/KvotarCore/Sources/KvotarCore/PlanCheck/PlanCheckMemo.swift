import Foundation

/// What one evaluation of an account's record worked out from its older readings and its weeks,
/// kept for the next evaluation of the same account to take again: a reevaluate after a choice,
/// or a later read of the same record. Thousands of older readings can lie in the 91 days, and
/// nothing a choice changes is in this.
///
/// Each part is taken only where everything it was worked out from is equal to what the next
/// evaluation has (arrays kept from the same read compare at once), so a result is the same with
/// the memo or without it. Written only by the evaluation that makes it, and only read after.
final class PlanCheckMemo: @unchecked Sendable {

    // MARK: The older readings

    /// What the older readings' standing is worked out from.
    struct OlderKey: Equatable {
        let readings: [EarlyLook.Older.Reading]
        let words: [EarlyLook.Older.Word]
        let first: Int
        /// Only readings before this count: the first run, or just after `now` where that is sooner.
        let before: Int
        let planNow: String?
        let cut: Int
        let tool: Tool
        let table: PlanTable?
        let current: String?
        /// Window sources can change without a change in the older readings.
        let openings: Set<EarlyLook.Older.Reading>
    }

    /// The older readings by limit, each with its standing, and what is built from them alone.
    struct Older {
        var olderOf: [PlanCheckLimit: [(reading: EarlyLook.Older.Reading, claim: EarlyLook.Hit.Claim)]] = [:]
        var latestOlder: [PlanCheckLimit: EarlyLook.Older.Reading] = [:]
        /// When each reading taken as the plan on record was read (ruling 13).
        var assumedAt: [Int] = []
        var olderExact: [PlanCheckLimit: [LimitWeeks.Point]] = [:]
        var olderSeries: [PlanCheckLimit: LimitWeeks.Series] = [:]
        var earliestOlder: Int?
    }

    var older: (key: OlderKey, value: Older)?

    // MARK: Slots

    struct Slot: Hashable {
        let id: PlanCheckLimit
        let period: LimitWeeks.Week
    }

    /// One limit's older readings in one slot, read once: the highest of whatever plan, the
    /// highest counted on the plan now (the earliest of equals), and whether every one is an
    /// exact reading counted on it.
    struct OlderSlot {
        var peak: (reading: EarlyLook.Older.Reading, claim: EarlyLook.Hit.Claim)?
        var counted: EarlyLook.Older.Reading?
        var clean = true
    }

    /// From the older readings alone.
    var olderSlots: [Slot: OlderSlot] = [:]

    /// An older week, by its slot and the time it was read to: a week reads the time only to
    /// close a gap at its end, never later than its end.
    struct OlderWeekKey: Hashable {
        let slot: Slot
        let readTo: Int
    }

    /// What older weeks were worked out with besides the older readings.
    struct EndsKey: Equatable {
        let ends: [PlanCheckLimit: [LimitWeeks.EarlyReset]]
        let denied: [LimitWeeks.EarlyReset]
    }

    var olderWeeksEnds: EndsKey?
    var olderWeeks: [OlderWeekKey: (week: LimitWeeks.LimitWeek, clean: Bool)?] = [:]

    /// Each limit's older readings and new points as one line, with the new points it holds.
    var combined: [PlanCheckLimit: (points: [LimitWeeks.Point], series: LimitWeeks.LowLine)] = [:]
    /// Proven use on that series, by slot, with the new early resets it was added up with.
    var provenUse: [Slot: (early: [LimitWeeks.EarlyReset], value: Double?)] = [:]

    // MARK: Timelines

    struct TimelineKey: Equatable {
        let tool: Tool
        let points: [LimitWeeks.Point]
        let older: EarlyLook.Older?
        let planNow: String?
        let firstRun: Int
        let cut: Int
        let table: PlanTable?
        let current: String?
        /// Window sources can change without a change in the older readings.
        let openings: Set<EarlyLook.Older.Reading>
        let provenRefills: [Int]
    }

    var timelines: [PlanCheckLimit: (key: TimelineKey, value: EarlyLook.Timeline)] = [:]
    /// The limits with older readings, by the older evidence they were read from.
    var olderLimits: (older: EarlyLook.Older?, limits: [PlanCheckLimit])?

    init() {}
}
