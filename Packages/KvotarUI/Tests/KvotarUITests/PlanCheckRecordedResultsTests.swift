import XCTest
import CryptoKit
@testable import KvotarCore
@testable import KvotarUI

/// The result and the panel of every fixture, under several answers, follow-up lists and payers,
/// and of three records with many older readings, are what they were when they were recorded
/// (`Fixtures/plan-check-recorded.json`): the work done to read a large record quickly changed
/// none of them. Each is kept as a digest of an order-stable dump. Set
/// `KVOTAR_RECORD_PLAN_CHECK=1` to write the file again, only after a change meant to alter one.
@MainActor
final class PlanCheckRecordedResultsTests: XCTestCase {

    typealias F = PlanCheckFixtures

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    static let lists: [[PlanCheckChoice]] = [[]] + WorkAnswer.allCases.map { [.answer($0)] } + [
        [.answer(.often), .adjustments([.postponedWork])],
        [.answer(.aFewTimes), .adjustments([.boughtCredits]), .payer(.company)],
        [.payer(.developer), .answer(.never)],
        [.answer(.aFewTimes), .adjustments([.usedLessAI, .boughtCredits])],
    ]

    /// Every fixture of the window's list, then the records with many older readings, each with
    /// its prepared record: worked out on all cores.
    private func everyFixture() throws -> [F.Fixture] {
        let table = try PlanCheckTestTable.load()
        let names = F.names
        let made = Concurrently.map(Array(0..<(names.count + Shape.allCases.count))) { i -> F.Fixture? in
            i < names.count ? F.fixture(names[i], table: table) : Self.many(Shape.allCases[i - names.count], table: table)
        }
        return try made.enumerated().map { i, f in
            let f = try XCTUnwrap(f, i < names.count ? names[i] : "\(Shape.allCases[i - names.count])")
            _ = try XCTUnwrap(f.prepared, f.name)
            return f
        }
    }

