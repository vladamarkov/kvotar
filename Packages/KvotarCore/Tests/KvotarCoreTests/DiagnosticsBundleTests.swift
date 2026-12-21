import XCTest
import GRDB
@testable import KvotarCore

final class DiagnosticsBundleTests: XCTestCase {
    private var scratch: URL!
    private var logDirectory: URL!
    private var destination: URL!
    private var dbPath: String!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("kvotar-bundle-\(UUID().uuidString)", isDirectory: true)
        logDirectory = scratch.appendingPathComponent("logs", isDirectory: true)
        destination = scratch.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        dbPath = scratch.appendingPathComponent("kvotar.db").path
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
        DiagnosticsCapture.setEnabled(false)
    }

    /// The default tier carries aggregate facts and the logs — and, still, no database and no
    /// session file. A `.jsonl` sitting in the log directory is the case that matters: it holds
    /// transcripts, and the never-store rule (REV-52 §4) admits no carve-out for it.
    func testOrdinaryArchiveCarriesLogsButNoDatabaseAndNoSessionFile() async throws {
        try Data("a log line".utf8)
            .write(to: logDirectory.appendingPathComponent("kvotar.log"))
        try Data("private transcript".utf8)
            .write(to: logDirectory.appendingPathComponent("session.jsonl"))

        let archive = try await buildBundle(capture: false)
        let root = try await unzip(archive)
        let files = relativePaths(under: root)

        XCTAssertEqual(files, [
            "diagnostics-summary.json",
            "environment.txt",
            "logs/kvotar.log",
            "manifest.json",
            "WHAT_LOOKED_WRONG.txt",
        ])
        XCTAssertFalse(files.contains { $0.hasSuffix(".db") || $0.hasSuffix(".jsonl") })
    }

    /// An ordinary save, then an extended one in the same minute: each gets a file of its own,
    /// and the first keeps what it had, no database in it.
    func testTwoSavesInOneMinuteKeepBothArchives() async throws {
        let ordinary = try await buildBundle(capture: false)
        DiagnosticsCapture.setEnabled(true)
        let extended = try await buildBundle(capture: true)
        XCTAssertNotEqual(ordinary, extended)
        XCTAssertEqual(extended.lastPathComponent,
                       ordinary.deletingPathExtension().lastPathComponent + "-2.zip")
        let first = relativePaths(under: try await unzip(ordinary))
        let second = relativePaths(under: try await unzip(extended))
        XCTAssertFalse(first.contains("kvotar.db"), "the ordinary archive was not replaced")
        XCTAssertTrue(second.contains("kvotar.db"))
    }

    /// Many saves publishing one name at the same moment: each keeps a file of its own, with its
    /// own contents. None replaces another.
    func testSavesAtOnceNeverReplaceEachOther() async throws {
        let count = 24
        let sources = try (0..<count).map { i -> URL in
            let folder = scratch.appendingPathComponent("stage-\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("kvotar-diagnostics.zip")
            try Data("archive \(i)".utf8).write(to: file)
            return file
        }
        let directory = destination!
        let published = try await withThrowingTaskGroup(of: (Int, URL).self) { group in
            for (i, source) in sources.enumerated() {
                group.addTask {
                    (i, try DiagnosticsBundle.publish(source, named: "kvotar-diagnostics", in: directory))
                }
            }
            return try await group.reduce(into: [Int: URL]()) { $0[$1.0] = $1.1 }
        }
        XCTAssertEqual(Set(published.values).count, count, "each save has a name of its own")
        for (i, url) in published {
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "archive \(i)", url.lastPathComponent)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.filter { $0.hasSuffix(".zip") }.count, count, names.sorted().description)
    }

    func testAuthorizedArchiveAddsOnlySafetyFilteredExtendedPayloads() async throws {
        DiagnosticsCapture.setEnabled(true)
        let archive = try await buildBundle(capture: true)
        let root = try await unzip(archive)
        let extended = try String(
            contentsOf: root.appendingPathComponent("extended-payloads.json"), encoding: .utf8)

        XCTAssertTrue(extended.contains("<redacted>"))
        XCTAssertFalse(extended.contains("private prompt"))
        XCTAssertFalse(extended.contains("secret-token"))
    }

    /// The point of the consent window: inside it, the bundle carries the database an investigation
    /// actually needs, and the manifest declares it so the artifact is never a surprise.
    func testAuthorizedArchiveCarriesTheDatabaseAndDeclaresIt() async throws {
        DiagnosticsCapture.setEnabled(true)
        let archive = try await buildBundle(capture: true)
        let root = try await unzip(archive)

        XCTAssertTrue(relativePaths(under: root).contains("kvotar.db"))
        let manifest = try String(
            contentsOf: root.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("kvotar.db"), "manifest must list what it shipped")
    }

    /// The record of runs travels in the extended copy of the database, and only there: the
    /// ordinary bundle and its logs hold none of it.
    func testTheRunsTravelInTheExtendedCopyOnly() async throws {
        let store = try SQLiteStore(path: dbPath)
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 100, primaryResetsAt: now.addingTimeInterval(3_600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: true, accountKey: AccountKey(rawValue: "codex:synthetic")),
                                  now: now)

        DiagnosticsCapture.setEnabled(true)
        let extended = try await unzip(try await buildBundle(capture: true))
        let copy = try DatabaseQueue(path: extended.appendingPathComponent("kvotar.db").path)
        let runs = try await copy.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reading_runs") ?? 0
        }
        XCTAssertEqual(runs, 1)

        let ordinary = try await unzip(try await buildBundle(capture: false))
        for path in relativePaths(under: ordinary) {
            XCTAssertFalse(path.hasSuffix(".db"), path)
            let text = (try? String(contentsOf: ordinary.appendingPathComponent(path),
                                    encoding: .utf8)) ?? ""
            // The summary names the newest migration, `v34_saved_resets_and_units`, and nothing of a run.
            XCTAssertFalse(text.contains("\"slot\":"), path)
            XCTAssertFalse(text.contains("\"first\":["), path)
            XCTAssertFalse(text.contains("codex:synthetic"), path)
        }
    }

    /// What the developer told the plan check (an answer, who pays, a price) travels in the
    /// extended copy of the database, and only there: no other file of either bundle names it.
    func testThePlanCheckChoicesTravelInTheExtendedCopyOnly() async throws {
        let store = try SQLiteStore(path: dbPath)
        let account = AccountKey(rawValue: "codex:synthetic-choices")
        let at = Int(now.timeIntervalSince1970)
        try await store.writePlanCheckState(.init(
            answer: .init(.often, at: at), payer: .init(.company, at: at),
            enteredPrice: .init(amount: "17.5", currency: "USD", rows: ["codex-plus"], at: at)),
            tool: .codex, account: account)

        DiagnosticsCapture.setEnabled(true)
        let extended = try await unzip(try await buildBundle(capture: true))
        let copy = try DatabaseQueue(path: extended.appendingPathComponent("kvotar.db").path)
        let value = try await copy.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?",
                                arguments: [SQLiteStore.planCheckKey(tool: .codex, account: account)])
        }
        XCTAssertEqual(try PlanCheckState.decoded(try XCTUnwrap(value)).answer?.value, .often)
        for path in relativePaths(under: extended) where !path.hasSuffix(".db") {
            let text = (try? String(contentsOf: extended.appendingPathComponent(path), encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("17.5"), path)
            XCTAssertFalse(text.contains("\"often\""), path)
        }

        let ordinary = try await unzip(try await buildBundle(capture: false))
        for path in relativePaths(under: ordinary) {
            XCTAssertFalse(path.hasSuffix(".db"), path)
            let text = (try? String(contentsOf: ordinary.appendingPathComponent(path), encoding: .utf8)) ?? ""
            XCTAssertFalse(text.contains("17.5"), path)
            XCTAssertFalse(text.contains("plan_check."), path)
            XCTAssertFalse(text.contains("codex:synthetic-choices"), path)
        }
    }

    /// The past limit readings travel in the extended copy of the database, and only there.
    func testThePastReadingsTravelInTheExtendedCopyOnly() async throws {
        let store = try SQLiteStore(path: dbPath)
        let start = Int(now.timeIntervalSince1970)
        let reading = PastLimitReading(
            tool: .codex, source: .codexLog, account: nil, readAt: start - 86_400,
            limitKey: "model_synthetic_past", limitName: "Synthetic Past Limit", slot: .primary,
            usedPct: 77, resetsAt: start - 80_000, windowSeconds: 18_000)
        _ = try await store.importPastLimitReadings(.init(
            source: .codexLog, start: start,
            candidates: [.init(sessionId: nil,
                               headerAccount: AccountKey(rawValue: "codex:synthetic-past"),
                               reading: reading)]))

        DiagnosticsCapture.setEnabled(true)
        let extended = try await unzip(try await buildBundle(capture: true))
        let copy = try DatabaseQueue(path: extended.appendingPathComponent("kvotar.db").path)
        let rows = try await copy.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM past_limit_readings") ?? 0
        }
        XCTAssertEqual(rows, 1)

        let ordinary = try await unzip(try await buildBundle(capture: false))
        for path in relativePaths(under: ordinary) {
            XCTAssertFalse(path.hasSuffix(".db"), path)
            let text = (try? String(contentsOf: ordinary.appendingPathComponent(path),
                                    encoding: .utf8)) ?? ""
            for needle in ["codex:synthetic-past", "model_synthetic_past", "Synthetic Past Limit"] {
                XCTAssertFalse(text.contains(needle), "\(needle) in \(path)")
            }
        }
    }

    /// The other half of the same rule, and the one that protects a tester who never consented:
    /// no capture window, no database — whatever else changes.
    func testOrdinaryArchiveStillCarriesNoDatabase() async throws {
        let archive = try await buildBundle(capture: false)
        let root = try await unzip(archive)

        XCTAssertFalse(relativePaths(under: root).contains("kvotar.db"))
    }

    /// Raw logs stay out of both shapes: the log ring rotates on every launch, so what survives to
    /// export time is rarely the incident (REV-52 §1.2, P1-24).
    /// Inverted in STEP_135 from `testLogsAreExcludedEvenInsideTheConsentWindow`. REV-52 §1.2
    /// excluded logs because a ring rotating on every launch had usually discarded the incident by
    /// collection time; that reasoning was about the writer, and the writer changed. Every
    /// generation travels, plus the CLI's own file, and the manifest and `environment.txt` both
    /// name what was taken — an undeclared artifact in a bundle is how a reader stops trusting it.
    func testEveryLogGenerationTravelsAndIsDeclared() async throws {
        DiagnosticsCapture.setEnabled(true)
        try Data("current".utf8).write(to: logDirectory.appendingPathComponent("kvotar.log"))
        try Data("older".utf8).write(to: logDirectory.appendingPathComponent("kvotar.7.log"))
        try Data("cli".utf8).write(to: logDirectory.appendingPathComponent("kvotar-cli.log"))

        let archive = try await buildBundle(capture: true)
        let root = try await unzip(archive)
        let files = relativePaths(under: root)

        XCTAssertTrue(files.contains("logs/kvotar.log"))
        XCTAssertTrue(files.contains("logs/kvotar.7.log"), "rotated generations travel too")
        XCTAssertTrue(files.contains("logs/kvotar-cli.log"))

        let manifest = try String(
            contentsOf: root.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("logs/kvotar.7.log"))
        XCTAssertFalse(manifest.contains("intentionally excluded"))

        let environment = try String(
            contentsOf: root.appendingPathComponent("environment.txt"), encoding: .utf8)
        XCTAssertTrue(environment.contains("kvotar.7.log"))
        XCTAssertFalse(environment.contains("Logs collected:         none"))
    }

    /// An absent log directory must read as "nothing on disk", never as a silently empty bundle.
    func testAnEmptyLogDirectoryIsNamedInTheNotes() async throws {
        let archive = try await buildBundle(capture: false)
        let root = try await unzip(archive)
        let manifest = try String(
            contentsOf: root.appendingPathComponent("manifest.json"), encoding: .utf8)

        XCTAssertTrue(manifest.contains("No log files were found"))
    }

    func testManifestReportsIdentityCaptureAndSchema() async throws {
        DiagnosticsCapture.setEnabled(true)
        let archive = try await buildBundle(capture: true)
        let root = try await unzip(archive)
        let manifest = try JSONDecoder().decode(
            DiagnosticsBundle.Manifest.self,
            from: try Data(contentsOf: root.appendingPathComponent("manifest.json")))

        XCTAssertEqual(manifest.channel, "release")
        XCTAssertTrue(manifest.captureEnabled)
        XCTAssertEqual(manifest.appVersion, "0.2.0 (5)")
        XCTAssertEqual(manifest.database?.capturedPayloadsWindow, 1)
        XCTAssertEqual(manifest.database?.capturedPayloadsShapeKeeps, 0)
        XCTAssertEqual(manifest.database?.schemaMigration, "v34_saved_resets_and_units")
        XCTAssertTrue(manifest.contents.contains("extended-payloads.json"))
    }

    /// A database left at `v26` by the previous version is migrated when the app opens it, and
    /// the export carries its hourly summaries with the new account column.
    func testAuthorizedExportOfADatabaseFromBeforeTheRollupRebuild() async throws {
        try SQLiteStore.createDatabaseForTesting(path: dbPath, through: "v26_account_boundary") {
            try $0.execute(sql: """
                INSERT INTO history_rollups (tool, hour_start, snapshot_count, last_polled_at)
                VALUES ('codex', 1700000000, 2, 1700000100)
                """)
        }
        DiagnosticsCapture.setEnabled(true)
        let root = try await unzip(try await buildBundle(capture: true))
        let copy = try XCTUnwrap(relativePaths(under: root).first { $0.hasSuffix(".db") })
        let store = try SQLiteStore.openReadOnly(path: root.appendingPathComponent(copy).path)
        let rows = try await store.withPool { pool in
            try pool.read { db in
                try Row.fetchAll(db, sql: "SELECT tool, account_key FROM history_rollups")
                    .map { [$0["tool"] as String?, $0["account_key"] as String?] }
            }
        }
        XCTAssertEqual(rows, [["codex", nil]])
    }

    func testCaptureOffIsExplicitInManifest() async throws {
        let root = try await unzip(try await buildBundle(capture: false))
        let manifest = try JSONDecoder().decode(
            DiagnosticsBundle.Manifest.self,
            from: try Data(contentsOf: root.appendingPathComponent("manifest.json")))
        XCTAssertFalse(manifest.captureEnabled)
        XCTAssertTrue(manifest.notes.contains { $0.contains("OFF") })
        XCTAssertFalse(manifest.contents.contains("extended-payloads.json"))
    }

    /// STEP_133. The snapshot rides at the default tier and the manifest declares it, so a reader
    /// never has to guess whether the popover's cards were captured or merely absent.
    func testExplanationSnapshotIsWrittenWhenProvided() async throws {
        let snapshot = ExplanationSnapshot(
            takenAt: now, activeTab: "claude", peekDelayMs: 600, graceLeaveMs: 120,
            tools: [ExplanationSnapshot.ToolSnapshot(
                tool: "claude", stale: false, inputs: ["usedPct": "27%"],
                entries: [ExplanationSnapshot.Entry(
                    element: "E-01", site: "Account quota", label: "5-hour used", value: "27%",
                    cardText: "**5-hour window.**", liveLine: nil, liveDropReason: "noWindow")],
                anatomy: ExplanationSnapshot.Anatomy(
                    family: "resetsFirst", rows: [["Burn", "0.4% / min"]],
                    comparison: "runway vs reset", flip: nil))])

        let root = try await unzip(try await buildBundle(capture: false, explanation: snapshot))

        XCTAssertTrue(relativePaths(under: root).contains(ExplanationSnapshot.filename))
        let manifest = try String(
            contentsOf: root.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertTrue(manifest.contains(ExplanationSnapshot.filename),
                      "manifest must list what it shipped")

        let data = try Data(contentsOf: root.appendingPathComponent(ExplanationSnapshot.filename))
        let decoded = try JSONDecoder().decode(ExplanationSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.tools.first?.entries.first?.liveDropReason, "noWindow",
                       "the drop reason is the point — an on-screen silence with a written cause")
    }

    /// The absence is stated, not implied: a bundle with no snapshot must not read as a popover
    /// whose cards were all blank.
    func testAbsentExplanationSnapshotIsNamedInTheNotes() async throws {
        let root = try await unzip(try await buildBundle(capture: false))
        let manifest = try String(
            contentsOf: root.appendingPathComponent("manifest.json"), encoding: .utf8)
        XCTAssertFalse(relativePaths(under: root).contains(ExplanationSnapshot.filename))
        XCTAssertTrue(manifest.contains("Explanation snapshot absent"))
    }

    func testHumanPlaceholderAndEnvironmentFacts() async throws {
        let root = try await unzip(try await buildBundle(capture: false))
        let prompt = try String(
            contentsOf: root.appendingPathComponent("WHAT_LOOKED_WRONG.txt"), encoding: .utf8)
        let environment = try String(
            contentsOf: root.appendingPathComponent("environment.txt"), encoding: .utf8)
        XCTAssertTrue(prompt.contains("What looked wrong?"))
        XCTAssertTrue(environment.contains("Kvotar diagnostics"))
        XCTAssertTrue(environment.contains("Open at Login:          true"))
    }

    /// The bundle tells the user where to send it, and that address is the one constant the
    /// About panel reads too — never a second literal (STEP_236).
    func testWhatLookedWrongNamesTheSupportAddress() async throws {
        let root = try await unzip(try await buildBundle(capture: false))
        let prompt = try String(
            contentsOf: root.appendingPathComponent("WHAT_LOOKED_WRONG.txt"), encoding: .utf8)
        XCTAssertTrue(prompt.contains(ProductIdentity.supportEmail))
    }

    func testFilenameCarriesDateVersionBuildAndReleaseLabel() {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let stamp = formatter.string(from: now)
        XCTAssertEqual(
            DiagnosticsBundle.bundleName(version: "0.2.0 (5)", channel: .release, now: now),
            "Kvotar-diagnostics-\(stamp)-0.2.0-5-release")
    }

    /// The run and weekly writers failing log a line each, and the log that travels in the
    /// ordinary archive names neither the account nor anything else of the reading.
    func testAForcedWriterErrorLogsNoIdentifier() async throws {
        let basename = "reading-runs-\(UUID().uuidString.prefix(8))"
        Logger.useLogFile(basename: basename)
        defer {
            Logger.useLogFile(basename: ProductIdentity.logBasename)
            try? FileManager.default.removeItem(at: Logger.logFileURL(basename: basename))
        }
        let user = "sentinel-user-7d1e", workspace = "sentinel-ws-4b9a"
        let key = AccountKey.identified(tool: .codex, userId: user, workspaceId: workspace)
        let store = try SQLiteStore(path: dbPath)
        try await store.withPool { pool in
            try pool.write { db in
                for table in ["reading_runs", "weekly_series"] {
                    try db.execute(sql: """
                        CREATE TRIGGER fail_\(table) BEFORE INSERT ON \(table)
                        BEGIN SELECT RAISE(ABORT, 'forced'); END
                        """)
                }
            }
        }
        try await store.writePoll(snapshot: QuotaSnapshot(
            tool: .codex, primaryUsedPct: 0, primaryResetsAt: nil, primaryWindowSeconds: 18_000,
            secondaryUsedPct: 30, secondaryResetsAt: now.addingTimeInterval(4 * 86_400),
            secondaryWindowSeconds: 604_800, rateLimitReached: false, email: "sentinel@example.invalid",
            planType: "sentinel-plan",
            accountKey: key),
                                  now: now)
        let logURL = Logger.logFileURL(basename: basename)
        let marker = "forced-writer-probe-\(UUID().uuidString)"
        Logger.info(marker, component: .sqliteStore)
        for _ in 0..<100 where !(((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .contains(marker)) {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try FileManager.default.copyItem(
            at: logURL, to: logDirectory.appendingPathComponent("kvotar.log"))

        let root = try await unzip(try await buildBundle(capture: false))
        let logs = relativePaths(under: root).filter { $0.hasSuffix(".log") }
        XCTAssertFalse(logs.isEmpty)
        let text = try logs.map {
            try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        XCTAssertTrue(text.contains("Reading run not written"))
        XCTAssertTrue(text.contains("Weekly"), "the weekly writer's line is there too")
        for sentinel in [key.rawValue, user, workspace, "sentinel@example.invalid", "sentinel-plan"] {
            XCTAssertFalse(text.contains(sentinel), sentinel)
        }
    }

    /// Capture ends while the summary is being read: the save, approved for one permission, takes
    /// neither the retained replies nor the database copy. It expires, is turned off, or is turned
    /// off and on again under another permission. A save whose expiry could not be read is bound
    /// to no permission, so another one never authorizes it either.
    func testCaptureEndingDuringTheSummaryLeavesTheSensitivePartsOut() async throws {
        let approved = "1800086400"
        let endings: [(String, @Sendable (SQLiteStore) async throws -> Void)] = [
            ("expired", { _ in }),
            ("unreadable, then off then on", { store in
                try await store.writeSetting(key: DiagnosticsCapture.expiresAtSettingsKey,
                                             value: "1800172800")
            }),
            ("off", { store in
                try await store.writeSetting(key: DiagnosticsCapture.settingsKey, value: "0")
                DiagnosticsCapture.setEnabled(false)
            }),
            ("off then on", { store in
                try await store.writeSetting(key: DiagnosticsCapture.expiresAtSettingsKey,
                                             value: "1800172800")
            }),
        ]
        for (name, end) in endings {
            let store = try SQLiteStore(path: scratch.appendingPathComponent("\(UUID()).db").path)
            try await store.writeSetting(key: DiagnosticsCapture.settingsKey, value: "1")
            try await store.writeSetting(key: DiagnosticsCapture.expiresAtSettingsKey, value: approved)
            DiagnosticsCapture.setEnabled(true)
            // The clock the check uses: past the approved expiry only in the "expired" case.
            let checkAt = name == "expired" ? Date(timeIntervalSince1970: 1_800_086_401) : now
            // The save's plan as the app makes it: an unreadable expiry binds to nothing.
            let bound: String? = name.hasPrefix("unreadable") ? nil : approved
            let archive = try await DiagnosticsBundle.build(
                store: store,
                facts: .init(appVersion: "0.2.0 (5)", channel: .release,
                             notificationAuthorization: "authorized", openAtLogin: true),
                extended: true,
                isStillAuthorized: {
                    await DiagnosticsCapture.isStillAuthorized(
                        boundTo: bound, store: store, now: checkAt)
                },
                afterSummary: { try? await end(store) },
                logDirectory: logDirectory, destinationDirectory: destination, now: now)
            let root = try await unzip(archive)
            let files = relativePaths(under: root)
            XCTAssertFalse(files.contains { $0.hasSuffix(".db") }, name)
            XCTAssertFalse(files.contains("extended-payloads.json"), name)
            DiagnosticsCapture.setEnabled(false)
        }
    }

    /// The same check passing keeps the extended parts: the downgrade is the only change it makes.
    func testAnApprovedSaveThatStaysAuthorizedIsExtended() async throws {
        let approved = "1800086400"
        let store = try SQLiteStore(path: dbPath)
        try await store.writeSetting(key: DiagnosticsCapture.settingsKey, value: "1")
        try await store.writeSetting(key: DiagnosticsCapture.expiresAtSettingsKey, value: approved)
        DiagnosticsCapture.setEnabled(true)
        defer { DiagnosticsCapture.setEnabled(false) }
        let at = now
        let archive = try await DiagnosticsBundle.build(
            store: store,
            facts: .init(appVersion: "0.2.0 (5)", channel: .release,
                         notificationAuthorization: "authorized", openAtLogin: true),
            extended: true,
            isStillAuthorized: {
                await DiagnosticsCapture.isStillAuthorized(boundTo: approved, store: store, now: at)
            },
            logDirectory: logDirectory, destinationDirectory: destination, now: now)
        let files = relativePaths(under: try await unzip(archive))
        XCTAssertTrue(files.contains { $0.hasSuffix(".db") })
    }

    /// A save that began ordinary stays ordinary, also when capture is on by the time it is built.
    func testAnOrdinarySaveStaysOrdinaryWhenCaptureTurnsOnMeanwhile() async throws {
        DiagnosticsCapture.setEnabled(true)
        defer { DiagnosticsCapture.setEnabled(false) }
        let archive = try await buildBundle(capture: true, extended: false)
        let root = try await unzip(archive)
        XCTAssertFalse(relativePaths(under: root).contains { $0.hasSuffix(".db") })
        XCTAssertFalse(relativePaths(under: root).contains("extended-payloads.json"))
    }

    private func buildBundle(capture: Bool, extended: Bool? = nil,
                             explanation: ExplanationSnapshot? = nil) async throws -> URL {
        if !capture { DiagnosticsCapture.setEnabled(false) }
        let store = try SQLiteStore(path: dbPath)
        try await store.writeLifecycleEvent(.launch, appVersion: "0.2.0 (5)", occurredAt: now)
        try await store.writeRawPayload(
            tool: .claude, endpoint: DiagnosticsEndpoint.claudeUsage,
            body: Data(#"{"usage":42,"prompt":"private prompt","access_token":"secret-token"}"#.utf8),
            httpStatus: 200, capturedAt: now)
        let facts = DiagnosticsBundle.HostFacts(
            appVersion: "0.2.0 (5)", channel: .release,
            notificationAuthorization: "authorized", openAtLogin: true)
        return try await DiagnosticsBundle.build(
            store: store, facts: facts, extended: extended ?? capture, explanation: explanation,
            logDirectory: logDirectory, destinationDirectory: destination, now: now)
    }

    private func unzip(_ archive: URL) async throws -> URL {
        let out = scratch.appendingPathComponent("extract-\(UUID().uuidString)", isDirectory: true)
        let status = await ProcessRun.run(
            "/usr/bin/ditto", arguments: ["-x", "-k", archive.path, out.path], timeout: 30)
        XCTAssertEqual(status, 0)
        let entries = try FileManager.default.contentsOfDirectory(
            at: out, includingPropertiesForKeys: [.isDirectoryKey])
        return try XCTUnwrap(entries.first { $0.hasDirectoryPath })
    }

    private func relativePaths(under root: URL) -> Set<String> {
        var result: Set<String> = []
        let enumerator = FileManager.default.enumerator(atPath: root.path)
        while let path = enumerator?.nextObject() as? String {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory)
            if !isDirectory.boolValue { result.insert(path) }
        }
        return result
    }
}

final class DiagnosticsToolVersionProbeTests: XCTestCase {
    func testAVersionLineIsKept() {
        XCTAssertEqual(DiagnosticsBundle.versionLine("2.1.3 (Claude Code)\n"), "2.1.3 (Claude Code)")
        XCTAssertEqual(DiagnosticsBundle.versionLine("codex-cli 0.133.0"), "codex-cli 0.133.0")
    }

    func testProfileNoiseBeforeTheVersionIsSkipped() {
        let output = "Welcome back\nSOME_API_KEY=4nmttjOqSI6t0WcxH45kpIHDNXgKNlgBzgtZGQGL\n2.1.3 (Claude Code)\n"
        XCTAssertEqual(DiagnosticsBundle.versionLine(output), "2.1.3 (Claude Code)")
    }

    func testOutputWithNoVersionShapeIsDropped() {
        XCTAssertNil(DiagnosticsBundle.versionLine("SOME_API_KEY=4nmttjOqSI6t0WcxH45kpIHDNXgKNlgBzgtZGQGL"))
        XCTAssertNil(DiagnosticsBundle.versionLine("zsh: command not found: claude"))
        XCTAssertNil(DiagnosticsBundle.versionLine(nil))
        XCTAssertNil(DiagnosticsBundle.versionLine(""))
    }
}
