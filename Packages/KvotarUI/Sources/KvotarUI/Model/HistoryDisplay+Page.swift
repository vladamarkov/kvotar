import Foundation
import KvotarCore

// The History page's display model (docs/spec/history-v2.md, "Step C"): every string of the page,
// built from each tool's limit facts and work facts. Pure: no store, no clock but `now`, no view.
// Every date is written in the injected calendar's time zone.
//
// One summary per tool decides, for each source, whether it was read and what it holds; the
// headline, the rows and the coverage lines all read that summary, so no two places can decide
// "none" or "not known" differently.
extension HistoryDisplay {

    // MARK: - Copy

    public static let pageTitle = "History"
    public static let limitsHeading = "Limits"
    public static let workHeading = "Work"
    /// The window's own words while the first read runs, and when there is nothing to show.
    public static let pageLoadingText = "Reading local records…"
    public static let pageNoReportText = "No local records yet."
    /// What stands in for any part of the record that could not be read. Never "none".
    public static let unreadSentence = "Kvotar couldn’t read its records just now"
    public static let planCheckLinkLabel = "Is your plan right? Plan Check ›"

    static let pageAccessClosedLabel = "Access closed"
    static let pageWeeklyLimitLabel = "Weekly limit"
    static let pageMonthlyLimitLabel = "Monthly limit"
    static let pageFiveHourLimitLabel = "5-hour limit"
    static let pageChangesLabel = "Changes"
    static let pageTokensLabel = "Tokens"
    static let pageActiveDaysLabel = "Active days"
    static let pageTopProjectsLabel = "Top projects by tokens"
    static let pageTopModelsLabel = "Top models by tokens"
    static let pageSessionsLabel = "Sessions and est. value"

    static let noLimitReadings = "No limit readings for these dates"
    static let noStopRecords = "No stop records for these dates"
    static let noStopRecorded = "No stop recorded"
    static let noLocalWork = "No local work"
    static let noLimitReadingsSentence = "Kvotar has no limit readings for these dates."

    /// The empty line of the window, for the period chosen: today's sentence with the period in
    /// place of its number of days.
    public static func emptyReportMessage(for period: HistoryPeriod) -> String {
        emptyReportMessage.replacingOccurrences(of: "\(HistoryReport.periodDays) days", with: period.label)
    }

    // MARK: - The page

    /// The whole page. `limits` and `work`: each tool's facts for the period; a tool missing from
    /// both has nothing. `pricesCheckedOn`: the price table's `yyyy-MM-dd` stamp, nil with no table.
    public static func page(limits: [Tool: HistoryLimitFacts], work: [Tool: HistoryWorkFacts],
                            period: HistoryPeriod, now: Date, calendar: Calendar,
                            pricesCheckedOn: String?) -> HistoryPage {
        let start = period.start(now: now, calendar: calendar)
        let summaries = Tool.allCases.map {
            ToolSummary(tool: $0, limits: limits[$0], work: work[$0], start: start, calendar: calendar)
        }.filter(\.hasColumn)
        let dates = PageDates(calendar: calendar, lastDay: now)
        let eyebrow = eyebrow(period: period, start: start, now: now, dates: dates)
        guard !summaries.isEmpty else {
            let empty = emptyReportMessage(for: period)
            return HistoryPage(
                title: pageTitle, periodLabels: HistoryPeriod.allCases.map(\.label), period: period,
                limitsHeading: limitsHeading, workHeading: workHeading, loadingText: pageLoadingText,
                noReportText: pageNoReportText, eyebrow: eyebrow, headline: empty, supporting: nil,
                partialMark: nil, tools: [], toolNames: [], coverage: [:], limits: [], work: [],
                footerNotes: [], planCheckLink: planCheckLinkLabel, emptyLine: empty)
        }
        let lead = headline(summaries, period: period, dates: dates)
        var coverage: [Tool: String] = [:]
        for s in summaries { coverage[s.tool] = coverageLine(s, dates: dates) }
        return HistoryPage(
            title: pageTitle, periodLabels: HistoryPeriod.allCases.map(\.label), period: period,
            limitsHeading: limitsHeading, workHeading: workHeading, loadingText: pageLoadingText,
            noReportText: pageNoReportText, eyebrow: eyebrow, headline: lead.headline,
            supporting: lead.supporting, partialMark: partialMark(summaries, dates: dates),
            tools: summaries.map(\.tool), toolNames: summaries.map(\.name), coverage: coverage,
            limits: limitRows(summaries, dates: dates),
            work: workRows(summaries, period: period, dates: dates, pricesCheckedOn: pricesCheckedOn),
            footerNotes: footerNotes(summaries, pricesCheckedOn: pricesCheckedOn),
            planCheckLink: planCheckLinkLabel, emptyLine: nil)
    }