    func testEveryResultAndPanelIsAsRecorded() throws {
        let work = try everyFixture().flatMap { f in
            (f.name == Self.many(name: .claudeLarge) ? [[], [.answer(.often)]] : Self.lists).map { (f, $0) }
        }
        // Each result's dump and its panel's, worked out on any core: a list the record can't
        // answer has none.
        let dumps = Concurrently.map(work.flatMap { f, list in [(f, list, false), (f, list, true)] }) { f, list, panel -> String? in
            let at = Int(f.context.now.timeIntervalSince1970)
            guard let result = f.prepared?.result(after: list, on: f.result.state, at: at) else { return nil }
            return panel ? Self.canonical(PlanCheckDisplay.panel(result, context: f.context)) : Self.canonical(result)
        }
        var found: [String: String] = [:]
        for (i, (f, list)) in work.enumerated() {
            guard let result = dumps[2 * i], let panel = dumps[2 * i + 1] else { continue }
            found["\(f.name) \(list)"] = Self.digest(result + "\n" + panel)
        }

        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/plan-check-recorded.json")
        if ProcessInfo.processInfo.environment["KVOTAR_RECORD_PLAN_CHECK"] == "1" {
            let data = try JSONSerialization.data(withJSONObject: found, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
            print("PLAN-CHECK-RECORDED wrote \(found.count)")
            return
        }
        let recorded = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
        XCTAssertEqual(Set(found.keys), Set(recorded.keys), "the same fixtures and lists")
        for (key, digest) in found.sorted(by: { $0.key < $1.key }) {
            XCTAssertEqual(digest, recorded[key], key)
        }
    }

    // MARK: An evaluation that takes an earlier one

    /// `input` at another time, or with other older evidence.
    nonisolated static func input(_ input: PlanCheck.Input, asOf: Date? = nil, older: EarlyLook.Older?? = nil) -> PlanCheck.Input {
        PlanCheck.Input(tool: input.tool, account: input.account, runs: input.runs, table: input.table,
                        asOf: asOf ?? input.asOf, calendar: input.calendar, state: input.state,
                        firstOwnReading: input.firstOwnReading, older: older ?? input.older,
                        windows: input.windows)
    }

    /// An evaluation that takes what an earlier one of the same account worked out gives the
    /// result a fresh one gives, and so the same panel: after one of the same record, one read an hour or
    /// a day earlier, and one whose 91 days began earlier, so it read more older readings.
    func testAnEvaluationThatTakesAnEarlierOneGivesTheSameResult() throws {
        let fixtures = try everyFixture()
        let lists: [[PlanCheckChoice]] = [[], [PlanCheckChoice.answer(.often)]]
        // The fresh result does not depend on the earlier evaluation: dumped once per list.
        let fresh = Concurrently.map(fixtures.flatMap { f in lists.map { (f, $0) } }) { f, list -> String? in
            let at = Int(f.context.now.timeIntervalSince1970)
            return f.prepared?.result(after: list, on: f.result.state, at: at).map { Self.canonical($0) }
        }
        var work: [(Int, String, PlanCheck.Input)] = []
        for (k, f) in fixtures.enumerated() {
            guard let input = f.prepared?.input else { continue }
            var earlier: [(String, PlanCheck.Input)] = [
                ("same", input),
                ("an hour before", Self.input(input, asOf: input.asOf - 3_600)),
                ("a day before", Self.input(input, asOf: input.asOf - 86_400)),
            ]
            if let older = input.older, let first = older.readings.map(\.at).min() {
                // The readings of the hour before this record's first: no longer in its 91 days.
                let more = older.readings + older.readings.filter { $0.at < first + 3_600 }.map { r in
                    EarlyLook.Older.Reading(at: r.at - 3_600, percent: r.percent, reset: r.reset.map { $0 - 3_600 },
                                            source: r.source, noAccount: r.noAccount, limit: r.limit,
                                            hourly: r.hourly)
                }
                earlier.append(("more older readings", Self.input(input, older: .some(
                    EarlyLook.Older(readings: more, words: older.words, planNow: older.planNow)))))
            }
            work += earlier.map { (k, $0.0, $0.1) }
        }
        // Each earlier evaluation, and the one that takes it, worked out on any core.
        let jobs = work
        let prepared = Concurrently.map(jobs) { k, _, before -> (PlanCheck.Prepared, Bool) in
            let previous = PlanCheck.prepare(before)
            let taken = PlanCheck.prepare(fixtures[k].prepared!.input, reusing: previous)
            var olderTaken = false
            if let kept = previous.memo.older?.value.olderOf, !kept.isEmpty,
               taken.memo.older?.value.olderSeries.values.first === previous.memo.older?.value.olderSeries.values.first {
                olderTaken = true
            }
            return (taken, olderTaken)
        }
        // Each list's dump on its own core: a large record's take seconds each.
        let dumps = Concurrently.map(prepared.indices.flatMap { i in lists.map { (i, $0) } }) { i, list -> String? in
            let f = fixtures[jobs[i].0]
            let at = Int(f.context.now.timeIntervalSince1970)
            return prepared[i].0.result(after: list, on: f.result.state, at: at).map { Self.canonical($0) }
        }
        var compared = 0
        var olderTaken = 0
        for (i, (k, name, _)) in jobs.enumerated() {
            if prepared[i].1 { olderTaken += 1 }
            for (j, list) in lists.enumerated() {
                let fresh = try XCTUnwrap(fresh[k * lists.count + j])
                let result = try XCTUnwrap(dumps[i * lists.count + j])
                // The panel is made from the result alone, with the same context.
                XCTAssertEqual(result, fresh, "\(fixtures[k].name), \(name), \(list)")
                compared += 1
            }
        }
        print("PLAN-CHECK-TAKEN compared=\(compared) olderTaken=\(olderTaken)")
        XCTAssertGreaterThan(compared, 250)
        // The older analysis was taken where the older evidence was the same.
        XCTAssertGreaterThan(olderTaken, 6)
    }

    // MARK: Records with many older readings

    enum Shape: CaseIterable, Sendable {
        /// Claude: about 90,000 older readings on the weekly, the 5-hour and one model's weekly.
        case claudeLarge
        /// Claude, about 6,000, with run-outs, gaps, a correction and hours' highest.
        case claude
        /// Codex, about 6,000, with run-outs, gaps and a window that ended early.
        case codex
    }

    /// The account's own runs in the last two days before the fixtures' end, and older readings
    /// for the 91 days before them.
    nonisolated static func many(name shape: Shape) -> String { "many-older-\(shape)" }

    nonisolated static func many(_ shape: Shape, table: PlanTable?) -> F.Fixture {
        let day = F.day, hour = F.hour
        let tool: Tool = shape == .codex ? .codex : .claude
        let r = F.Recorder(tool: tool, account: AccountKey(rawValue: "\(tool.rawValue):synthetic-many-older"))
        let firstRun = F.end - 2 * day
        r.history(from: firstRun, to: F.end, every: 35 * F.minute, plan: tool == .codex ? "plus" : "pro",
                  weekly: { t in 20 + ((t - firstRun) / (35 * F.minute)).rounded(.down) / 3 })
        let at = { (offset: TimeInterval) in Int(F.base.timeIntervalSince1970 + offset) }
        let model = PlanCheckLimit(slot: "secondary", model: "m-synthetic", seconds: nil)
        let every: TimeInterval = shape == .claudeLarge ? 262 : 3_900
        var readings: [EarlyLook.Older.Reading] = []
        var t = F.end - 91 * day + 60
        var k = 0
        while t < firstRun - 60 {
            defer { t += every; k += 1 }
            // Gaps: a quiet day every eleventh day, and six hours every fourth day.
            let d = Int(t / day)
            if shape != .claudeLarge, d % 11 == 0 || (d % 4 == 0 && Int(t.truncatingRemainder(dividingBy: day) / hour) < 6) {
                continue
            }
            let weeklyEnd = r.weeklyReset(t)
            let into = 1 - (weeklyEnd - t) / F.week
            // Every third week runs out for its last half day; one reading in 97 is corrected down.
            let full = shape != .claudeLarge && Int(weeklyEnd / F.week) % 3 == 0 && weeklyEnd - t < 12 * hour
            var weekly = full ? 100 : (into * 70 + Double(k % 5)).rounded()
            if k % 97 == 0, !full { weekly = max(0, weekly - 8) }
            let fiveEnd = t - t.truncatingRemainder(dividingBy: 5 * hour) + 5 * hour
            let five = shape != .claudeLarge && k % 53 < 3 ? 100 : (1 - (fiveEnd - t) / (5 * hour)) * 85
            readings.append(.init(at: at(t), percent: weekly, reset: at(weeklyEnd), source: .kvotar,
                                  limit: .accountWeekly))
            readings.append(.init(at: at(t), percent: five.rounded(), reset: at(fiveEnd), source: .kvotar,
                                  limit: .accountFiveHour))
            if tool == .claude {
                readings.append(.init(at: at(t + every / 2), percent: (weekly / 2).rounded(), reset: at(weeklyEnd),
                                      source: .kvotar, limit: model))
                let hourStart = at(t) - at(t) % 3_600
                if (hourStart / 3_600) % 7 == 0, at(t) - hourStart < Int(every) {
                    readings.append(.init(at: hourStart, percent: min(100, weekly + 6), reset: nil, source: .kvotar,
                                          limit: .accountWeekly, hourly: true))
                }
            }
        }
        if shape == .codex {
            // A window that ended early: the weekly falls to 2 a day before its deadline.
            let deadline = r.weeklyReset(firstRun - 20 * day)
            readings.append(.init(at: at(deadline - day), percent: 2, reset: at(deadline - day + F.week),
                                  source: .kvotar, limit: .accountWeekly))
        }
        let words = [EarlyLook.Older.Word(at: at(F.end - 91 * day + 30), word: tool == .codex ? "plus" : "pro")]
        let older = EarlyLook.Older(readings: readings, words: words, planNow: tool == .codex ? "plus" : "pro")
        let prepared = r.prepare(asOf: F.end, table: table, older: older)
        let context = PlanCheckDisplay.Context(email: "ana@example.com", table: table, now: F.base + F.end)
        return F.Fixture(name: many(name: shape), result: prepared.result(state: .init())!, context: context,
                         prepared: prepared)
    }

    // MARK: The dump

    nonisolated static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Every stored value, dictionaries and sets in a fixed order.
    nonisolated static func canonical(_ value: Any) -> String {
        var out = ""
        write(value, into: &out)
        return out
    }

    nonisolated private static func write(_ value: Any, into out: inout String) {
        let mirror = Mirror(reflecting: value)
        switch mirror.displayStyle {
        case .dictionary?, .set?:
            let items = mirror.children.map { canonical($0.value) }.sorted()
            out += "{" + items.joined(separator: ",") + "}"
        case .optional?:
            if let child = mirror.children.first { write(child.value, into: &out) } else { out += "nil" }
        default:
            if mirror.children.isEmpty {
                out += String(describing: value)
                return
            }
            out += "\(mirror.subjectType)("
            for child in mirror.children {
                out += (child.label ?? "_") + ":"
                write(child.value, into: &out)
                out += ";"
            }
            out += ")"
        }
    }
}
