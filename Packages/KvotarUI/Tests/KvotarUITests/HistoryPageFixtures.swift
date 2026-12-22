import Foundation
import XCTest
import KvotarCore
@testable import KvotarUI

/// Synthetic limit and work facts for the History page's tests, and the pages they give. Every page
/// built through `page(...)` is kept, so the copy sweep can read every string of every page.
class HistoryPageTestCase: XCTestCase {

    typealias Facts = HistoryLimitFacts
    typealias Work = HistoryWorkFacts
    typealias Page = HistoryPage

    /// The pages this test built; each is swept for its copy when the test ends.
    private var built: [Page] = []

    override func tearDown() {
        for page in built {
            for problem in Self.copyProblems(page) { XCTFail("copy: \(problem)") }
        }
        built = []
        super.tearDown()
    }

    // MARK: The copy sweep

    /// What no string of the page may say (docs/spec/history.md, "Step C — the display model"): `lost`, `locked
    /// out`, `favourite`, a polling word; and a size of an allowance: a dollar, an amount of credits
    /// or tokens, or a figure other than a percentage, a count, a date or a length.
    static func copyProblems(_ page: Page) -> [String] {
        var problems: [String] = []
        for text in page.allStrings {
            if let word = bannedWord(in: text) { problems.append("\(word) in \(text)") }
        }
        for text in sizeChecked(page) {
            if let size = sizeToken(in: text) { problems.append("a size \(size) in \(text)") }
        }
        return problems
    }

    /// Every string of the page but the Work table's own figures, chosen by where each stands, never
    /// by its text: a `figure` line of a Work cell or block (tokens, est. token value), the value of
    /// a `ranked` line there, and what a square says on hover. Everything else is checked: every
    /// string outside the Work table, even one that reads like a Work figure, and in the Work table
    /// its labels, names, detail lines, and what a cell reads aloud without its figures.
    static func sizeChecked(_ page: Page) -> [String] {
        var out = [page.title, page.limitsHeading, page.workHeading, page.loadingText, page.noReportText,
                   page.eyebrow, page.headline, page.planCheckLink]
        out += page.periodLabels + page.toolNames + page.footerNotes
        out += page.coverage.values.flatMap { $0 } + page.workScope.values
        out += [page.supporting, page.partialMark, page.emptyLine, page.limitsEmptyLine, page.limitsCaution,
                page.squaresNote, page.squaresKey?.less, page.squaresKey?.more].compactMap { $0 }
        for row in page.limits {
            out.append(row.label)
            out += row.cells.flatMap { $0.lines.flatMap(\.strings) }
            out += row.cells.indices.map { page.spokenCell(row, column: $0) }
        }
        /// A Work line's words, without its figure.
        func words(_ line: HistoryPage.Line) -> String? {
            switch line.role {
            case .figure: return nil
            case .ranked(let name, _): return name
            default: return line.text
            }
        }
        for row in page.work {
            out.append(row.label)
            for (i, cell) in row.cells.enumerated() {
                out += cell.lines.compactMap(words)
                let tool = page.toolNames.indices.contains(i) ? [page.toolNames[i]] : []
                out.append(([row.label] + tool + cell.lines.compactMap(words)).joined(separator: ", "))
            }
            for block in row.across {
                out.append(block.name)
                out += block.lines.compactMap(words)
                out += (block.grid?.months ?? []).map(\.text) + (block.grid?.weekdays ?? []).map(\.text)
            }
        }
        return out
    }

    /// The words this page never says: `lost`, `locked out`, `favourite`, a polling word, the
    /// look round's (docs/spec/history.md, "Decided" 18 and 19): `Access closed`, `stop`, `ran out`,
    /// `partly seen`, `fallback`, `peaked`, and the `≈` sign; and the estimate's retired names,
    /// `cost` and `Est. API value` (docs/spec/estimated-value.md).
    static func bannedWord(in text: String) -> String? {
        for word in ["lost", "locked out", "favourite", "favorite", "access closed", "stops?", "ran out",
                     "partly seen", "fallback", "peaked", "costs?", "est\\. api value"]
        where text.range(of: "\\b\(word)\\b", options: [.regularExpression, .caseInsensitive]) != nil {
            return word
        }
        if text.contains("≈") { return "≈" }
        return UserCopyRules.pollingWord(in: text)
    }

