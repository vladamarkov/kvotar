import XCTest
@testable import KvotarCore

/// The window's choices: each one typed change, saved only over the value it was worked out from.
final class PlanCheckChoiceTests: PlanCheckRuleTestCase {

    var reader: PlanCheckReader { PlanCheckReader(store: store, table: table) }

    func testEachChoiceIsOneChange() async throws {
        let at = date(end)
        let t = time(end)
        try await reader.save(.payer(.company), tool: .codex, account: codexKey, asOf: at)
        try await reader.save(.shared(true), tool: .codex, account: codexKey, asOf: at)
        try await reader.save(.price(amount: "18", currency: "USD", rows: ["codex-plus"], word: "plus"),
                              tool: .codex, account: codexKey, asOf: at)
        try await reader.save(.closeLine(stopRunID: 7), tool: .codex, account: codexKey, asOf: at)
        var stored = try await store.readPlanCheckState(tool: .codex, account: codexKey)
        XCTAssertEqual(stored.payer, .init(.company, at: t))
        XCTAssertEqual(stored.shared, .init(true, at: t))
        XCTAssertEqual(stored.enteredPrice, .init(amount: "18", currency: "USD", rows: ["codex-plus"],
                                                  word: "plus", at: t))
        XCTAssertEqual(stored.lineClosed, .init(stopRunID: 7, at: t))

        try await reader.save(.clearPrice, tool: .codex, account: codexKey, asOf: at)
        stored = try await store.readPlanCheckState(tool: .codex, account: codexKey)
        XCTAssertNil(stored.enteredPrice)
        XCTAssertEqual(stored.lineClosed, .init(stopRunID: 7, at: t))
        XCTAssertEqual(stored.payer?.value, .company, "the other choices stay")
    }

    /// A save in between wins: the choice is made again over it, not over the older value.
    func testASaveInBetweenIsKept() async throws {
        let store = self.store!
        let key = codexKey
        let between = PlanCheckState(payer: .init(.developer, at: time(end) - 60))
        var reader = self.reader
        let once = Once()
        reader.beforeWrite = {
            guard await once.first() else { return }
            try await store.writePlanCheckState(between, tool: .codex, account: key)
        }
        try await reader.save(.shared(true), tool: .codex, account: key, asOf: date(end))
        let stored = try await store.readPlanCheckState(tool: .codex, account: key)
        XCTAssertEqual(stored.payer?.value, .developer)
        XCTAssertEqual(stored.shared?.value, true)
    }

    func testThreeConflictsFail() async throws {
        let store = self.store!
        let key = codexKey
        var reader = self.reader
        let counter = ChoiceCounter()
        reader.beforeWrite = {
            let n = await counter.next()
            try await store.writePlanCheckState(.init(payer: .init(.developer, at: n)), tool: .codex, account: key)
        }
        do {
            try await reader.save(.shared(true), tool: .codex, account: key, asOf: date(end))
            XCTFail("three saves in between are a conflict")
        } catch is PlanCheckReader.Conflict {}
        let stored = try await store.readPlanCheckState(tool: .codex, account: key)
        XCTAssertNil(stored.shared, "nothing of the choice was written")
    }
}

extension PlanCheckChoiceTests {
    /// A value saved before "Hide this suggestion" was removed, with an active `notNow`: a read
    /// alone writes nothing, and the next real choice drops the old key and keeps every other
    /// part as it was, the edited one aside.
    func testAnOldNotNowKeyGoesAtTheNextSave() async throws {
        try await history(to: end)
        try await flush()
        let t = time(end) - 60
        let key = SQLiteStore.planCheckKey(tool: .codex, account: codexKey)
        let rest = """
            "adjustments":{"at":\(t),"ended":false,"value":["waited_for_reset"]},\
            "answer":{"at":\(t),"ended":false,"value":"a_few_times"},\
            "enteredPrice":{"amount":"18","at":\(t),"currency":"USD","rows":["codex-plus"],"word":"plus"},\
            "lineClosed":{"at":\(t),"ended":false,"stopRunID":31},\
            "payer":{"at":\(t),"ended":false,"value":"developer"},\
            "resetAnswers":[{"at":\(t),"before":\(t - 900),"ended":false,"limit":"weekly","resetAt":\(t - 600),"value":"denied"}],\
            "shared":{"at":\(t),"ended":false,"value":false}
            """
        let old = #"{"notNow":{"at":\#(t),"conclusion":"rule_3","ended":false,"stopRunID":31},"# + rest + "}"
        try await store.writeSetting(key: key, value: old)
        let before = try PlanCheckState.decoded(old)
        XCTAssertEqual(before, try PlanCheckState.decoded("{\(rest)}"))

        var quiet = reader
        let asked = ChoiceCounter()
        quiet.beforeWrite = { _ = await asked.next() }
        _ = try await quiet.read(tool: .codex, account: codexKey, asOf: date(end), calendar: utcCalendar)
        let writes = await asked.n
        XCTAssertEqual(writes, 0, "reading alone writes nothing")
        let unread = try await store.readSetting(key: key)
        XCTAssertEqual(unread, old, "the old bytes stay until an ordinary save")

        try await reader.save(.shared(true), tool: .codex, account: codexKey, asOf: date(end))
        let saved = try await store.readSetting(key: key)
        let raw = try XCTUnwrap(saved)
        XCTAssertFalse(raw.contains("notNow"))
        let after = try PlanCheckState.decoded(raw)
        var expected = before
        expected.shared = .init(true, at: time(end))
        XCTAssertEqual(after, expected)
        XCTAssertEqual(after.lineClosed?.stopRunID, 31)
        XCTAssertEqual(after.heldAdjustments, [.waitedForReset])
        XCTAssertEqual(after.resetAnswers?.count, 1)
    }


    /// What the developer chooses never reaches the log: not an answer, a payer, a price or the
    /// setting's key, on saves, on reads and on a refused save.
    func testChoicesAreNotLogged() async throws {
        let basename = "plan-choices-\(UUID().uuidString.prefix(8))"
        let url = Logger.logFileURL(basename: basename)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        Logger.useLogFile(basename: basename)
        defer { Logger.useLogFile(basename: ProductIdentity.logBasename) }
        try await history(to: end)
        try await flush()
        try await reader.save(.answer(.often), tool: .codex, account: codexKey, asOf: date(end))
        try await reader.save(.payer(.company), tool: .codex, account: codexKey, asOf: date(end))
        try await reader.save(.price(amount: "17.25", currency: "USD", rows: ["codex-plus"], word: "plus"),
                              tool: .codex, account: codexKey, asOf: date(end))
        try await reader.save(.closeLine(stopRunID: 4242), tool: .codex,
                              account: codexKey, asOf: date(end))
        _ = try await reader.read(tool: .codex, account: codexKey, asOf: date(end), calendar: utcCalendar)
        // An unreadable stored value is logged without its text.
        try await store.writeSetting(key: SQLiteStore.planCheckKey(tool: .codex, account: codexKey),
                                     value: "{often-17.25")
        _ = try await store.readPlanCheckState(tool: .codex, account: codexKey)
        let drained = expectation(description: "log write drained")
        Logger.currentFileWriterForTesting.drainForTesting { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 5)
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        for word in ["often", "17.25", "company", "plan_check.", "4242", "synthetic"] {
            XCTAssertFalse(text.contains(word), "\(word) reached the log")
        }
        XCTAssertTrue(text.contains("Plan check state unreadable"), "the unreadable value was logged, by name only")
    }
}

private actor ChoiceCounter {
    var n = 0
    func next() -> Int { n += 1; return n }
}
