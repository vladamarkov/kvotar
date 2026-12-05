import XCTest
import GRDB
@testable import KvotarCLI

/// The two starter queries over `quota_series` read each tester's live account per tool: the
/// account the newest `accounts` row of that tester and tool points at, or the rows that name no
/// account where it names none (Claude). Account keys are made-up strings.
final class StarterQueriesAccountTests: XCTestCase {

    private var work: URL!
    private var corpusPath: String { work.appendingPathComponent("corpus.db").path }

    override func setUpWithError() throws {
        work = try BundleFixture.makeWorkingDirectory()
    }

    override func tearDownWithError() throws {
        BundleFixture.cleanUp(work)
    }

    private func query(_ title: String) throws -> String {
        try XCTUnwrap(StarterQueries.all.first { $0.title.hasPrefix(title) }).sql
    }

    private func importBundle() throws {
        let now = Int(Date().timeIntervalSince1970)
        let t0 = now - 3_600
        let source = try BundleFixture.make(in: work, named: "alice-bundle", sql: [
            """
            CREATE TABLE accounts (tool TEXT, email TEXT, plan_type TEXT, updated_at INTEGER,
                                   account_key TEXT)
            """,
            "INSERT INTO accounts VALUES ('codex', NULL, 'team', \(now), 'key-synthetic-b')",
            "INSERT INTO accounts VALUES ('claude', NULL, 'max', \(now), NULL)",
            """
            CREATE TABLE quota_series (tool TEXT, polled_at INTEGER, primary_used_pct REAL,
                                       primary_resets_at INTEGER, account_key TEXT)
            """,
            "INSERT INTO quota_series VALUES ('codex', \(t0), 90, \(t0 + 18_000), NULL)",
            "INSERT INTO quota_series VALUES ('codex', \(t0 + 60), 100, \(t0 + 18_000), 'key-synthetic-a')",
            "INSERT INTO quota_series VALUES ('codex', \(t0 + 120), 20, \(t0 + 18_000), 'key-synthetic-b')",
            "INSERT INTO quota_series VALUES ('claude', \(t0), 40, \(t0 + 18_000), NULL)",
            """
            CREATE TABLE forecast_log (tool TEXT, computed_at INTEGER, forecast_tier TEXT,
                                       eta_to_100 INTEGER, primary_resets_at INTEGER,
                                       account_key TEXT)
            """,
            "INSERT INTO forecast_log VALUES ('codex', \(t0), 'full', \(t0 + 600), \(t0 + 18_000), 'key-synthetic-b')",
            "INSERT INTO forecast_log VALUES ('codex', \(t0), 'full', \(t0 + 600), \(t0 + 18_000), 'key-synthetic-a')",
        ])
        var reader = BundleReader()
        let store = try AnalysisStore(path: corpusPath)
        try store.importBundle(try reader.read(path: source.path), tester: "alice")
    }

    /// A bundle from before accounts were tracked: no `account_key` column anywhere.
    private func importOldBundle() throws {
        let now = Int(Date().timeIntervalSince1970)
        let t0 = now - 7_200
        let source = try BundleFixture.make(in: work, named: "alice-old-bundle", sql: [
            "CREATE TABLE accounts (tool TEXT, email TEXT, plan_type TEXT, updated_at INTEGER)",
            "INSERT INTO accounts VALUES ('codex', NULL, 'plus', \(t0))",
            """
            CREATE TABLE quota_series (tool TEXT, polled_at INTEGER, primary_used_pct REAL,
                                       primary_resets_at INTEGER)
            """,
            "INSERT INTO quota_series VALUES ('codex', \(t0), 55, \(t0 + 18_000))",
            "INSERT INTO quota_series VALUES ('codex', \(t0 + 60), 100, \(t0 + 18_000))",
            """
            CREATE TABLE forecast_log (tool TEXT, computed_at INTEGER, forecast_tier TEXT,
                                       eta_to_100 INTEGER, primary_resets_at INTEGER)
            """,
            "INSERT INTO forecast_log VALUES ('codex', \(t0), 'full', \(t0 + 600), \(t0 + 18_000))",
        ])
        var reader = BundleReader()
        let store = try AnalysisStore(path: corpusPath)
        try store.importBundle(try reader.read(path: source.path), tester: "alice")
    }

    func testStarterQueriesRunOnAnOldCorpusAndAMixedOne() throws {
        try importOldBundle()
        XCTAssertFalse(try BundleFixture.columns(corpusPath, table: "quota_series")
            .contains("account_key"))
        var series = try BundleFixture.rows(corpusPath, sql: try query("Utilization series"))
        XCTAssertEqual(series.map { $0["primary_used_pct"] as Double? }, [55, 100],
                       "before accounts were tracked, every reading counts")
        var verdict = try BundleFixture.rows(corpusPath, sql: try query("Verdict correctness"))
        XCTAssertEqual(verdict.first?["predictions"] as Int?, 1)
        XCTAssertEqual(verdict.first?["reached_100_by_eta"] as Int?, 1)

        try importBundle()
        series = try BundleFixture.rows(corpusPath, sql: try query("Utilization series"))
        XCTAssertEqual(series.filter { ($0["tool"] as String?) == "codex" }
            .map { $0["primary_used_pct"] as Double? }, [20], "the newest bundle's live account")
        verdict = try BundleFixture.rows(corpusPath, sql: try query("Verdict correctness"))
        XCTAssertEqual(verdict.first?["predictions"] as Int?, 1)
        XCTAssertEqual(verdict.first?["reached_100_by_eta"] as Int?, 0)
    }

    func testUtilizationSeriesReadsTheLiveAccount() throws {
        try importBundle()
        let rows = try BundleFixture.rows(corpusPath, sql: try query("Utilization series"))
        let codex = rows.filter { ($0["tool"] as String?) == "codex" }
            .map { $0["primary_used_pct"] as Double? }
        XCTAssertEqual(codex, [20], "only the live account's readings")
        let claude = rows.filter { ($0["tool"] as String?) == "claude" }
            .map { $0["primary_used_pct"] as Double? }
        XCTAssertEqual(claude, [40], "a tool that names no account reads its rows with none")
    }

    func testVerdictCorrectnessReadsTheLiveAccount() throws {
        try importBundle()
        let rows = try BundleFixture.rows(corpusPath, sql: try query("Verdict correctness"))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["predictions"] as Int?, 1,
                       "the other account's forecast is not counted")
        XCTAssertEqual(rows.first?["reached_100_by_eta"] as Int?, 0,
                       "the other account's 100 % is not the live account's")
    }
}