    /// A figure that could be an allowance's size: a dollar or credit amount, a token figure, a
    /// decimal or grouped number. A percentage, a whole count, a day of a date, a length (`3h`,
    /// `40m`, `2d`) and a window's width (`5-hour`) are not; nor a name that holds a digit.
    static func sizeToken(in text: String) -> String? {
        // An amount: a number followed, in the same phrase, by credits, usage credits, tokens,
        // units or a currency sign. `Work went on with usage credits.` names no amount.
        for phrase in text.components(separatedBy: CharacterSet(charactersIn: ".;:·!?")).flatMap({
            $0.components(separatedBy: ", ")
        }) {
            if let amount = phrase.range(of: "\\d.*?(\\b(credits?|tokens?|units?)\\b|[$€£¥])",
                                         options: [.regularExpression, .caseInsensitive]) {
                return String(phrase[amount])
            }
        }
        let allowed = "^(\\d+%?|\\d+[dhm]|\\d+-(hour|day))$"
        // A count of sessions or threads is a count, grouped by thousands: `1,164 sessions`.
        let counted = text.replacingOccurrences(of: "\\b\\d{1,3}(,\\d{3})+ (sessions|threads)\\b", with: "N $2",
                                                options: .regularExpression)
        for raw in counted.split(whereSeparator: \.isWhitespace) {
            let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;·()"))
            if token.contains("$") { return token }
            guard let first = token.first, first.isNumber else { continue }
            if token.range(of: allowed, options: .regularExpression) == nil { return token }
        }
        return nil
    }

    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    /// The report clock: Dec 19, 2026, 15:00 in the calendar's zone. `30 days` is Nov 20 – Dec 19.
    lazy var now: Date = d("2026-12-19 15:00")
    let hour: TimeInterval = 3_600
    let day: TimeInterval = 86_400

    /// `2026-12-10` or `2026-12-10 09:30`, in the calendar's zone.
    func d(_ text: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = text.count > 10 ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        return f.date(from: text)!
    }

    func start(_ period: HistoryPeriod = .thirtyDays) -> Date { period.start(now: now, calendar: calendar) }

    // MARK: Limit facts

    func window(_ limit: Facts.Limit = .accountWeekly, end: String, peak: Double = 50, hit: String? = nil,
                access: Facts.Access = .unknown, seen: Bool = true, early: Bool = false,
                plans: (String?, String?) = ("pro", "pro"), changedInside: Bool? = false,
                earlier: Bool = false) -> Facts.Window {
        let endAt = d(end)
        let width: TimeInterval = switch limit {
        case .fiveHour: 5 * hour
        case .monthWindow, .monthPool: 30 * day
        default: 7 * day
        }
        let hitAt = hit.map(d)
        return Facts.Window(
            limit: limit, start: endAt - width, scheduledEnd: early ? endAt + day : endAt, actualEnd: endAt,
            endedEarly: early, peak: hitAt != nil ? max(peak, 100) : peak, firstHitAt: hitAt,
            hitFromEarlierReading: earlier, access: access, completeness: seen || hitAt != nil ? .seen : .partlySeen,
            lastReadAt: endAt - 60, planAtStart: plans.0, planAtEnd: plans.1, planAtHit: hitAt == nil ? nil : plans.1,
            planChangedInside: changedInside)
    }

    func closed(_ stops: Int, last: String? = nil, seconds: Int? = nil, withoutLength: Int = 0,
                stillClosed: Bool = false) -> Facts.Closed {
        Facts.Closed(stops: stops, lastAt: last.map(d), closedSeconds: seconds, withoutLength: withoutLength,
                     stillClosed: stillClosed)
    }