    // MARK: - One tool, summed up once

    /// The kinds of limit the headline can name, longest first.
    enum LimitKind: CaseIterable {
        case weekly, monthWindow, monthPool, model, fiveHour
    }

    /// One tool's sources, each read or not, and what each holds. A source that was not read
    /// holds nothing here and says so (`…Unread`); nothing built from the summary may then call it
    /// none.
    struct ToolSummary {
        typealias Windows = HistoryLimitFacts.Windows

        let tool: Tool
        let limits: HistoryLimitFacts?
        let workFacts: HistoryWorkFacts?
        let start: Date
        let calendar: Calendar

        let stopsUnread: Bool
        let readingsUnread: Bool
        /// The account's and the models' weeks: the readings, and Codex's recorded week ends.
        let weeksUnread: Bool
        let changesUnread: Bool
        let workUnread: Bool

        /// Nil when not read or not watched.
        let closed: HistoryLimitFacts.Closed?
        let weekly: Windows?
        let models: [HistoryLimitFacts.ModelLimit]
        let monthWindow: Windows?
        let monthPool: Windows?
        let fiveHour: Windows?
        let work: HistoryWorkFacts.Work?

        init(tool: Tool, limits: HistoryLimitFacts?, work: HistoryWorkFacts?, start: Date,
             calendar: Calendar) {
            self.tool = tool
            self.limits = limits
            self.workFacts = work
            self.start = start
            self.calendar = calendar
            let unread = limits?.unread ?? []
            stopsUnread = unread.contains(.stops)
            readingsUnread = unread.contains(.readings)
            weeksUnread = readingsUnread || unread.contains(.weekEnds)
            changesUnread = unread.contains(.changes)
            workUnread = work?.isUnread ?? false
            closed = stopsUnread ? nil : limits?.closed
            weekly = weeksUnread ? nil : limits?.weekly
            models = weeksUnread ? [] : limits?.models ?? []
            monthWindow = readingsUnread ? nil : limits?.monthWindow
            monthPool = stopsUnread ? nil : limits?.monthPool
            fiveHour = readingsUnread ? nil : limits?.fiveHour
            self.work = workUnread ? nil : work?.work
        }

        var name: String { tool.tabLabel }
        var possessive: String { "\(name)’s" }

        /// Limit facts with anything in them, or a part not read.
        var hasLimits: Bool { !(limits?.isEmpty ?? true) }
        var hasColumn: Bool { hasLimits || work != nil || workUnread }
        /// The stop record was read and reaches the period.
        var watched: Bool { closed != nil }
        var closings: Int { closed?.stops ?? 0 }
        var anythingUnread: Bool { !(limits?.unread.isEmpty ?? true) || workUnread }
        /// The work was read, and is one known account's or not.
        var workRead: Bool { workFacts != nil && !workUnread }
        var covered: Bool? { workRead ? workFacts?.isCovered : nil }

        /// The monthly shape the row shows: the provider window when one ended in the period,
        /// else the calendar month.
        var monthly: (windows: Windows, isPool: Bool)? {
            if let monthWindow { return (monthWindow, false) }
            return monthPool.map { ($0, true) }
        }

        /// The model whose limit was reached most often: by count, then by name, unnamed last.
        var topReachedModel: HistoryLimitFacts.ModelLimit? {
            models.filter { !$0.windows.reached.isEmpty }.min { a, b in
                if a.windows.reached.count != b.windows.reached.count {
                    return a.windows.reached.count > b.windows.reached.count
                }
                switch (a.name, b.name) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.key < b.key
                }
            }
        }

        /// The reached windows of one kind. Models: of every model, for choosing the tool.
        func reached(_ kind: LimitKind) -> [HistoryLimitFacts.Reached] {
            switch kind {
            case .weekly: return weekly?.reached ?? []
            case .monthWindow: return monthWindow?.reached ?? []
            case .monthPool: return monthPool?.reached ?? []
            case .model: return models.flatMap(\.windows.reached)
            case .fiveHour: return fiveHour?.reached ?? []
            }
        }

