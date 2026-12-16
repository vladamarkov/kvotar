import XCTest
import GRDB
@testable import KvotarCore

/// The update that ends an older extended-diagnostics permission, on a real store, through the
/// same `settleAtLaunch(store:)` the app calls at start: the older permission ends with its replies
/// deleted, the plan check may then save choices, Cancel leaves it off, and a permission granted
/// later under this text stands at the next start.
final class DiagnosticsUpgradeTests: XCTestCase {

    private var dbPath: String!
    private let now = Date()

    override func setUp() {
        super.setUp()
        dbPath = NSTemporaryDirectory().appending("kvotar-upgrade-\(UUID().uuidString).db")
    }

    override func tearDown() {
        DiagnosticsCapture.setEnabled(false)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: dbPath + suffix) }
        super.tearDown()
    }

    private func payloads(_ store: SQLiteStore) async throws -> Int {
        try await store.withPool { pool in
            try pool.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM raw_payloads") ?? -1 }
        }
    }

    /// The three settings as the app writes them when the developer agrees.
    private func grant(_ store: SQLiteStore, receipt: (String) -> String) async throws -> String {
        let expiry = String(Int(now.addingTimeInterval(DiagnosticsCapture.maximumDuration).timeIntervalSince1970))
        try await store.writeSetting(key: DiagnosticsCapture.consentExpirySettingsKey, value: receipt(expiry))
        try await store.writeSetting(key: DiagnosticsCapture.settingsKey, value: "1")
        try await store.writeSetting(key: DiagnosticsCapture.expiresAtSettingsKey, value: expiry)
        return expiry
    }

    func testTheUpdateEndsAnOlderPermissionAndALaterGrantStands() async throws {
        let store = try SQLiteStore(path: dbPath)
        // An earlier version granted it: its receipt is the expiry alone. A reply was retained.
        _ = try await grant(store) { $0 }
        DiagnosticsCapture.setEnabled(true, expiresAt: now.addingTimeInterval(3_600))
        try await store.writeRawPayload(tool: .claude, endpoint: DiagnosticsEndpoint.claudeUsage,
                                        body: Data(#"{"five_hour":{"used_pct":12}}"#.utf8),
                                        httpStatus: 200, capturedAt: now)
        let kept = try await payloads(store)
        XCTAssertEqual(kept, 1)

        // This build starts.
        var settled = await DiagnosticsCapture.settleAtLaunch(store: store, now: now)
        XCTAssertEqual(settled, .init(authorized: false, expiresAt: nil, choicesMaySave: true))
        let flag = try await store.readSetting(key: DiagnosticsCapture.settingsKey)
        let expiry = try await store.readSetting(key: DiagnosticsCapture.expiresAtSettingsKey)
        XCTAssertEqual(flag, "0")
        XCTAssertNil(expiry)
        let left = try await payloads(store)
        XCTAssertEqual(left, 0, "the retained replies are deleted")

        // Cancel writes nothing: the next start finds it still off.
        settled = await DiagnosticsCapture.settleAtLaunch(store: store, now: now)
        XCTAssertFalse(settled.authorized)
        XCTAssertTrue(settled.choicesMaySave)

        // A later grant under this text stands at the next start.
        let granted = try await grant(store) { DiagnosticsCapture.consentReceipt(forExpiry: $0) }
        settled = await DiagnosticsCapture.settleAtLaunch(store: store, now: now)
        XCTAssertEqual(settled, .init(authorized: true,
                                      expiresAt: Date(timeIntervalSince1970: TimeInterval(granted)!),
                                      choicesMaySave: true))
        let stillOn = try await store.readSetting(key: DiagnosticsCapture.settingsKey)
        XCTAssertEqual(stillOn, "1")
    }
}