    /// `stops` / `readings`: where each record starts; by default long before every period.
    /// `recorded`: the readings hold one; by default, wherever a reading date, a window or an
    /// unplaced reading says so, and not where the readings were not read.
    func limits(_ tool: Tool = .claude, period: HistoryPeriod = .thirtyDays, closed: Facts.Closed? = nil,
                windows: [Facts.Window] = [], unplaced: Facts.Unplaced? = nil,
                changes: [HistoryReport.AccountChange] = [], stops: String? = "2025-01-01",
                readings: String? = "2025-01-01", earlierReadings: String? = nil,
                unread: Set<Facts.Unread> = [], recorded: Bool? = nil) -> Facts {
        let recorded = recorded ?? (unread.contains(.readings) ? nil
            : readings != nil || earlierReadings != nil || !windows.isEmpty || unplaced != nil)
        return Facts(tool: tool, start: start(period), end: now, closed: closed,
              windows: windows.filter { $0.actualEnd >= start(period) && $0.actualEnd < now }
                .sorted { $0.actualEnd < $1.actualEnd },
              unplacedWeekly: unplaced, changes: changes.filter { $0.at >= start(period) },
              coverage: .init(stopsFrom: stops.map(d), ownReadingsFrom: readings.map(d),
                              earlierReadingsFrom: earlierReadings.map(d)),
              unread: unread, readingsRecorded: recorded)
    }

    /// Weekly windows ending every 7 days back from `last`, newest last, with these peaks
    /// (oldest first).
    /// Weeks ending a week apart. A peak of 100 comes with its hit, a day before the week ended,
    /// as the readings give it: never a full reading that was not reached.
    func weeks(_ peaks: [Double], last: String = "2026-12-17", early: Bool = false) -> [Facts.Window] {
        let lastEnd = d(last)
        return peaks.enumerated().map { i, peak in
            let end = lastEnd - Double(peaks.count - 1 - i) * 7 * day
            return window(end: iso(end), peak: peak, hit: peak >= 100 ? iso(end - day) : nil, early: early)
        }
    }

