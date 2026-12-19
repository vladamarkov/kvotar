import XCTest
import GRDB
@testable import KvotarCore

/// `StateEngine.withdrawnReset` names the reset of exactly the window `evaluate` then records as
/// `window_demolished`, and asking it changes nothing. Synthetic readings only.
final class StateEngineWithdrawalQueryTests: XCTestCase {

    private var dbPath: String!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let weekly = 604_800

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-withdrawal-\(UUID().uuidString).db")
    }

    override func tearDown() {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }
        dbPath = nil
        super.tearDown()
    }

    private func snapshot(_ used: Double, reset: Date?) -> QuotaSnapshot {
        QuotaSnapshot(tool: .codex, primaryUsedPct: used, primaryResetsAt: reset,
                      primaryWindowSeconds: weekly, secondaryUsedPct: nil,
                      secondaryResetsAt: nil, rateLimitReached: false)
    }

    private func inputs(_ snapshot: QuotaSnapshot, at time: Date) -> StateInputs {
        StateInputs(tool: .codex, snapshot: snapshot, health: .healthy,
                    forecast: Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: nil,
                                       burnRatePerMin: nil, isEstimate: false, pollCount: 10),
                    trigger: .poll, now: time)
    }

    private func demolitions(_ store: SQLiteStore) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in
                try Int.fetchOne(db, sql: """
                    SELECT COUNT(*) FROM discontinuity_events
                    WHERE event_type = 'window_demolished'
                    """) ?? 0
            }
        }
    }

    /// Each case: the anchor the engine holds (if any), the reading, and when it arrives.
    func testTheQueryMatchesWhatEvaluateRecords() async throws {
        let open = now.addingTimeInterval(3 * 86_400)
        let boundary = now.addingTimeInterval(60)
        let cases: [(name: String, anchor: Date?, reading: QuotaSnapshot, at: Date, expected: Bool)] = [
            ("open window, undated zero", open, snapshot(0, reset: nil), now.addingTimeInterval(120), true),
            ("30 s past the reset", boundary, snapshot(0, reset: nil), boundary.addingTimeInterval(30), true),
            ("90 s past the reset", boundary, snapshot(0, reset: nil), boundary.addingTimeInterval(90), false),
            ("no anchor", nil, snapshot(0, reset: nil), now.addingTimeInterval(120), false),
            ("dated reading", open, snapshot(0, reset: open), now.addingTimeInterval(120), false),
            ("undated non-zero", open, snapshot(25, reset: nil), now.addingTimeInterval(120), false),
        ]
        for c in cases {
            try? FileManager.default.removeItem(atPath: dbPath)
            let store = try SQLiteStore(path: dbPath)
            let engine = StateEngine(store: store)
            if let anchor = c.anchor {
                _ = await engine.evaluate(inputs(snapshot(46, reset: anchor), at: now))
            }
            let first = await engine.withdrawnReset(tool: .codex, snapshot: c.reading, now: c.at)
            let second = await engine.withdrawnReset(tool: .codex, snapshot: c.reading, now: c.at)
            XCTAssertEqual(first, c.expected ? c.anchor : nil, "\(c.name): names the withdrawn reset")
            XCTAssertEqual(second, first, "\(c.name): asking changes nothing")

            _ = await engine.evaluate(inputs(c.reading, at: c.at))
            let rows = try await demolitions(store)
            XCTAssertEqual(rows == 1, first != nil, "\(c.name): the query is what evaluate records")
            let after = await engine.withdrawnReset(tool: .codex, snapshot: c.reading, now: c.at)
            XCTAssertNil(after, "\(c.name): evaluate consumed the anchor, the query did not")
        }
    }

    /// After an account change the engine holds only the incoming account's own anchor.
    func testAnotherAccountsAnchorNeverMarksAWithdrawal() async {
        let engine = StateEngine()
        _ = await engine.evaluate(inputs(snapshot(46, reset: now.addingTimeInterval(86_400)),
                                         at: now))
        await engine.resetAccount(tool: .codex)
        await engine.seedResetAnchor(tool: .codex, resetsAt: nil, usedPct: nil)
        let answer = await engine.withdrawnReset(tool: .codex, snapshot: snapshot(0, reset: nil),
                                                 now: now.addingTimeInterval(120))
        XCTAssertNil(answer)
    }
}
