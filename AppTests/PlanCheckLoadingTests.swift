import XCTest
import KvotarCore
import KvotarUI

/// The app's Plan check read through a real store: a workspace plan, whose table row has no name,
/// is titled with the plan name the popover gives it. Every reading is invented.
final class PlanCheckLoadingTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-plan-check-loading-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The bundled `Resources/plans.json`, read from the repository.
    private func shippedTable() throws -> PlanTable {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        url.deleteLastPathComponent()
        let data = try Data(contentsOf: url.appendingPathComponent("Resources/plans.json"))
        return try JSONDecoder().decode(PlanTable.self, from: data)
    }

    func testAWorkspacePlanTakesThePopoversName() async throws {
        let table = try shippedTable()
        for (word, name) in [("business", "Business"), ("enterprise", "Enterprise"), ("edu", "Education")] {
            let store = try SQLiteStore(path: directory.appendingPathComponent("\(word).sqlite").path)
            let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                                workspaceId: "00000000-0000-4000-8000-0000000000a1")
            let now = Date()
            for hour in stride(from: 72, through: 1, by: -1) {
                let at = now.addingTimeInterval(-Double(hour) * 3_600)
                try await store.writePoll(snapshot: QuotaSnapshot(
                    tool: .codex, primaryUsedPct: 5, primaryResetsAt: at.addingTimeInterval(18_000),
                    primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
                    secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
                    secondaryWindowSeconds: 604_800, rateLimitReached: false, planType: word,
                    accountKey: account,
                    provenance: ReadingProvenance(plans: [
                        PlanReading(source: .codexAccount, readAt: at, word: word),
                    ])), now: at)
            }
            let reader = PlanCheckReader(store: store, table: table)
            let loaded = try await PlanCheckLoading.panel(reader: reader, store: store, table: table,
                                                          tool: .codex, account: account)
            guard case .panels(let panel, let byPayer, let variants) = loaded else { return XCTFail("\(word): \(loaded)") }
            XCTAssertEqual(panel.identity.title, "Codex · \(name)", word)
            // Ruling 26 d: each payer a click could choose, worked out from the same read and
            // drawn as told; nothing saved.
            for payer in [PlanTable.Payer.developer, .company] {
                XCTAssertEqual(byPayer[payer]?.identity.payerChoice.chosen, payer, word)
                XCTAssertNil(byPayer[payer]?.identity.payerChoice.assumed, word)
                XCTAssertEqual(byPayer[payer]?.identity.title, panel.identity.title, word)
            }
            let state = try await store.readSetting(key: SQLiteStore.planCheckKey(tool: .codex, account: account))
            XCTAssertNil(state.flatMap { try? PlanCheckState.decoded($0) }?.payer, "\(word): nothing saved")
        }
    }

    /// An account with no run yet, its older readings stored before the update: no readings,
    /// not a judgement with no coverage date. Its first run brings the panel.
    func testNoRunYetIsNoReadings() async throws {
        let store = try SQLiteStore(path: directory.appendingPathComponent("restored.sqlite").path)
        let account = AccountKey.identified(tool: .codex, userId: "user-synthetic-0001",
                                            workspaceId: "00000000-0000-4000-8000-0000000000a1")
        let reader = PlanCheckReader(store: store, table: try shippedTable())
        let before = try await PlanCheckLoading.panel(reader: reader, store: store, table: reader.table,
                                                      tool: .codex, account: account)
        XCTAssertEqual(before, .noReadings)

        let now = Date()
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 5, primaryResetsAt: now.addingTimeInterval(18_000),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 10,
            secondaryResetsAt: now.addingTimeInterval(4 * 86_400), secondaryWindowSeconds: 604_800,
            rateLimitReached: false, planType: "plus", accountKey: account), now: now.addingTimeInterval(-60))
        let after = try await PlanCheckLoading.panel(reader: reader, store: store, table: reader.table,
                                                     tool: .codex, account: account)
        guard case .panels = after else { return XCTFail("\(after)") }
    }
}