        /// The hits the headline counts for this tool: of models, the one it names.
        func counted(_ kind: LimitKind) -> [HistoryLimitFacts.Reached] {
            kind == .model ? topReachedModel?.windows.reached ?? [] : reached(kind)
        }
    }

    // MARK: - Eyebrow

    /// `Last 30 days · Nov 20 – Dec 19, 2026`; both years where they differ.
    static func eyebrow(period: HistoryPeriod, start: Date, now: Date, dates: PageDates) -> String {
        let last = dates.calendar.startOfDay(for: now)
        let sameYear = dates.calendar.component(.year, from: start) == dates.calendar.component(.year, from: last)
        let first = sameYear ? dates.monthDay(start) : dates.monthDayYear(start)
        return "Last \(period.label) · \(first) – \(dates.monthDayYear(last))"
    }

    // MARK: - Headline

    static func headline(_ tools: [ToolSummary], period: HistoryPeriod,
                         dates: PageDates) -> (headline: String, supporting: String?) {
        // 1 and 2: access closed.
        let closing = tools.filter { $0.closings > 0 }
        if closing.count == 1, let s = closing.first, let closed = s.closed {
            var parts: [String] = []
            if let last = closed.lastAt { parts.append("Last on \(dates.monthDay(last)).") }
            if let seconds = closed.closedSeconds { parts.append("\(length(seconds)) unavailable in total.") }
            for other in tools where other.tool != s.tool {
                // Only where the other tool's stops were read, and watched for the whole period.
                guard let c = other.closed, c.stops == 0, let from = other.limits?.coverage.stopsFrom,
                      from <= other.start else { continue }
                parts.append("\(other.name): no stop recorded.")
            }
            return ("\(s.name) access closed \(times(closed.stops))", sentence(parts))
        }
        if closing.count > 1 {
            let total = closing.map(\.closings).reduce(0, +)
            var parts = [closing.map { "\($0.name) \(times($0.closings))" }.joined(separator: ", ") + "."]
            if let last = closing.compactMap(\.closed?.lastAt).max() {
                parts.append("Last on \(dates.monthDay(last)).")
            }
            return ("Access closed \(times(total))", sentence(parts))
        }
        // 3: a limit reached, the longest kind first.
        if let kind = LimitKind.allCases.first(where: { k in tools.contains { !$0.reached(k).isEmpty } }) {
            return reachedHeadline(kind, tools)
        }
        let newest = newestWeekLine(tools, dates: dates)
        // 4: stops watched, nothing reached.
        let watched = tools.filter(\.watched)
        if !watched.isEmpty {
            if watched.count == tools.count { return (noStopRecorded, newest) }
            return (watched.map { "\($0.name): no stop recorded" }.joined(separator: ", "), newest)
        }
        // 5a: the work, over the tools whose work was read.
        let read = tools.filter(\.workRead)
        if read.contains(where: { $0.work != nil }) {
            var days = Set<Date>()
            for s in read { for day in s.work?.days ?? [] { days.insert(day.start) } }
            let count = days.count
            let noun = count == 1 ? "active day" : "active days"
            var line = "\(count) \(noun)"
            if read.allSatisfy({ $0.covered == true }), let total = read.first?.workFacts?.daysInRange {
                line += " out of \(total)"
            }
            if read.count < tools.count, tools.contains(where: \.workUnread) {
                line = read.map(\.name).joined(separator: " and ") + ": " + line
            }
            let quiet = tools.allSatisfy { !$0.hasLimits } && !tools.contains(where: \.anythingUnread)
            return (line, quiet ? noLimitReadingsSentence : newest)
        }
        // 5b: no work either.
        if tools.contains(where: \.anythingUnread) { return (unreadSentence, nil) }
        return (noStopRecords, newest)
    }

    /// Rule 3: one tool named, the one with more hits of the kind (tie: Claude). The other tool's
    /// own count of the same kind follows; then what the stop record says of the named tool's
    /// hits.
    private static func reachedHeadline(_ kind: LimitKind,
                                        _ tools: [ToolSummary]) -> (headline: String, supporting: String?) {
        let ranked = tools.filter { !$0.reached(kind).isEmpty }
            .sorted { $0.reached(kind).count > $1.reached(kind).count }
        let lead = ranked[0]
        let hits = lead.counted(kind)
        let headline: String
        switch kind {
        case .weekly: headline = "\(lead.possessive) weekly limit was reached \(times(hits.count))"
        case .monthWindow: headline = "\(lead.possessive) monthly limit was reached \(times(hits.count))"
        case .monthPool: headline = "\(lead.possessive) calendar-month limit was reached \(times(hits.count))"
        case .fiveHour: headline = "\(lead.possessive) 5-hour limit was reached \(times(hits.count))"
        case .model:
            if let name = lead.topReachedModel?.name {
                headline = "\(lead.possessive) \(name) weekly limit was reached \(times(hits.count))"
            } else {
                headline = "One of \(lead.possessive) model limits was reached \(times(hits.count))"
            }
        }
        var parts: [String] = []
        let other = ranked.dropFirst().first
        if let other {
            let count = times(other.counted(kind).count)
            if kind == .model {
                parts.append(other.topReachedModel?.name.map { "\(other.possessive) \($0) weekly limit \(count)." }
                             ?? "One of \(other.possessive) model limits \(count).")
            } else {
                parts.append("\(other.possessive) \(count).")
            }
        }
        if let said = access(lead, hits) {
            // The plain sentence only where it holds for every hit mentioned.
            let holdsForOther = other.map { o in access(o, o.counted(kind)).map { $0.rank >= said.rank } ?? false } ?? true
            parts.append(holdsForOther ? said.plain : said.named(lead.possessive))
        }
        return (headline, sentence(parts))
    }

    /// What the stop record says of every one of these hits, where it says the same of all.
    struct AccessWords {
        /// 2: work went on with usage credits; 1: access stayed open.
        let rank: Int
        var plain: String { rank == 2 ? "Work went on with usage credits." : "Access stayed open." }
        func named(_ possessive: String) -> String {
            rank == 2 ? "\(possessive) work went on with usage credits." : "\(possessive) access stayed open."
        }
    }

    static func access(_ s: ToolSummary, _ hits: [HistoryLimitFacts.Reached]) -> AccessWords? {
        guard !s.stopsUnread, !hits.isEmpty else { return nil }
        if hits.allSatisfy({ $0.access == .creditsSpent }) { return AccessWords(rank: 2) }
        if hits.allSatisfy({ $0.access == .creditsSpent || $0.access == .creditsAvailable }) {
            return AccessWords(rank: 1)
        }
        return nil
    }

    /// `Claude’s weekly limit ended at 81% on Dec 17, Codex’s at 55%.`: each tool's newest
    /// finished week that was read and not reached. Nil when there is none.
    static func newestWeekLine(_ tools: [ToolSummary], dates: PageDates) -> String? {
        let weeks = tools.compactMap { s -> (ToolSummary, HistoryLimitFacts.Latest)? in
            guard let latest = s.weekly?.latest, !latest.reached else { return nil }
            return (s, latest)
        }
        guard let first = weeks.first else { return nil }
        var line = "\(first.0.possessive) weekly limit ended at \(reading(first.1.highWaterPct)) on "
            + dates.monthDay(first.1.endedAt)
        for (s, latest) in weeks.dropFirst() {
            line += ", \(s.possessive) at \(reading(latest.highWaterPct))"
            if !dates.sameDay(latest.endedAt, first.1.endedAt) { line += " on \(dates.monthDay(latest.endedAt))" }
        }
        return line + "."
    }

    // MARK: - Partial history

    /// The mark under the headline when a shown tool's local records start inside the period.
    static func partialMark(_ tools: [ToolSummary], dates: PageDates) -> String? {
        let uncovered = tools.filter { $0.covered == false }
        guard !uncovered.isEmpty else { return nil }
        let dated = uncovered.compactMap { s in s.workFacts?.recordsFrom.map { (s, $0) } }
        guard let first = dated.first else { return "Partial history" }
        let lead = "Partial history · "
        let oneDay = uncovered.count == tools.count && dated.count == uncovered.count
            && dated.allSatisfy { dates.sameDay($0.1, first.1) }
        if tools.count == 1 || oneDay {
            return lead + "records on this Mac start \(dates.monthDayYear(first.1))"
        }
        if dated.count == 1 {
            return lead + "\(first.0.name) records on this Mac start \(dates.monthDayYear(first.1))"
        }
        return lead + "records on this Mac start "
            + dated.map { "\(dates.monthDayYear($0.1)) (\($0.0.name))" }.joined(separator: " and ")
    }

    // MARK: - Footer

    static func footerNotes(_ tools: [ToolSummary], pricesCheckedOn: String?) -> [String] {
        let worked = tools.filter { $0.workRead && $0.work != nil }
        guard !worked.isEmpty else { return [] }
        var notes: [String] = []
        let unknown = worked.filter { !($0.workFacts?.ownerKnown ?? false) }
        if unknown.isEmpty {
            notes.append(worked.count == 1 ? "Work is your current account’s on this Mac."
                                           : "Work is your current accounts’ on this Mac.")
        } else {
            let names = unknown.map(\.name).joined(separator: " and ")
            var note = unknown.count == 1
                ? "Work is everything on this Mac for \(names): its account is not identified."
                : "Work is everything on this Mac for \(names): their accounts are not identified."
            if let known = worked.first(where: { $0.workFacts?.ownerKnown == true }) {
                note = "\(known.possessive) work is your current account’s. " + note
            }
            notes.append(note)
        }
        if let checked = pricesCheckedOn.flatMap(PageDates.stampDay) {
            notes.append("Est. token value is this work at API rates checked \(checked). Not a bill, and not what you paid.")
            if worked.contains(where: { $0.work?.valueIsApproximate == true }) {
                notes.append("≈ includes models priced at a fallback rate.")
            }
        }
        return notes
    }

    // MARK: - Words

    /// `once`, `twice`, `3 times`.
    static func times(_ count: Int) -> String {
        switch count {
        case 1: return "once"
        case 2: return "twice"
        default: return "\(count) times"
        }
    }

    /// `About 3h 40m`, `About 40m`, `About 2d 4h`: the two largest units; `Under 1m`.
    static func length(_ seconds: Int) -> String {
        guard seconds >= 60 else { return "Under 1m" }
        if seconds >= 86_400 {
            let hours = Int((Double(seconds) / 3_600).rounded())
            let (d, h) = (hours / 24, hours % 24)
            return h == 0 ? "About \(d)d" : "About \(d)d \(h)h"
        }
        let minutes = Int((Double(seconds) / 60).rounded())
        let (h, m) = (minutes / 60, minutes % 60)
        if h == 0 { return "About \(m)m" }
        if h >= 24 { return "About 1d" }
        return m == 0 ? "About \(h)h" : "About \(h)h \(m)m"
    }

    /// A reading as a whole percent. Below 100 it never prints `100%`: 99.5 to 99.99 is `99%`.
    static func reading(_ pct: Double) -> String {
        pct < 100 && pct >= 99.5 ? "99%" : Fmt.percent(pct)
    }

    /// Sentences joined by a space; nil for none.
    static func sentence(_ parts: [String]) -> String? {
        parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Dates in the page's calendar and its time zone, never the machine's.
    struct PageDates {
        let calendar: Calendar
        /// The period's last day; a date in another year is written with its year.
        var lastDay: Date?

        private func format(_ pattern: String, _ date: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            return f.string(from: date)
        }

        /// `Dec 10`.
        func monthDay(_ date: Date) -> String { format("MMM d", date) }
        /// `Dec 10, 2026`.
        func monthDayYear(_ date: Date) -> String { format("MMM d, yyyy", date) }
        /// `Dec 10`, or `Nov 15, 2025` in a year other than the period's last day's.
        func monthDayInPeriodYear(_ date: Date) -> String {
            guard let lastDay, calendar.component(.year, from: date) != calendar.component(.year, from: lastDay)
            else { return monthDay(date) }
            return monthDayYear(date)
        }
        /// `Wed Dec 9`.
        func weekdayMonthDay(_ date: Date) -> String { format("EEE MMM d", date) }
        func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
        func sameDay(_ a: Date, _ b: Date) -> Bool { calendar.isDate(a, inSameDayAs: b) }

        /// The price table's own date, `2026-12-01` → `Dec 1`, read as the table writes it.
        static func stampDay(_ stamp: String) -> String? {
            // Exactly three parts of the original string, each a number.
            let pieces = stamp.split(separator: "-", omittingEmptySubsequences: false)
            guard pieces.count == 3, pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
            else { return nil }
            let parts = pieces.compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            guard let date = utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
            else { return nil }
            // Only a stamp that is a real day: the calendar would carry `2026-02-30` over into March.
            let back = utc.dateComponents([.year, .month, .day], from: date)
            guard back.year == parts[0], back.month == parts[1], back.day == parts[2] else { return nil }
            return PageDates(calendar: utc).monthDay(date)
        }
    }
}
