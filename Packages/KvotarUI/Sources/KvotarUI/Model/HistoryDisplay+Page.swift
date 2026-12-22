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

    static let pageWeeklyLimitLabel = "Weekly limit"
    static let pageMonthlyLimitLabel = "Monthly limit"
    static let pageFiveHourLimitLabel = "5-hour limit"
    static let pageChangesLabel = "Changes"
    static let pageTokensLabel = "Tokens"
    static let pageValueLabel = "Est. token value"
    static let pageActiveDaysLabel = "Active days"
    static let pageTopProjectsLabel = "Top projects by tokens"
    static let pageTopModelsLabel = "Top models by tokens"
    static let pageSessionsLabel = "Sessions"

    static let noLocalWork = "No local work"
    static let noLimitReadingsSentence = "Kvotar has no limit readings for these dates."
    /// A model limit the provider gave no name, as its row calls it.
    static let unnamedModel = "Unnamed model"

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
        let everyTool = Tool.allCases.map {
            ToolSummary(tool: $0, limits: limits[$0], work: work[$0], start: start, calendar: calendar)
        }
        let summaries = everyTool.filter(\.hasColumn)
        let dates = PageDates(calendar: calendar, lastDay: now)
        let eyebrow = eyebrow(period: period, start: start, now: now, dates: dates)
        guard !summaries.isEmpty else {
            let empty = emptyReportMessage(for: period)
            return HistoryPage(
                title: pageTitle, periodLabels: HistoryPeriod.allCases.map(\.label), period: period,
                limitsHeading: limitsHeading, workHeading: workHeading, loadingText: pageLoadingText,
                noReportText: pageNoReportText, eyebrow: eyebrow, headline: empty, supporting: nil,
                partialMark: nil, tools: [], toolNames: [], coverage: [:], limits: [], limitsEmptyLine: nil,
                limitsCaution: nil, workScope: [:], work: [], squaresNote: nil, squaresKey: nil,
                footerNotes: [], planCheckLink: planCheckLinkLabel, emptyLine: empty)
        }
        let lead = headline(summaries, period: period, dates: dates,
                            noReadings: everyTool.allSatisfy(\.provesNoReadings))
        let limits = limitRows(summaries, dates: dates)
        let unavailableRow = limits.contains { $0.label == pageUnavailableLabel }
        var coverage: [Tool: [String]] = [:]
        for s in summaries {
            let lines = coverageLines(s, dates: dates, unavailableRow: unavailableRow)
            if !lines.isEmpty { coverage[s.tool] = lines }
        }
        let work = workRows(summaries, period: period, dates: dates, pricesCheckedOn: pricesCheckedOn)
        let squares = work.contains { row in row.cells.contains { !$0.squares.isEmpty } || row.across.contains { $0.grid != nil } }
        return HistoryPage(
            title: pageTitle, periodLabels: HistoryPeriod.allCases.map(\.label), period: period,
            limitsHeading: limitsHeading, workHeading: workHeading, loadingText: pageLoadingText,
            noReportText: pageNoReportText, eyebrow: eyebrow, headline: lead.headline,
            supporting: lead.supporting, partialMark: partialMark(summaries, dates: dates),
            tools: summaries.map(\.tool), toolNames: summaries.map(\.name), coverage: coverage,
            limits: limits, limitsEmptyLine: limitsEmptyLine(summaries, rows: limits),
            limitsCaution: limitsCaution(summaries), workScope: workScope(summaries), work: work,
            squaresNote: squares ? squaresNoteLine : nil,
            squaresKey: squares && period == .twelveMonths ? squaresKeyWords : nil,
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

        /// The changes the page shows: plan changes and account changes. A reconnect is no change
        /// of account; early resets and window changes are Plan Check's.
        var shownChanges: [HistoryReport.AccountChange] {
            guard !changesUnread else { return [] }
            return (limits?.changes ?? []).filter { $0.kind == .planChanged || $0.kind == .accountSwitched }
        }
        /// A part of the limit record could not be read.
        var limitsUnread: Bool { !(limits?.unread.isEmpty ?? true) }
        /// Something the Limits table shows, or a part not read. A zero count of closings or a
        /// change the page leaves out shows nothing.
        var showsLimits: Bool {
            weekly != nil || !models.isEmpty || monthWindow != nil || monthPool != nil || fiveHour != nil
                || (!weeksUnread && limits?.unplacedWeekly != nil) || closings > 0 || !shownChanges.isEmpty
                || limitsUnread
        }
        var hasColumn: Bool { showsLimits || work != nil || workUnread }
        /// The limit record was read whole and holds no reading of any limit: the readings, read,
        /// hold none, and nothing the table shows rests on the stop record. A reading today with
        /// no window ended yet is a reading.
        var provesNoReadings: Bool {
            guard let limits, limits.unread.isEmpty, limits.readingsRecorded == false else { return false }
            return !showsLimits && limits.windows.isEmpty && limits.unplacedWeekly == nil
        }
        var closings: Int { closed?.stops ?? 0 }
        var anythingUnread: Bool { limitsUnread || workUnread }
        /// The work was read, and is one known account's or not.
        var workRead: Bool { workFacts != nil && !workUnread }
        var covered: Bool? { workRead ? workFacts?.isCovered : nil }

        /// One limit's windows in the period, where they were read.
        func record(_ limit: HistoryLimitFacts.Limit) -> LimitRecord? {
            switch limit {
            case .accountWeekly, .model: if weeksUnread { return nil }
            case .fiveHour, .monthWindow: if readingsUnread { return nil }
            case .monthPool: if stopsUnread { return nil }
            }
            return LimitRecord(limits?.windows.filter { $0.limit == limit } ?? [])
        }
        var weeklyRecord: LimitRecord? { record(.accountWeekly) }
        /// The monthly shape the row shows: the provider window when one ended in the period,
        /// else the calendar month. Where the readings could not be read the cell shows the
        /// failure, and a calendar month's reading below 100 % is not on screen: none here either,
        /// so nothing ranks or cautions on it. The one decision the cell, the ranking and the
        /// caution all read.
        var shownMonthly: (record: LimitRecord, kind: LimitKind)? {
            if let window = record(.monthWindow) { return (window, .monthWindow) }
            if readingsUnread { return nil }
            return record(.monthPool).map { ($0, .monthPool) }
        }
        /// The model rows' records, by key.
        var modelRecords: [(model: HistoryLimitFacts.ModelLimit, record: LimitRecord)] {
            models.compactMap { m in
                LimitRecord(limits?.windows.filter {
                    if case .model(let key, _) = $0.limit { return key == m.key }
                    return false
                } ?? []).map { (m, $0) }
            }
        }
        /// A window a row counts was last read well before its end.
        var anyShownEndingUnknown: Bool {
            var shown = [weeklyRecord, shownMonthly?.record, record(.fiveHour)].compactMap { $0 }
            shown += modelRecords.map(\.record)
            return shown.contains(where: \.anyEndingUnknown)
        }

        /// Each model with a row, in the rows' order (by name, unnamed last, then key), with the
        /// name its row gives it: `Fable`, or `Fable 2` and `Unnamed model 2` where one name, or
        /// no name, is used twice in this tool. The one naming rule the rows and the headline read.
        var modelRowNames: [(model: HistoryLimitFacts.ModelLimit, record: LimitRecord, name: String)] {
            let ordered = models.sorted { a, b in
                switch (a.name, b.name) {
                case let (x?, y?): return x == y ? a.key < b.key : x < y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return a.key < b.key
                }
            }
            let names = ordered.map { $0.name ?? HistoryDisplay.unnamedModel }
            var seen: [String: Int] = [:]
            var out: [(model: HistoryLimitFacts.ModelLimit, record: LimitRecord, name: String)] = []
            for (model, name) in zip(ordered, names) {
                guard let record = modelRecords.first(where: { $0.model.key == model.key })?.record else { continue }
                seen[name, default: 0] += 1
                let shared = names.filter { $0 == name }.count > 1
                out.append((model, record, shared ? "\(name) \(seen[name] ?? 1)" : name))
            }
            return out
        }

        /// The model's name as its row says it. Nil for the one model of this tool with no name,
        /// which the headline calls generically (`one of its model limits`, `model weekly`).
        func shownName(_ model: HistoryLimitFacts.ModelLimit) -> String? {
            guard let name = modelRowNames.first(where: { $0.model.key == model.key })?.name else {
                return model.name
            }
            return name == HistoryDisplay.unnamedModel ? nil : name
        }

        /// The model whose limit was reached most often: by count, then by name, unnamed last.
        var topReachedModel: HistoryLimitFacts.ModelLimit? {
            models.filter { !$0.windows.reached.isEmpty }.min { a, b in
                if a.windows.reached.count != b.windows.reached.count {
                    return a.windows.reached.count > b.windows.reached.count
                }
                switch (a.name, b.name) {
                case let (x?, y?): return x == y ? a.key < b.key : x < y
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

    /// The first rule that applies: (1) a tool was unavailable; (2) a limit was reached; (3) the
    /// highest reading; (4) the active days, a dated change, or a neutral line.
    /// `noReadings`: every tool, a column or not, proves it holds no limit reading at all.
    static func headline(_ tools: [ToolSummary], period: HistoryPeriod, dates: PageDates,
                         noReadings: Bool = false) -> (headline: String, supporting: String?) {
        // 1: unavailable. One tool named, the one with more closings (tie: Claude); nothing is
        // added across tools.
        let closing = tools.filter { $0.closings > 0 }
        if let most = closing.map(\.closings).max(), let named = closing.first(where: { $0.closings == most }),
           let c = named.closed {
            var parts: [String] = []
            var last: [String] = []
            if let at = c.lastAt { last.append("Last on \(dates.monthDayInPeriodYear(at))") }
            if let seconds = c.closedSeconds { last.append("\(lowered(length(seconds))) in total") }
            if !last.isEmpty { parts.append(capitalised(last.joined(separator: " · ")) + ".") }
            for other in closing where other.tool != named.tool {
                parts.append("\(other.name) was unavailable \(times(other.closings)).")
            }
            return ("\(named.name) was unavailable \(times(c.stops))", sentence(parts))
        }
        // 2: a limit reached, the longest kind first.
        if let kind = LimitKind.allCases.first(where: { k in tools.contains { !$0.reached(k).isEmpty } }) {
            return reachedHeadline(kind, tools)
        }
        // 3: the highest reading of any window a row shows.
        if let ranked = highestReadings(tools), let top = ranked.first {
            let headline = "\(top.tool.possessive) highest \(top.limitWords) reading was \(reading(top.peak))"
                + (top.undatedAt.map { " on \(dates.monthDayInPeriodYear($0))" } ?? "")
            let runnerUp = ranked.dropFirst().first.map { r in
                "\(r.tool.possessive) highest \(r.limitWords) reading was \(reading(r.peak))"
                    + (r.undatedAt.map { " on \(dates.monthDayInPeriodYear($0))" } ?? "") + "."
            }
            return (headline, runnerUp)
        }
        // 4a: the work, over the tools whose work was read.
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
            // Only with proof that there is no limit reading at all, checked over both tools before
            // any column is left out; otherwise the Limits table's neutral line says it.
            return (line, noReadings ? noLimitReadingsSentence : nil)
        }
        // 4b: no work either: the newest dated change, else what was not read, else the neutral line.
        if let change = newestChange(tools, dates: dates) { return (change, nil) }
        if tools.contains(where: \.anythingUnread) { return (unreadSentence, nil) }
        return (noLimitWindowsToShow, nil)
    }

    /// Rule 2: one tool named, the one with more hits of the kind (tie: Claude). The supporting
    /// line is the other tool's own hits of the kind where it has any, else what the stop record
    /// says of the named tool's hits.
    private static func reachedHeadline(_ kind: LimitKind,
                                        _ tools: [ToolSummary]) -> (headline: String, supporting: String?) {
        let ranked = tools.filter { !$0.reached(kind).isEmpty }
            .sorted { $0.reached(kind).count > $1.reached(kind).count }
        let lead = ranked[0]
        func said(_ s: ToolSummary, _ kind: LimitKind) -> String {
            "\(s.name) reached \(limitPhrase(kind, s)) \(times(s.counted(kind).count))"
        }
        // The other tool's own highest-priority hit, of whatever kind: never hidden by the lead's.
        if let other = tools.first(where: { $0.tool != lead.tool }),
           let otherKind = LimitKind.allCases.first(where: { !other.reached($0).isEmpty }) {
            return (said(lead, kind), said(other, otherKind) + ".")
        }
        return (said(lead, kind), access(lead, lead.counted(kind))?.plain)
    }

    /// `its weekly limit`, `its Fable weekly limit`, `one of its model limits`.
    private static func limitPhrase(_ kind: LimitKind, _ s: ToolSummary) -> String {
        switch kind {
        case .weekly: return "its weekly limit"
        case .monthWindow: return "its monthly limit"
        case .monthPool: return "its calendar-month limit"
        case .fiveHour: return "its 5-hour limit"
        case .model: return s.topReachedModel.flatMap(s.shownName).map { "its \($0) weekly limit" } ?? "one of its model limits"
        }
    }

    /// What the stop record says of every one of these hits, where it says the same of all.
    struct AccessWords {
        /// 2: work continued on usage credits; 1: access stayed open.
        let rank: Int
        var plain: String { rank == 2 ? "Work continued on usage credits." : "Access stayed open." }
    }

    /// Spending only where it was proven for every hit; credits merely available prove no work.
    static func access(_ s: ToolSummary, _ hits: [HistoryLimitFacts.Reached]) -> AccessWords? {
        guard !s.stopsUnread, !hits.isEmpty else { return nil }
        if hits.allSatisfy({ $0.access == .creditsSpent }) { return AccessWords(rank: 2) }
        if hits.allSatisfy({ $0.access == .creditsSpent || $0.access == .creditsAvailable }) {
            return AccessWords(rank: 1)
        }
        return nil
    }

    /// One tool's highest reading among the windows its rows show.
    struct HighReading {
        let tool: ToolSummary
        let peak: Double
        /// The window's actual end; an earlier reading's own date.
        let at: Date
        /// The limit's priority: weekly, provider month, calendar month, model, 5-hour.
        let priority: Int
        let modelKey: String
        /// `weekly`, `monthly`, `calendar-month`, `Fable weekly`, `model weekly`, `5-hour`.
        let limitWords: String
        /// An earlier reading that names no reset: dated, and no week.
        let undatedAt: Date?
    }

    /// Each tool's highest reading, ranked: the higher first, then the later, then the limit's
    /// priority, Claude first. Raw readings are compared; words come after. Nil when no row shows
    /// a reading.
    static func highestReadings(_ tools: [ToolSummary]) -> [HighReading]? {
        func better(_ a: HighReading, _ b: HighReading) -> Bool {
            if a.peak != b.peak { return a.peak > b.peak }
            if a.at != b.at { return a.at > b.at }
            if a.priority != b.priority { return a.priority < b.priority }
            if a.tool.tool != b.tool.tool { return a.tool.tool == .claude }
            return a.modelKey < b.modelKey
        }
        var winners: [HighReading] = []
        for s in tools {
            var candidates: [HighReading] = []
            func add(_ record: LimitRecord?, priority: Int, key: String = "", words: String) {
                for w in record?.windows ?? [] {
                    candidates.append(HighReading(tool: s, peak: w.peak, at: w.actualEnd, priority: priority,
                                                  modelKey: key, limitWords: words, undatedAt: nil))
                }
            }
            add(s.weeklyRecord, priority: 0, words: "weekly")
            if let monthly = s.shownMonthly {
                add(monthly.record, priority: monthly.kind == .monthWindow ? 1 : 2,
                    words: monthly.kind == .monthWindow ? "monthly" : "calendar-month")
            }
            for (model, record) in s.modelRecords {
                add(record, priority: 3, key: model.key, words: s.shownName(model).map { "\($0) weekly" } ?? "model weekly")
            }
            add(s.record(.fiveHour), priority: 4, words: "5-hour")
            if !s.weeksUnread, let earlier = s.limits?.unplacedWeekly {
                candidates.append(HighReading(tool: s, peak: earlier.highestPct, at: earlier.highestAt, priority: 0,
                                              modelKey: "", limitWords: "weekly", undatedAt: earlier.highestAt))
            }
            if let top = candidates.sorted(by: better).first { winners.append(top) }
        }
        let ranked = winners.sorted(by: better)
        return ranked.isEmpty ? nil : ranked
    }

    /// `Claude’s plan changed Pro → Max on Dec 18`: the newest plan or account change of any tool.
    static func newestChange(_ tools: [ToolSummary], dates: PageDates) -> String? {
        let all = tools.flatMap { s in s.shownChanges.map { (s, $0) } }
        guard let (s, change) = all.max(by: { $0.1.at < $1.1.at }) else { return nil }
        let day = dates.monthDayInPeriodYear(change.at)
        if change.kind == .accountSwitched { return "\(s.possessive) account changed on \(day)" }
        let names = PlanNames(changes: [change], counted: [], tool: s.tool)
        return "\(s.possessive) plan changed \(names.name(change.oldValue)) → \(names.name(change.newValue)) on \(day)"
    }

    /// `about 4h 5m` mid-sentence; `Under 1m` stays as it is.
    static func lowered(_ length: String) -> String {
        length.hasPrefix("About") ? "about" + length.dropFirst(5) : length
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

    /// The price table's date, once, where the value row is shown.
    static func footerNotes(_ tools: [ToolSummary], pricesCheckedOn: String?) -> [String] {
        guard let checked = pricesCheckedOn.flatMap(PageDates.stampDay), valueShown(tools) else { return [] }
        return ["Est. token value uses API rates checked \(checked)."]
    }

    /// Some shown tool's work was read and carries a value.
    static func valueShown(_ tools: [ToolSummary]) -> Bool {
        tools.contains { $0.workRead && ($0.work?.value ?? 0) > 0 }
    }

    /// Whose work each tool's column shows, for a tool whose work was read and has work.
    static func workScope(_ tools: [ToolSummary]) -> [Tool: String] {
        var out: [Tool: String] = [:]
        for s in tools where s.workRead && s.work != nil {
            out[s.tool] = s.workFacts?.ownerKnown == true ? "Current account · this Mac"
                                                          : "All work on this Mac · account not identified"
        }
        return out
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
        /// `Dec`.
        func monthShort(_ date: Date) -> String { format("MMM", date) }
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
