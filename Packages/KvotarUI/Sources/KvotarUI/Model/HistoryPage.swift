import Foundation
import KvotarCore

/// The period the History page shows (docs/spec/history-v2.md, "The period"): whole local days
/// ending now. Rolling, never calendar weeks or months.
public enum HistoryPeriod: CaseIterable, Sendable, Equatable {
    case sevenDays, thirtyDays, twelveMonths

    /// Every ordinary open starts here. The choice is not saved.
    public static let opening: HistoryPeriod = .thirtyDays

    /// The switch's label: `7 days`, `30 days`, `12 months`.
    public var label: String {
        switch self {
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        case .twelveMonths: return "12 months"
        }
    }

    /// The first instant of the period: the local midnight six or 29 days before today, or for
    /// `12 months` the day after the same date last year. Today counts from its first instant,
    /// also when `now` is that midnight exactly.
    public func start(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .sevenDays: return Self.daysBefore(today, 6, calendar)
        case .thirtyDays: return Self.daysBefore(today, 29, calendar)
        case .twelveMonths: return HistoryLimitFacts.longestRangeStart(until: now, calendar: calendar)
        }
    }

    private static func daysBefore(_ day: Date, _ count: Int, _ calendar: Calendar) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .day, value: -count, to: day) ?? day)
    }
}

/// Every string of the History page, typed, for the view to print (docs/spec/history-v2.md,
/// "Step C"). The view computes nothing: it styles each line by its role and never parses one.
/// Built by `HistoryDisplay.page`.
public struct HistoryPage: Sendable, Equatable {

    /// How a line is set. Lengths and colours are the view's.
    public enum Role: Sendable, Equatable {
        /// A cell's main statement.
        case value
        /// The line under it.
        case detail
        /// A small note under the cell.
        case small
        /// The token total, large.
        case figure
        /// A project or a model with its tokens.
        case ranked(name: String, value: String)
    }

    public struct Line: Sendable, Equatable {
        public let text: String
        public let role: Role

        public init(_ text: String, _ role: Role) {
            self.text = text
            self.role = role
        }

        /// A project or model row: `text` is the name and the value, for reading aloud and tests.
        static func ranked(_ name: String, _ value: String) -> Line {
            Line("\(name) \(value)", .ranked(name: name, value: value))
        }

        /// Every string the line carries.
        public var strings: [String] {
            if case .ranked(let name, let value) = role { return [text, name, value] }
            return [text]
        }
    }

    /// One tool's cell; empty where the tool has nothing for the row.
    public struct Cell: Sendable, Equatable {
        public let lines: [Line]

        public init(_ lines: [Line]) { self.lines = lines }

        public static let empty = Cell([])
        public var texts: [String] { lines.map(\.text) }
    }

    /// A row: its label and one cell per column, in `tools` order.
    public struct Row: Sendable, Equatable {
        public let label: String
        public let cells: [Cell]

        public init(label: String, cells: [Cell]) {
            self.label = label
            self.cells = cells
        }
    }

    public let title: String
    /// The switch's labels, in order.
    public let periodLabels: [String]
    public let period: HistoryPeriod
    public let limitsHeading: String
    public let workHeading: String
    /// While the first read runs, and when there is no report: the window's words.
    public let loadingText: String
    public let noReportText: String

    public let eyebrow: String
    public let headline: String
    public let supporting: String?
    public let partialMark: String?

    /// The columns, Claude then Codex, and their names.
    public let tools: [Tool]
    public let toolNames: [String]
    /// The line under each tool's name in the Limits table; absent: no line.
    public let coverage: [Tool: String]
    public let limits: [Row]
    public let work: [Row]
    public let footerNotes: [String]
    public let planCheckLink: String

    /// No tool has a column: the page is the empty line alone.
    public var isEmpty: Bool { tools.isEmpty }
    /// The empty line, when the page is empty.
    public let emptyLine: String?

    /// One tool's cell of `row` as read aloud: the row, the tool, then the cell's lines.
    public func spokenCell(_ row: Row, column: Int) -> String {
        let tool = toolNames.indices.contains(column) ? [toolNames[column]] : []
        let lines = row.cells.indices.contains(column) ? row.cells[column].texts : []
        return ([row.label] + tool + lines).joined(separator: ", ")
    }

    /// Every string of the page, for the copy sweep.
    public var allStrings: [String] {
        var out = [title, limitsHeading, workHeading, loadingText, noReportText, eyebrow, headline,
                   planCheckLink]
        out += periodLabels + toolNames + footerNotes + coverage.values.sorted()
        out += [supporting, partialMark, emptyLine].compactMap { $0 }
        for row in limits + work {
            out.append(row.label)
            out += row.cells.flatMap { $0.lines.flatMap(\.strings) }
            out += row.cells.indices.map { spokenCell(row, column: $0) }
        }
        return out
    }

    /// The strings of the Limits table's cells and the coverage lines: where no size may appear.
    public var limitStrings: [String] {
        coverage.values.sorted() + limits.flatMap { $0.cells.flatMap { $0.lines.flatMap(\.strings) } }
    }
}
