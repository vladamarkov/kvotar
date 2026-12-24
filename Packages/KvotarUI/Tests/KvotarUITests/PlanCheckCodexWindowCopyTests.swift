import XCTest
import KvotarCore
@testable import KvotarUI

/// What the window says of Codex's weekly windows (docs/spec/plan-check-v2.md, "Weeks"): each
/// sentence claims only what the readings before a window's early end show, names the limit that
/// read high, dates the end by the window's last reading, and stays on the row of the limit it is
/// about. Synthetic histories run through the real rules.
final class PlanCheckCodexWindowCopyTests: XCTestCase {

    typealias F = PlanCheckFixtures
    private let d = F.day
    private let h = F.hour

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func day(_ t: TimeInterval) -> String { Fmt.monthDay(F.base + t) }

    /// One Codex window from `from`, due `due`, its readings every 4 hours to just before `end`:
    /// the weekly at `weekly`, model m1 at `model` on the last day; nil `end` leaves it open to `to`.
    private func window(_ r: F.Recorder, from: TimeInterval, due: TimeInterval, end: TimeInterval?,
                        to: TimeInterval = 0, weekly: Double = 10, model: Double? = nil) {
        var t = from
        let last = end.map { $0 - 2 * h } ?? to
        while t <= last {
            let late = end.map { t >= $0 - d } ?? false
            let models = model.map { [("m1", F.L(late ? $0 : 5, due))] } ?? []
            r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(late ? weekly : min(weekly, 10), due),
                            models: models, at: t), at: t)
            t += 4 * h
        }
    }

    private func run(asOf: TimeInterval, choices: [PlanCheckChoice] = [], state: PlanCheckState = .init(),
                     _ write: (F.Recorder) -> Void) throws -> (PlanCheckResult, PlanCheckPanel) {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        write(r)
        let at = Int(F.base.timeIntervalSince1970 + asOf)
        let state = choices.reduce(state) { $0.applying($1, at: at) }
        let result = r.evaluate(asOf: asOf, table: table, state: state)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + asOf)))
    }

    func testWithdrawalAfterImportShowsTheLastPercentageAndTheDayItEnded() throws {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let old = EarlyLook.Older.Reading(at: at(41 * d), percent: 93, reset: at(47 * d), source: .codexLog)
        r.write(r.codex(five: F.L(5, 42 * d + 5 * h), weekly: F.L(0, nil), at: 42 * d), at: 42 * d)
        window(r, from: 43 * d, due: 50 * d, end: nil, to: 44 * d)
        let result = r.evaluate(asOf: 44 * d, table: table,
                                older: .init(readings: [old], words: [F.word(40, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 44 * d))
        XCTAssertEqual(panel.heading, "One weekly allowance ran short.")
        XCTAssertEqual(panel.sentences.first,
                       "In the week to \(day(42 * d - 1)), your weekly limit reached 93% on \(day(41 * d)) and a reset got you through.")
    }

    func testAnUndatedImportedRiseNeverPromptsForAReset() throws {
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let older = EarlyLook.Older(readings: [
            .init(at: at(41 * d), percent: 93, reset: at(47 * d), source: .codexLog),
            .init(at: at(41 * d + h), percent: 94, reset: nil, source: .codexLog)
        ], words: [F.word(40, "plus")], planNow: "plus")
        window(r, from: 47 * d + h, due: 54 * d, end: nil, to: 48 * d)
        let result = r.evaluate(asOf: 48 * d, table: table, older: older)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 48 * d))
        XCTAssertTrue(result.resets.isEmpty)
        XCTAssertFalse(panel.sentences.contains { $0.contains("reset got you through") })
    }

    /// Coordinator finding 1: the only finished windows all ended early, at 90 %, 39 % and 12 %.
    /// None is full length, so nothing says the plan fits; the 90 % end is pressure and leads.
    func testOnlyEarlyEndedWindowsNeverSayFits() throws {
        let (result, panel) = try run(asOf: 51 * d) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 90)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 39)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 12)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        }
        XCTAssertFalse(panel.heading.lowercased().contains("fits"), panel.heading)
        if case .fits = result.conclusion { XCTFail("no full window") }
        // c6-2: one pressure window is not a pattern. It leads, dated by the window's own end,
        // and the line below says what is still missing; no advice to change plans.
        let ended = try XCTUnwrap(result.weeklyHistory.completed.first { $0.period.endedEarly && $0.period.start == Int(F.base.timeIntervalSince1970 + 40 * d) })
        XCTAssertEqual(panel.heading, "One weekly allowance ran short.")
        XCTAssertEqual(panel.sentences, ["In the week to \(day(TimeInterval(ended.period.end - 1) - F.base.timeIntervalSince1970)), your weekly limit reached 90% and a reset got you through.",
                                         "That alone doesn’t justify paying more."])
        // Thin evidence is Keep for now with the one fact, on the card too.
        XCTAssertEqual(panel.recommendation.heading, "Keep Plus for now")
        XCTAssertEqual(panel.recommendation.reason, "One early reset at 90% doesn’t justify paying more.")
        let (_, company) = try run(asOf: 51 * d, choices: [.payer(.company)]) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 90)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 39)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 12)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        }
        XCTAssertEqual(company.sentences.last, "That alone isn’t a reason to ask for more.")
        XCTAssertEqual(company.recommendation.reason, "One early reset at 90% isn’t a reason to ask for more.")
        XCTAssertFalse(panel.sentences.joined().contains("saved reset"), "nothing proves one: \(panel.sentences)")
        // Answered Often, before two watched weeks: the same fact leads the card and the tab.
        let (_, often) = try run(asOf: 51 * d, choices: [.answer(.often)]) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 90)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 39)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 12)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        }
        XCTAssertEqual(often.recommendation.heading, "Keep Plus for now")
        XCTAssertEqual(often.recommendation.reason, "One early reset at 90% doesn’t justify paying more.")
        // The whole tab keeps the dated reset, its percent and why it changes nothing, beside
        // the answer, and never says no limit was in the way.
        let tab = often.reasonLines(showFinding: true)
        XCTAssertEqual(Array(tab.prefix(3)), ["One weekly allowance ran short."] + panel.sentences, "\(tab)")
        XCTAssertTrue(tab.contains("This plan is tight for you."), "\(tab)")
        XCTAssertFalse(tab.contains("Your readings show no limit in the way."), "\(tab)")
        XCTAssertEqual(tab.count, Set(tab).count, "\(tab)")
    }

    /// Coordinator, c6-2: the same shape from older readings only (the windows before Kvotar's
    /// first run), the first at 90 % weekly. Under ruling 23c that early end is pressure: it
    /// leads, never "An earlier weekly reading reached 90%.", and no upgrade advice follows.
    func testAnOlderWindowThatEndedEarlyAt90LeadsAsPressure() throws {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        var older: [EarlyLook.Older.Reading] = []
        for (from, due, end, top) in [(40 * d, 47 * d, 43 * d, 90.0), (43 * d, 50 * d, 46 * d, 39), (46 * d, 53 * d, 49 * d, 12)] {
            var t = from
            while t <= end - 2 * h {
                older.append(.init(at: at(t), percent: t >= end - d ? top : min(top, 10), reset: at(due), source: .codexLog))
                t += 4 * h
            }
        }
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        let result = r.evaluate(asOf: 51 * d, table: table,
                                older: .init(readings: older, words: [F.word(30, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 51 * d))
        XCTAssertFalse(panel.heading.contains("earlier weekly reading"), panel.heading)
        XCTAssertEqual(panel.heading, "One weekly allowance ran short.")
        let first = try XCTUnwrap(panel.sentences.first)
        XCTAssertTrue(first.hasPrefix("In the week to ") && first.hasSuffix(", your weekly limit reached 90% and a reset got you through."), first)
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        let label = try XCTUnwrap(weekly.bars.first { $0.period.start == at(40 * d) }?.label)
        XCTAssertEqual(first, "In the week to \(label), your weekly limit reached 90% and a reset got you through.")
        XCTAssertEqual(panel.sentences.dropFirst().first, "That alone doesn’t justify paying more.")
        let said = (panel.sentences + [panel.heading]).joined(separator: " ")
        XCTAssertFalse(said.contains("larger allowance") || said.contains("Compare plans"), said)
        if case .shown = panel.advice { XCTFail("one pressure window is not a pattern: \(panel.advice)") }
    }

    /// Review fix 2: two windows cut short with model m1 at 97 % and the weekly limit at 30 %, in
    /// the last three finished windows. The heading names m1, never a saved reset, and counts
    /// the windows there are; the request dates each end by the window's last reading.
    func testAModelsHighReadingIsNamedAndNothingMoreIsClaimed() throws {
        let (result, panel) = try run(asOf: 53 * d, choices: [.payer(.company)]) { r in
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 30, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: 45 * d, weekly: 30, model: 97)
            window(r, from: 45 * d, due: 52 * d, end: nil, to: 52 * d - 2 * h)
            window(r, from: 52 * d, due: 59 * d, end: nil, to: 53 * d)
        }
        guard case .weeklyKeepsRunningOut = result.conclusion else {
            return XCTFail("\(result.conclusion)")
        }
        XCTAssertEqual(panel.heading, "Your m1 weekly limit keeps getting tight.")
        let said = (panel.sentences + panel.why.facts).joined(separator: " ")
        XCTAssertFalse(said.contains("saved reset"), said)
        XCTAssertFalse(said.contains("last 4 weeks"), "four windows are counted, but say so only if read: \(said)")
        XCTAssertTrue(panel.sentences.contains("A weekly window ended early with m1 at 97% in 2 of the last 4 windows."),
                      "\(panel.sentences)")
        let readings = try XCTUnwrap(panel.request?.facts.readings)
        for end in [42 * d, 45 * d] {
            XCTAssertTrue(readings.contains { $0.contains("the window was reset early on \(day(end - 2 * h)) with m1 at 97%") },
                          "\(readings)")
        }
        XCTAssertFalse(readings.joined().contains("saved reset"), "\(readings)")
        // Compare plans says the same of those windows: reset early, never a saved reset.
        let sheet = PlanCheckDisplay.compareSheet(panel.plans, target: nil, range: .four)
        let notes = sheet.limits.flatMap(\.rows).flatMap(\.notes)
        XCTAssertEqual(notes.filter { $0 == "Reset early" }.count, 2, "\(notes)")
        XCTAssertFalse((notes + sheet.summary).joined().contains("saved reset"), "\(notes) \(sheet.summary)")
        // Known gap 2: the 5-hour row, steady at 4 %, says nothing of the weekly windows' ends.
        let five = try XCTUnwrap(panel.limits.first { $0.limit.isFiveHour })
        XCTAssertFalse(five.filled.contains("cut it short"), five.filled)
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertTrue(weekly.filled.hasSuffix(" 2 ended early; both counted as pressure."), weekly.filled)
    }

    /// Review fix 2: a Yes on a window that ended at 12 % proves a saved reset was used, never
    /// that use passed one allowance.
    func testAYesAtALowReadingClaimsOnlyTheSavedReset() throws {
        func history(_ r: F.Recorder) {
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 12)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 49 * d - 2 * h)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 50 * d)
        }
        let (before, _) = try run(asOf: 50 * d, history)
        let reset = try XCTUnwrap(before.resets.first { $0.reset.windowEnd != nil }).reset
        let state = PlanCheckState().answeringReset(reset, value: .confirmed, at: Int(F.base.timeIntervalSince1970 + 50 * d))
        let (result, panel) = try run(asOf: 50 * d, state: state, history)
        XCTAssertEqual(result.conclusion, .weeklyOnce(.savedResetUsed))
        XCTAssertEqual(panel.heading, "You used a saved reset one week.")
        XCTAssertEqual(panel.sentences, ["You said a saved reset ended the window to \(day(42 * d - 2 * h)), at 12% used."])
        XCTAssertFalse(panel.sentences.joined().contains("passed"), "\(panel.sentences)")
    }

    // MARK: Review c5-2

    /// Fix 3: older readings at 92 % just before two windows' early ends, the deadline moving on
    /// each time; the first live reading in the third window. Two completed windows and nothing
    /// proves a saved reset: the panel, the weekly row and both dated request lines say what was
    /// read, and the request is not empty.
    func testOlderEarlyEndsAreSaidAsWhatWasRead() throws {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        var older: [EarlyLook.Older.Reading] = []
        for (from, due, end) in [(40 * d, 47 * d, 44 * d), (44 * d, 51 * d, 48 * d), (48 * d, 55 * d, 49 * d)] {
            var t = from
            while t < end {
                older.append(.init(at: at(t), percent: t == from ? 0 : 30, reset: at(due), source: .codexLog))
                t += 4 * h
            }
            if end - from == 4 * d { older.append(.init(at: at(end - 120), percent: 92, reset: at(due), source: .codexLog)) }
        }
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        window(r, from: 49 * d, due: 55 * d, end: nil, to: 52 * d, weekly: 10)
        let state = PlanCheckState().applying(.payer(.company), at: at(52 * d))
        let result = r.evaluate(asOf: 52 * d, table: table, state: state,
                                older: .init(readings: older, words: [F.word(30, "plus")], planNow: "plus"))
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 52 * d))
        guard case .weeklyKeepsRunningOut = result.conclusion else { return XCTFail("\(result.conclusion)") }
        let said = ([panel.heading] + panel.sentences + panel.why.facts).joined(separator: " ")
        XCTAssertFalse(said.contains("saved reset"), said)
        XCTAssertTrue(panel.sentences.contains { $0.hasPrefix("A weekly window ended early with the weekly limit at 92% in 2 of the last") },
                      "\(panel.sentences)")
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertTrue(weekly.filled.hasSuffix(" 2 ended early; both counted as pressure."), weekly.filled)
        let readings = try XCTUnwrap(panel.request?.facts.readings)
        for end in [44 * d, 48 * d] {
            XCTAssertTrue(readings.contains { $0.contains("the window was reset early on \(day(end - 120)) with the weekly limit at 92%") },
                          "\(readings)")
        }
        XCTAssertFalse(readings.joined().contains("saved reset"), "\(readings)")
    }

    /// Fix 5: two full windows, then one cut short with the weekly at 40 % and m1 at 97 %. The
    /// heading names m1, never the weekly limit that read 40 %.
    func testOneCutWithAModelHighNamesTheModel() throws {
        let (result, panel) = try run(asOf: 47 * d) { r in
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 40, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 47 * d, weekly: 20, model: 20)
        }
        XCTAssertEqual(result.conclusion, .weeklyOnce(.nearlyRanOut))
        XCTAssertFalse(panel.heading.contains("Your weekly limit"), panel.heading)
        XCTAssertTrue(panel.heading.contains("m1"), panel.heading)
        XCTAssertEqual(panel.sentences.first, "m1 was at 97% when the window to \(day(42 * d - 2 * h)) was reset.")
    }

    /// An early reset at 90 % or more in the last four completed windows is a fact of its own,
    /// said once, with its date, limit, percent and reset, whatever the answer and whatever older
    /// events exist: the same two full windows and m1's 97 % cut, alone and after an older
    /// window cut at 94 % and two full windows before them.
    func testARecentHighResetIsSaidOnceWhateverTheAnswerAndOlderEvents() throws {
        func recent(_ r: F.Recorder) {
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 40, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 47 * d, weekly: 20, model: 20)
        }
        let histories: [(String, (F.Recorder) -> Void)] = [
            ("alone", recent),
            ("after an older reset", { [self] r in
                window(r, from: 8 * d, due: 15 * d, end: 11 * d, weekly: 94, model: 20)
                window(r, from: 11 * d, due: 18 * d, end: nil, to: 18 * d - 2 * h, weekly: 20, model: 20)
                window(r, from: 18 * d, due: 25 * d, end: nil, to: 25 * d - 2 * h, weekly: 20, model: 20)
                recent(r)
            }),
        ]
        let date = day(42 * d - 2 * h)
        for (name, history) in histories {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let (result, panel) = try run(asOf: 47 * d, choices: answer.map { [.answer($0)] } ?? [], history)
                let label = "\(name) \(String(describing: answer)): \(result.conclusion)"
                let tab = panel.reasonLines(showFinding: true)
                let said = tab.filter { $0.contains("97%") }
                XCTAssertEqual(said.count, 1, "\(label): \(tab)")
                let line = said.first ?? ""
                XCTAssertTrue(line.contains("m1") && line.contains(date) && line.contains("reset"), "\(label): \(tab)")
                XCTAssertFalse(tab.contains { $0.contains(date) && !$0.contains("97%") }, "\(label): \(tab)")
                XCTAssertEqual(tab.count, Set(tab).count, "\(label): \(tab)")
            }
        }
    }

    /// Review c11-6, Must fix: the same m1 cut eight hours earlier, so its last reading falls on
    /// the day before the next window starts in the fixture zone. The one dated line names the
    /// week by the window's end and adds that reading's day (c11-8), each once, and says a saved
    /// reset only once the developer said Yes.
    func testARecentHighResetIsDatedByItsLastReadingAndSaysASavedResetOnlyOnYes() throws {
        let early = 8 * h
        func history(_ r: F.Recorder) {
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d - early, weekly: 40, model: 97)
            window(r, from: 42 * d - early, due: 49 * d - early, end: nil, to: 47 * d, weekly: 20, model: 20)
        }
        let (before, _) = try run(asOf: 47 * d, history)
        let reset = try XCTUnwrap(before.resets.first { $0.reset.windowEnd != nil }).reset
        let read = day(TimeInterval(reset.markAt) - F.base.timeIntervalSince1970)
        let next = day(42 * d - early)
        XCTAssertNotEqual(read, next, "the fixture must cross midnight")
        let yes = PlanCheckState().answeringReset(reset, value: .confirmed, at: Int(F.base.timeIntervalSince1970 + 47 * d))
        for (name, state) in [("unanswered", PlanCheckState()), ("Yes", yes)] {
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let (result, panel) = try run(asOf: 47 * d, choices: answer.map { [.answer($0)] } ?? [], state: state, history)
                let label = "\(name) \(String(describing: answer)): \(result.conclusion)"
                let tab = panel.reasonLines(showFinding: true)
                XCTAssertEqual(tab.filter { $0.contains("97%") }.count, 1, "\(label): \(tab)")
                XCTAssertEqual(tab.filter { $0.contains(read) }.count, 1, "\(label): \(tab)")
                let line = tab.first { $0.contains("97%") } ?? ""
                // c11-8: the week is named by the window's end, as its bar is; the reading's
                // own day follows, since it is another day.
                XCTAssertTrue(line.hasPrefix("In the week to \(next), m1 reached 97% on \(read) and "), "\(label): \(line)")
                XCTAssertEqual(tab.filter { $0.contains(next) }.count, 1, "\(label): \(tab)")
                XCTAssertEqual(line.contains("saved reset"), name == "Yes", "\(label): \(line)")
            }
        }
    }

    /// Review c11-6, first known gap: two recent high resets, the weekly limit at 94 % and m1 at
    /// 97 %. Each dated line names its own limit; none says "it".
    func testEachRecentHighResetNamesItsLimit() throws {
        let (result, panel) = try run(asOf: 50 * d) { r in
            window(r, from: 18 * d, due: 25 * d, end: nil, to: 25 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 32 * d, due: 39 * d, end: 35 * d, weekly: 94, model: 20)
            window(r, from: 35 * d, due: 42 * d, end: nil, to: 42 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 42 * d, due: 49 * d, end: 45 * d, weekly: 40, model: 97)
            window(r, from: 45 * d, due: 52 * d, end: nil, to: 50 * d, weekly: 20, model: 20)
        }
        let tab = panel.reasonLines(showFinding: true)
        let resets = tab.filter { $0.contains("got you through") && !$0.hasPrefix("A reset") }
        XCTAssertEqual(resets.count, 2, "\(result.conclusion): \(tab)")
        XCTAssertTrue(resets.contains { $0.contains("your weekly limit reached 94%") }, "\(tab)")
        XCTAssertTrue(resets.contains { $0.contains("m1 reached 97%") }, "\(tab)")
        XCTAssertFalse(tab.contains { $0.contains(" it reached") }, "\(tab)")
    }

    /// c11-8, item 1: the dated line names its week as the window's bar does, by the window's
    /// end, and adds the reading's own day only where it is another day. The m1 cut window ends
    /// at 00:06 local, its last reading the evening before; then the same cut ending at midday.
    func testTheResetLineNamesItsWeekAsItsBarDoes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let midnight = calendar.startOfDay(for: F.base + 42 * d).timeIntervalSince(F.base)
        for (name, end) in [("across midnight", midnight + 6 * 60), ("same day", midnight + 12 * h)] {
            func history(_ r: F.Recorder) {
                window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
                window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20, model: 20)
                window(r, from: 39 * d, due: 46 * d, end: end, weekly: 40, model: 97)
                window(r, from: end, due: end + 7 * d, end: nil, to: 47 * d, weekly: 20, model: 20)
            }
            for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                let (result, panel) = try run(asOf: 47 * d, choices: answer.map { [.answer($0)] } ?? [], history)
                let label = "\(name) \(String(describing: answer)): \(result.conclusion)"
                let reset = try XCTUnwrap(result.resets.first { $0.reset.windowEnd != nil }?.reset)
                let cut = try XCTUnwrap(result.weeklyHistory.assessment.first { $0.period.holds(reset.markAt) }?.period)
                let m1 = try XCTUnwrap(panel.limits.first { $0.limit.model == "m1" })
                let week = try XCTUnwrap(m1.bar(cut)?.label)
                XCTAssertEqual(week, day(end), label)
                let read = day(TimeInterval(reset.markAt) - F.base.timeIntervalSince1970)
                XCTAssertEqual(read == week, name == "same day", "\(label): the fixture's two dates")
                let line = read == week
                    ? "In the week to \(week), m1 reached 97% and a reset got you through."
                    : "In the week to \(week), m1 reached 97% on \(read) and a reset got you through."
                let tab = panel.reasonLines(showFinding: true)
                XCTAssertEqual(tab.filter { $0 == line }.count, 1, "\(label): \(tab)")
                XCTAssertEqual(tab.filter { $0.contains("97%") }.count, 1, "\(label): \(tab)")
            }
        }
    }

    /// Item 58 (R8): in Compare plans the same fixture's windows stay distinguishable: every row
    /// of a limit has its own label, two that end on one day by their ranges with times, and the
    /// spoken row says the same words.
    func testCompareRowsEndingOnOneDayStayDistinct() throws {
        for gap in [16 * h, 8 * h] {
            let (_, panel) = try run(asOf: 47 * d) { r in
                window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
                window(r, from: 32 * d, due: 39 * d, end: 36 * d, weekly: 94, model: 20)
                window(r, from: 36 * d, due: 43 * d, end: 41 * d, weekly: 40, model: 97)
                window(r, from: 41 * d, due: 48 * d, end: 41 * d + gap, weekly: 40, model: 97)
                window(r, from: 41 * d + gap, due: 48 * d + gap, end: nil, to: 47 * d, weekly: 20, model: 20)
            }
            let sheet = PlanCheckDisplay.compareSheet(panel.plans, target: nil, range: .eight)
            for limit in sheet.limits {
                let labels = limit.rows.map(\.label)
                XCTAssertEqual(Set(labels).count, labels.count, "\(gap / h)h \(limit.name): \(labels)")
                for row in limit.rows { XCTAssertTrue(row.spoken.hasPrefix(row.label + ":"), row.spoken) }
            }
            let ranged = sheet.limits.flatMap(\.rows).map(\.label).filter { !$0.hasPrefix("Week to ") }
            XCTAssertEqual(sheet.rangeLabels, !ranged.isEmpty)
            if gap == 8 * h { XCTAssertFalse(ranged.isEmpty, "the windows end on one day") }
        }
    }

    /// Review c11-7, Must fix: a weekly cut at 94 %, then two m1 windows cut at 97 %, the
    /// second replacing the first at once with a fresh seven-day deadline, 16 hours later (the
    /// review's input: the weeks end on two days) and 8 hours later (both end on one day, so the
    /// lines would read the same). Both m1 resets are said, told apart by their weeks or else by
    /// their readings' times, whatever the answer; each window still appears once.
    func testTwoWindowsWhoseLinesReadTheSameAreBothSaid() throws {
        for gap in [16 * h, 8 * h] {
            func history(_ r: F.Recorder) {
                window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
                window(r, from: 32 * d, due: 39 * d, end: 36 * d, weekly: 94, model: 20)
                window(r, from: 36 * d, due: 43 * d, end: 41 * d, weekly: 40, model: 97)
                window(r, from: 41 * d, due: 48 * d, end: 41 * d + gap, weekly: 40, model: 97)
                window(r, from: 41 * d + gap, due: 48 * d + gap, end: nil, to: 47 * d, weekly: 20, model: 20)
            }
            let (plain, _) = try run(asOf: 47 * d, history)
            let m1Resets = plain.resets.map(\.reset).filter { $0.windowEnd?.limit.model == "m1" }
            XCTAssertEqual(m1Resets.count, 2, "\(plain.resets)")
            let sameDay = day(41 * d) == day(41 * d + gap)
            XCTAssertEqual(sameDay, gap == 8 * h, "the fixture's week ends")
            let unanswered = PlanCheckState()
            let yes = m1Resets.reduce(unanswered) {
                $0.answeringReset($1, value: .confirmed, at: Int(F.base.timeIntervalSince1970 + 47 * d))
            }
            for (name, state) in [("unanswered", unanswered), ("Yes", yes)] {
                for answer in [nil] + WorkAnswer.allCases.map(Optional.some) {
                    let (result, panel) = try run(asOf: 47 * d, choices: answer.map { [.answer($0)] } ?? [], state: state, history)
                    let label = "\(gap / h)h \(name) \(String(describing: answer)): \(result.conclusion)"
                    let tab = panel.reasonLines(showFinding: true)
                    let m1 = tab.filter { $0.contains("m1 reached 97%") }
                    XCTAssertEqual(m1.count, 2, "\(label): \(tab)")
                    XCTAssertEqual(Set(m1).count, 2, "\(label): \(tab)")
                    for reset in m1Resets {
                        // Times only where the weeks alone don't tell the two apart.
                        let clock = Fmt.clock(Date(timeIntervalSince1970: TimeInterval(reset.markAt)))
                        XCTAssertEqual(m1.filter { $0.contains(" at \(clock) ") }.count, sameDay ? 1 : 0, "\(label) \(clock): \(tab)")
                    }
                    XCTAssertEqual(tab.filter { $0.contains("your weekly limit reached 94%") }.count, 1, "\(label): \(tab)")
                    XCTAssertEqual(tab.count, Set(tab).count, "\(label): \(tab)")
                }
            }
        }
    }

    /// Review c8, Must fix 3: two full weeks before the cut, the model reported only in the cut
    /// window. The heading names the model, so its row leads and the evidence line is its own.
    func testWithFullWeeksTheModelsHeadingLeadsWithTheModel() throws {
        let (result, panel) = try run(asOf: 47 * d) { r in
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 40, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 47 * d, weekly: 20)
        }
        XCTAssertEqual(result.conclusion, .weeklyOnce(.nearlyRanOut))
        XCTAssertEqual(panel.heading, "Your m1 weekly limit nearly ran out once.")
        XCTAssertEqual(panel.limits.first?.limit.model, "m1")
        XCTAssertTrue(panel.basis?.hasPrefix("M1 weekly readings · 1 of 3 weeks · ") == true, panel.basis ?? "nil")
    }

    /// The same with the model reported throughout: the model's row still leads.
    func testWithFullWeeksAndTheModelThroughoutTheModelLeads() throws {
        let (_, panel) = try run(asOf: 47 * d) { r in
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h, weekly: 20, model: 20)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 40, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 47 * d, weekly: 20, model: 20)
        }
        XCTAssertEqual(panel.limits.first?.limit.model, "m1")
        XCTAssertTrue(panel.basis?.hasPrefix("M1 weekly readings · All 3 weeks · ") == true, panel.basis ?? "nil")
    }

    /// Fix 5: no full window, and a Yes on a window that ended at 12 %: the heading says a saved
    /// reset was used, never that the window ended near its limit.
    func testAYesAtALowReadingWithNoFullWindowSaysASavedResetWasUsed() throws {
        func history(_ r: F.Recorder) {
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 12)
            window(r, from: 42 * d, due: 49 * d, end: nil, to: 44 * d)
        }
        let (before, _) = try run(asOf: 44 * d, history)
        let reset = try XCTUnwrap(before.resets.first { $0.reset.windowEnd != nil }).reset
        let state = PlanCheckState().answeringReset(reset, value: .confirmed, at: Int(F.base.timeIntervalSince1970 + 44 * d))
        let (_, panel) = try run(asOf: 44 * d, state: state, history)
        XCTAssertFalse(panel.heading.contains("near its limit"), panel.heading)
        XCTAssertEqual(panel.heading, "You used a saved reset one week.")
        XCTAssertEqual(panel.sentences.first, "You said a saved reset ended the window to \(day(42 * d - 2 * h)), at 12% used.")
    }

    /// Fix 5: the steady 5-hour row's week detail says nothing of the weekly window's early end;
    /// the weekly row's does.
    func testOnlyTheRowsAboutAWindowsEndSayItEndedEarly() throws {
        let (result, panel) = try run(asOf: 53 * d) { r in
            window(r, from: 25 * d, due: 32 * d, end: nil, to: 32 * d - 2 * h)
            window(r, from: 32 * d, due: 39 * d, end: nil, to: 39 * d - 2 * h)
            window(r, from: 39 * d, due: 46 * d, end: 42 * d, weekly: 30, model: 97)
            window(r, from: 42 * d, due: 49 * d, end: 45 * d, weekly: 30, model: 97)
            window(r, from: 45 * d, due: 52 * d, end: nil, to: 52 * d - 2 * h)
            window(r, from: 52 * d, due: 59 * d, end: nil, to: 53 * d)
        }
        let cut = try XCTUnwrap(result.weeklyHistory.completed.first { $0.period.endedEarly }).period
        let five = try XCTUnwrap(panel.limits.first { $0.limit.isFiveHour })
        let fiveLines = try XCTUnwrap(five.bar(cut)?.detail?.lines)
        XCTAssertFalse(fiveLines.joined().contains("Ended early"), "\(fiveLines)")
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertTrue(try XCTUnwrap(weekly.bar(cut)?.detail?.lines).contains { $0.hasPrefix("Ended early") })
    }

    /// Coordinator finding 2: a window that ended at 00:06 local is labelled by that day, not the
    /// day before.
    func testAWindowIsLabelledByItsOwnLocalEnd() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let midnight = calendar.startOfDay(for: F.base + 43 * d).timeIntervalSince(F.base)
        let end = midnight + 6 * 60
        let (result, panel) = try run(asOf: 48 * d) { r in
            window(r, from: 29 * d, due: 36 * d, end: nil, to: 36 * d - 2 * h)
            window(r, from: 36 * d, due: end, end: nil, to: end - 30 * 60)
            window(r, from: end, due: end + 7 * d, end: nil, to: 48 * d)
        }
        let ended = try XCTUnwrap(result.weeklyHistory.completed.first)
        XCTAssertEqual(ended.period.end, Int(F.base.timeIntervalSince1970 + end))
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertEqual(weekly.bar(ended.period)?.label, day(end))
    }

    /// Known gap 1: the open window chosen, then ended early on its third day. The opened week
    /// stays on that window, whose detail is still shown, not on the new window it overlaps most.
    @MainActor func testAnOpenedWindowFollowsItsStart() throws {
        let start = Int(F.base.timeIntervalSince1970)
        let due = start + 7 * Int(d)
        let cut = start + 3 * Int(d)
        let chosen = LimitWeeks.Week(start: start, end: due, isOpen: true, scheduledEnd: due)
        let ended = LimitWeeks.Week(start: start, end: cut, isOpen: false, scheduledEnd: due)
        let next = LimitWeeks.Week(start: cut, end: cut + 7 * Int(d), isOpen: true, scheduledEnd: cut + 7 * Int(d))
        func bar(_ w: LimitWeeks.Week) -> PlanCheckPanel.Bar {
            .init(period: w, label: "", percent: 10, short: "10%", spoken: "", earlier: false, ranOut: false,
                  detail: .init(title: "", lines: [], resets: []))
        }
        let row = PlanCheckPanel.LimitRow(limit: .accountWeekly, name: "Weekly", title: "", window: "", busiest: nil,
                                          filled: "", coverage: nil, bars: [bar(ended)], open: bar(next),
                                          leadingGaps: 0, gapCaption: nil, key: nil, resetNote: nil, spoken: "")
        XCTAssertEqual(PlanCheckViewModel.following(chosen, in: row)?.period, ended)
    }

    // MARK: c7, coordinator findings

    /// Weekly readings from day 31 only; OpenAI's reports name three earlier windows, the last
    /// cut short by the first read one. `fiveHourBefore`: Kvotar read the account (5-hour only)
    /// throughout those windows.
    private func lateWeekly(fiveHourBefore: Bool) throws -> (PlanCheckResult, PlanCheckPanel) {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        if fiveHourBefore {
            var t = 5 * d
            while t < 31 * d {
                r.write(r.codex(five: F.L(4, t + 5 * h), at: t), at: t)
                t += 4 * h
            }
        }
        window(r, from: 31 * d, due: 38 * d, end: nil, to: 38 * d - 2 * h)
        window(r, from: 38 * d, due: 45 * d, end: nil, to: 45 * d - 2 * h)
        window(r, from: 45 * d, due: 52 * d, end: nil, to: 48 * d)
        let reports: [LimitWeeks.WindowSource] = [
            .init(start: at(17 * d), scheduledEnd: at(24 * d), end: nil, width: 604_800),
            .init(start: at(24 * d), scheduledEnd: at(31 * d), end: nil, width: 604_800),
            .init(start: at(30 * d), scheduledEnd: at(37 * d), end: nil, width: 604_800),
        ]
        let result = r.evaluate(asOf: 48 * d, table: table, windows: reports)
        return (result, PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 48 * d)))
    }

    /// Finding 1 (ruling 23a): before the first window with a weekly reading there are no
    /// periods: no dated empty slots, on any row or surface; one quiet note says so.
    /// Finding 2: the note says what is true, no weekly readings, never "Before Kvotar's first
    /// reading", whether or not Kvotar was reading the account then.
    func testNoMadeUpSlotsBeforeTheFirstWeeklyReading() throws {
        for watched in [true, false] {
            let (result, panel) = try lateWeekly(fiveHourBefore: watched)
            let first = Int(F.base.timeIntervalSince1970 + 31 * d)
            XCTAssertEqual(result.weeklyHistory.completed.map(\.period.start).min(), first, "watched: \(watched)")
            XCTAssertTrue(result.weeklyHistory.limits.allSatisfy { $0.completed.allSatisfy { $0.period.start >= first } })
            XCTAssertTrue(result.evidence.weeks.accountWeeks.allSatisfy { $0.start >= first })
            for row in panel.limits {
                XCTAssertEqual(row.leadingGaps, 0, "\(row.title) watched: \(watched)")
                XCTAssertNil(row.gapCaption)
                XCTAssertFalse(row.bars.contains { $0.percent == nil }, "\(row.title): \(row.bars.map(\.label))")
            }
            let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
            XCTAssertEqual(weekly.coverage, "No weekly readings before \(day(31 * d)).", "watched: \(watched)")
            let five = try XCTUnwrap(panel.limits.first { $0.limit.isFiveHour })
            XCTAssertNil(five.coverage)
            let all = panel.limits.map { [$0.filled, $0.coverage ?? "", $0.spoken].joined(separator: " ") }.joined(separator: " ")
            XCTAssertFalse(all.contains("first reading") || all.contains("before Kvotar"), all)
        }
    }

    /// Finding 3: all three finished windows ended early, one under pressure (90 %), two not.
    /// The row says how many ended early, and separately how many counted.
    func testTheRowCountsEarlyEndsAndPressureApart() throws {
        let (_, panel) = try run(asOf: 51 * d) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 90)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 39)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 12)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        }
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertFalse(weekly.filled.contains("cut it short"), weekly.filled)
        XCTAssertTrue(weekly.filled.hasSuffix(" 3 ended early; 1 counted as pressure."), weekly.filled)
        let five = try XCTUnwrap(panel.limits.first { $0.limit.isFiveHour })
        XCTAssertFalse(five.filled.contains("ended early"), five.filled)
    }

    /// Review c8, Must fix 2: the same windows with the first at 100 %. Its end still counts as
    /// pressure: reaching 100 % never hides it from the early-end count.
    func testAnEarlyEndAtOneHundredStillCountsAsPressure() throws {
        let (_, panel) = try run(asOf: 51 * d) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 100)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 39)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 12)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 5)
        }
        let weekly = try XCTUnwrap(panel.limits.first { $0.limit.isAccount && $0.limit.isWeekly })
        XCTAssertEqual(weekly.filled, "Reached 100% in 1 of 3 weeks. 3 ended early; 1 counted as pressure.")
    }

    // MARK: Review c6-2

    /// Must 1: older log readings, three early ends at 12 %, 39 % and 14 %, then 4 % open; Yes on
    /// the first. A saved reset was used one week, at a low reading: never "near its limit", and
    /// no advice towards a larger allowance.
    func testALowYesOnOlderReadingsIsASavedResetAndNoAdvice() throws {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        var older: [EarlyLook.Older.Reading] = []
        for (from, due, end, top) in [(40 * d, 47 * d, 43 * d, 12.0), (43 * d, 50 * d, 46 * d, 39), (46 * d, 53 * d, 49 * d, 14)] {
            var t = from
            while t <= end - 2 * h {
                older.append(.init(at: at(t), percent: t >= end - d ? top : min(top, 10), reset: at(due), source: .codexLog))
                t += 4 * h
            }
        }
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 4)
        let old = EarlyLook.Older(readings: older, words: [F.word(30, "plus")], planNow: "plus")
        let before = r.evaluate(asOf: 51 * d, table: table, older: old)
        let first = try XCTUnwrap(before.resets.map(\.reset).filter { $0.windowEnd != nil }.min { $0.at < $1.at })
        XCTAssertEqual(first.windowEnd.map { Int($0.percent) }, 12)
        let state = PlanCheckState().answeringReset(first, value: .confirmed, at: at(51 * d))
        let result = r.evaluate(asOf: 51 * d, table: table, state: state, older: old)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 51 * d))
        XCTAssertEqual(panel.heading, "You used a saved reset one week.")
        let said = ([panel.heading] + panel.sentences).joined(separator: " ")
        XCTAssertFalse(said.contains("near its limit") || said.contains("larger allowance"), said)
        if case .shown = panel.advice { XCTFail("a low Yes is no reason to look at other plans: \(panel.advice)") }
    }

    /// Must 3: three windows each cut short after three days, then an open one; weekly steady at
    /// 10 %; m1 reported only in the first window, reaching 97 % on its last day. The heading names
    /// m1, so the evidence is m1's (1 of 3 weeks) and its row leads; new and older readings alike.
    func testTheModelHeadingLeadsWithTheModelsOwnRecord() throws {
        let at = { (t: TimeInterval) in Int(F.base.timeIntervalSince1970 + t) }
        let table = try PlanCheckTestTable.load()
        let (newResult, newPanel) = try run(asOf: 51 * d) { r in
            window(r, from: 40 * d, due: 47 * d, end: 43 * d, weekly: 10, model: 97)
            window(r, from: 43 * d, due: 50 * d, end: 46 * d, weekly: 10)
            window(r, from: 46 * d, due: 53 * d, end: 49 * d, weekly: 10)
            window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 10)
        }
        let m1 = try XCTUnwrap(newResult.weeklyHistory.limits.map(\.limit).first { $0.model == "m1" })
        // The same from older exact readings: the windows before Kvotar's first run.
        var older: [EarlyLook.Older.Reading] = []
        for (from, due, end, model) in [(40 * d, 47 * d, 43 * d, true), (43 * d, 50 * d, 46 * d, false), (46 * d, 53 * d, 49 * d, false)] {
            var t = from
            while t <= end - 2 * h {
                older.append(.init(at: at(t), percent: 10, reset: at(due), source: .codexLog))
                if model { older.append(.init(at: at(t), percent: t >= end - d ? 97 : 5, reset: at(due), source: .codexLog, limit: m1)) }
                t += 4 * h
            }
        }
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        window(r, from: 49 * d, due: 56 * d, end: nil, to: 51 * d, weekly: 10)
        let oldResult = r.evaluate(asOf: 51 * d, table: table,
                                   older: .init(readings: older, words: [F.word(30, "plus")], planNow: "plus"))
        let oldPanel = PlanCheckDisplay.panel(oldResult, context: .init(email: nil, table: table, now: F.base + 51 * d))
        for (name, panel) in [("new", newPanel), ("older", oldPanel)] {
            XCTAssertTrue(panel.heading.contains("m1"), "\(name): \(panel.heading)")
            let basis = try XCTUnwrap(panel.basis, name)
            XCTAssertTrue(basis.hasPrefix("M1 weekly readings · 1 of 3 weeks"), "\(name): \(basis)")
            XCTAssertEqual(panel.limits.first?.limit, m1, "\(name): \(panel.limits.map(\.title))")
        }
    }
}