    func iso(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    func change(_ kind: HistoryReport.AccountChange.Kind, _ at: String, type: String? = nil,
                old: String? = nil, new: String? = nil) -> HistoryReport.AccountChange {
        HistoryReport.AccountChange(at: d(at), kind: kind, windowType: type, oldValue: old, newValue: new)
    }

    // MARK: Work facts

    /// `activeDays` days with work, the newest yesterday, `tokens` spread over them.
    func work(_ tool: Tool = .claude, period: HistoryPeriod = .thirtyDays, tokens: Int = 1_200_000,
              activeDays: Int = 24, busiest: String? = nil, previous: Int? = nil, sessions: Int = 164,
              value: Double = 1_460, approximate: Bool = false, projects: [(String?, Int)]? = nil,
              models: [(String?, Int)]? = nil, recordsFrom: String? = "2025-01-01", covered: Bool? = nil,
              ownerKnown: Bool = true, on activeDates: [String]? = nil,
              daily: [(String, Int)]? = nil) -> Work {
        let periodStart = start(period)
        let total = dayCount(period)
        let today = calendar.startOfDay(for: now)
        var days: [Work.Day] = (0..<activeDays).map { i in
            Work.Day(start: today - Double(i + 1) * day, tokens: max(1, tokens / max(activeDays, 1)))
        }.reversed()
        if let activeDates {
            days = activeDates.map { Work.Day(start: d($0), tokens: max(1, tokens / activeDates.count)) }
        }
        if let daily {
            days = daily.map { Work.Day(start: d($0.0), tokens: $0.1) }.sorted { $0.start < $1.start }
        }
        if let busiest, let i = days.firstIndex(where: { $0.start == d(busiest) }) {
            days[i] = Work.Day(start: days[i].start, tokens: days[i].tokens + 1)
        } else if let busiest {
            days.append(Work.Day(start: d(busiest), tokens: tokens))
            days.sort { $0.start < $1.start }
        }
        let isCovered = covered ?? (recordsFrom.map { d($0) <= periodStart } ?? (total <= 30))
        return Work(
            tool: tool, start: periodStart, end: now, daysInRange: total,
            work: Work.Work(
                tokens: tokens, comparison: previous.map { .init(start: periodStart - Double(total) * day, previousTokens: $0) },
                days: days,
                // By default, shares of the total: never more than the total.
                topProjects: (projects ?? [("/work/kvotar", tokens * 3 / 4), ("/work/site", tokens / 6),
                                           (nil, tokens / 12)])
                    .map { Work.Project(name: $0.0, tokens: $0.1) },
                topModels: (models ?? [(tool == .codex ? "gpt-6-codex" : "claude-fable-5", tokens * 5 / 6),
                                       (nil, tokens / 6)])
                    .map { Work.Model(name: $0.0, tokens: $0.1) },
                sessions: sessions, value: value, valueIsApproximate: approximate),
            recordsFrom: recordsFrom.map(d), isCovered: isCovered, isUnread: false, ownerKnown: ownerKnown)
    }

    /// A tool whose work was read and held nothing.
    func noWork(_ tool: Tool = .claude, period: HistoryPeriod = .thirtyDays) -> Work {
        Work(tool: tool, start: start(period), end: now, daysInRange: dayCount(period), work: nil,
             recordsFrom: d("2025-01-01"), isCovered: true, isUnread: false, ownerKnown: true)
    }

    func unreadWork(_ tool: Tool = .claude, period: HistoryPeriod = .thirtyDays) -> Work {
        Work(tool: tool, start: start(period), end: now, daysInRange: dayCount(period), work: nil,
             recordsFrom: nil, isCovered: false, isUnread: true, ownerKnown: false)
    }

    func dayCount(_ period: HistoryPeriod) -> Int {
        let first = start(period), last = calendar.startOfDay(for: now)
        return (calendar.dateComponents([.day], from: first, to: last).day ?? 0) + 1
    }

    // MARK: Pages

    func page(_ limits: [Facts] = [], _ work: [Work] = [], period: HistoryPeriod = .thirtyDays,
              prices: String? = "2026-12-01") -> Page {
        for problem in Self.fixtureProblems(limits, work) { XCTFail("fixture: \(problem)") }
        let built = HistoryDisplay.page(
            limits: Dictionary(uniqueKeysWithValues: limits.map { ($0.tool, $0) }),
            work: Dictionary(uniqueKeysWithValues: work.map { ($0.tool, $0) }),
            period: period, now: now, calendar: calendar, pricesCheckedOn: prices)
        self.built.append(built)
        return built
    }

    /// Facts no real read gives: a full reading without its hit, or projects or a model with more
    /// tokens than the tool's total.
    static func fixtureProblems(_ limits: [Facts], _ work: [Work]) -> [String] {
        var problems: [String] = []
        for facts in limits {
            for w in facts.windows where w.firstHitAt == nil && w.peak >= 100 {
                problems.append("\(facts.tool.rawValue) peak \(w.peak) without a hit")
            }
        }
        for facts in work {
            guard let w = facts.work else { continue }
            for p in w.topProjects where p.tokens > w.tokens {
                problems.append("\(facts.tool.rawValue) project \(p.name ?? "-") \(p.tokens) over \(w.tokens)")
            }
            for m in w.topModels where m.tokens > w.tokens {
                problems.append("\(facts.tool.rawValue) model \(m.name ?? "-") \(m.tokens) over \(w.tokens)")
            }
            if w.topProjects.map(\.tokens).reduce(0, +) > w.tokens {
                problems.append("\(facts.tool.rawValue) projects add up to more than \(w.tokens)")
            }
        }
        return problems
    }

    func row(_ page: Page, _ label: String) -> Page.Row? { page.limits.first { $0.label == label } ?? page.work.first { $0.label == label } }

    /// One tool's cell of a row, as its lines' texts.
    func cell(_ page: Page, _ label: String, _ tool: Tool = .claude, file: StaticString = #filePath,
              line: UInt = #line) -> [String] {
        guard let row = row(page, label), let i = page.tools.firstIndex(of: tool) else {
            XCTFail("no \(label) cell for \(tool)", file: file, line: line)
            return []
        }
        return row.cells[i].texts
    }

    func labels(_ page: Page) -> [String] { page.limits.map(\.label) }
}
