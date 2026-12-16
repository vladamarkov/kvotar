import XCTest
@testable import KvotarCore

/// Synthetic readings for the plan check's tests. Every history is written through the real run
/// writer (`SQLiteStore.writePoll`) and read back, so the rules see runs exactly as the poll
/// leaves them. No real account, credential or database.
class PlanCheckTestCase: XCTestCase {

    /// The start of a UTC hour; offsets are seconds after it.
    let base = Date(timeIntervalSince1970: 1_800_000_000)
    var t0: Int { Int(base.timeIntervalSince1970) }
    let codexKey = AccountKey(rawValue: "codex:synthetic-a")
    let claudeKey = AccountKey(rawValue: "claude:synthetic")
    let hour: TimeInterval = 3_600
    let day: TimeInterval = 86_400
    let week: TimeInterval = 7 * 86_400

    var dbPath: String!
    var store: SQLiteStore!
    var table: PlanTable!

    override func setUpWithError() throws {
        dbPath = NSTemporaryDirectory().appending("kvotar-plan-check-\(UUID().uuidString).db")
        store = try SQLiteStore(path: dbPath)
        table = try Self.shippedTable()
    }

    override func tearDown() {
        store = nil
        for s in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + s) }
    }

    /// The bundled `Resources/plans.json`, read from the repository.
    static func shippedTable() throws -> PlanTable {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let data = try Data(contentsOf: url.appendingPathComponent("Resources/plans.json"))
        return try JSONDecoder().decode(PlanTable.self, from: data)
    }

    // MARK: Readings

    /// One limit as a test states it: a percent and a reset, seconds after `base`.
    struct L {
        var used: Double?
        var reset: TimeInterval?
        init(_ used: Double?, _ reset: TimeInterval? = nil) {
            self.used = used
            self.reset = reset
        }
    }

    /// A model's own limit, weekly unless `seconds` says otherwise; `five` adds a 5-hour window
    /// to the same entry.
    struct M {
        var key: String
        var used: Double?
        var reset: TimeInterval?
        var seconds: Int? = 604_800
        var five: L? = nil
    }

    /// A Codex reading. `five` is the 5-hour window, `weekly` the 7-day one; `weeklyInPrimary`
    /// moves the weekly into the primary slot, as a weekly-only plan sends it.
    func codex(five: L? = nil, weekly: L? = nil, weeklyInPrimary: Bool = false,
               models: [M] = [], plan: String? = "plus", planSource: PlanReading.Source = .codexAccount,
               planAt: TimeInterval? = nil, otherPlans: [PlanReading] = [],
               account: AccountKey? = nil, flag: Bool? = nil, signals: Set<ReadingProvenance.Signal> = [],
               balance: Double? = nil, monthly: MonthlyLimit? = nil,
               saved: SavedResets? = nil, at: TimeInterval) -> QuotaSnapshot {
        var plans = otherPlans
        if let plan {
            plans.append(PlanReading(source: planSource, readAt: base + (planAt ?? at), word: plan))
        }
        let primary = weeklyInPrimary ? weekly : five
        let primaryWidth = weeklyInPrimary ? 604_800 : 18_000
        let secondary = weeklyInPrimary ? nil : weekly
        let spent = [primary?.used, secondary?.used].contains { ($0 ?? 0) >= 100 }
        return QuotaSnapshot(
            tool: .codex, primaryUsedPct: primary?.used,
            primaryResetsAt: primary?.reset.map { base + $0 },
            primaryWindowSeconds: primary == nil ? nil : primaryWidth,
            secondaryUsedPct: secondary?.used,
            secondaryResetsAt: secondary?.reset.map { base + $0 },
            secondaryWindowSeconds: secondary == nil ? nil : 604_800,
            rateLimitReached: flag ?? spent,
            additionalRateLimits: models.map(additional),
            monthlyLimit: monthly, accountKey: account ?? codexKey,
            provenance: ReadingProvenance(plans: plans, reachedSignals: signals, balance: balance,
                                          savedResets: saved))
    }

    /// A Claude reading: the weekly has no width, as Claude sends it.
    func claude(five: L? = L(0), weekly: L? = nil, models: [M] = [],
                profile: PlanReading? = nil, credential: String? = "pro",
                extra: ExtraUsage? = nil, monthly: MonthlyLimit? = nil,
                units: MonthlyUnitsSent? = nil, account: AccountKey? = nil,
                at: TimeInterval) -> QuotaSnapshot {
        var plans: [PlanReading] = []
        if let profile { plans.append(profile) }
        if let credential {
            plans.append(PlanReading(source: .claudeCredential, readAt: base + at, word: credential))
        }
        let spent = [five?.used, weekly?.used].contains { ($0 ?? 0) >= 100 }
        return QuotaSnapshot(
            tool: .claude, primaryUsedPct: five?.used,
            primaryResetsAt: five?.reset.map { base + $0 },
            primaryWindowSeconds: five == nil ? nil : 18_000,
            secondaryUsedPct: weekly?.used,
            secondaryResetsAt: weekly?.reset.map { base + $0 },
            secondaryWindowSeconds: nil, rateLimitReached: spent, extraUsage: extra,
            additionalRateLimits: models.map(additional), monthlyLimit: monthly,
            nullWindowSource: five == nil ? .provider : nil,
            accountKey: account ?? claudeKey,
            provenance: ReadingProvenance(plans: plans, monthlyUnitsSent: units))
    }

    func profile(pro: Bool? = nil, max: Bool? = nil, tier: String? = nil, seat: String? = nil,
                 organizationType: String? = nil, readAt: TimeInterval) -> PlanReading {
        PlanReading(source: .claudeProfile, readAt: base + readAt, pro: pro, max: max, tier: tier,
                    seat: seat, organizationType: organizationType)
    }

    private func additional(_ m: M) -> AdditionalRateLimit {
        if let five = m.five {
            return AdditionalRateLimit(
                id: m.key, name: m.key, usedPercent: five.used,
                resetsAt: five.reset.map { base + $0 }, primaryWindowSeconds: 18_000,
                secondary: .init(usedPercent: m.used, resetsAt: m.reset.map { base + $0 },
                                 windowSeconds: m.seconds))
        }
        if m.seconds == 18_000 {
            return AdditionalRateLimit(id: m.key, name: m.key, usedPercent: m.used,
                                       resetsAt: m.reset.map { base + $0 }, primaryWindowSeconds: 18_000)
        }
        return AdditionalRateLimit(
            id: m.key, name: m.key,
            secondary: .init(usedPercent: m.used, resetsAt: m.reset.map { base + $0 },
                             windowSeconds: m.seconds))
    }

    // MARK: Writing and reading

    func write(_ snapshot: QuotaSnapshot, at offset: TimeInterval) async throws {
        try await store.writePoll(snapshot: snapshot, now: base + offset)
    }

    /// Polls every `every` seconds from `from` to `to`, inclusive, each reading built for its time.
    func poll(from: TimeInterval, to: TimeInterval, every: TimeInterval = 120,
              _ reading: (TimeInterval) -> QuotaSnapshot) async throws {
        var at = from
        while at <= to {
            try await write(reading(at), at: at)
            at += every
        }
    }

    func runs(_ tool: Tool, _ account: AccountKey? = nil) async throws -> [ReadingRun] {
        try await store.readReadingRuns(
            tool: tool, account: account ?? (tool == .claude ? claudeKey : codexKey))
    }

    func date(_ offset: TimeInterval) -> Date { base + offset }
    func time(_ offset: TimeInterval) -> Int { t0 + Int(offset) }
}
