import Foundation
import KvotarCore

/// The period the History page shows (docs/spec/history.md, "The period"): whole local days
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

/// Every string of the History page, typed, for the view to print (docs/spec/history.md,
/// "Step C — the display model"). The view computes nothing: it styles each line by its role and never parses one.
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

    /// One local day of the Active days squares (docs/spec/history.md, "The Work table").
    public struct DaySquare: Sendable, Equatable {
        public enum Fill: Sendable, Equatable {
            /// No square drawn: outside the period, or a day before the tool's records start with
            /// no work. Its place is kept.
            case blank
            /// A day the records cover with no work: an empty outline.
            case outlined
            /// A day with work, 1 to 4 against the tool's busiest day of the period.
            case filled(level: Int)
        }

        public let fill: Fill
        /// What hovering it says: `Wed Dec 16 · 182.4M`, `Wed Dec 16 · no work`. Nil when blank.
        public let tip: String?

        public init(_ fill: Fill, tip: String?) {
            self.fill = fill
            self.tip = tip
        }

        public static let blank = DaySquare(.blank, tip: nil)
    }

    /// `12 months`: one tool's year of squares, weeks as columns starting on Sunday, labelled like a
    /// contribution calendar.
    public struct DayGrid: Sendable, Equatable {
        /// A label over a column (a month) or beside a row (a weekday).
        public struct Label: Sendable, Equatable {
            public let index: Int
            public let text: String

            public init(_ index: Int, _ text: String) {
                self.index = index
                self.text = text
            }
        }

        /// Oldest first; each week holds seven squares, Sunday first. Days outside the period are
        /// blank.
        public let weeks: [[DaySquare]]
        /// `Jan` over the first column whose Sunday is among the month's first seven days.
        public let months: [Label]
        /// `Mon`, `Wed`, `Fri` beside their rows.
        public let weekdays: [Label]

        public init(weeks: [[DaySquare]], months: [Label], weekdays: [Label]) {
            self.weeks = weeks
            self.months = months
            self.weekdays = weekdays
        }
    }

    /// One tool's cell; empty where the tool has nothing for the row.
    public struct Cell: Sendable, Equatable {
        public let lines: [Line]
        /// The Active days squares on `7 days` and `30 days`, oldest first, drawn after the first
        /// line. Decoration: never read aloud.
        public let squares: [DaySquare]

        public init(_ lines: [Line], squares: [DaySquare] = []) {
            self.lines = lines
            self.squares = squares
        }

        public static let empty = Cell([])
        public var texts: [String] { lines.map(\.text) }
    }

    /// `12 months`' Active days: one tool's block across both tool columns.
    public struct Across: Sendable, Equatable {
        public let tool: Tool
        public let name: String
        /// The count, then the busiest day.
        public let lines: [Line]
        /// Nil: no squares (work not read, or none).
        public let grid: DayGrid?

        public init(tool: Tool, name: String, lines: [Line], grid: DayGrid?) {
            self.tool = tool
            self.name = name
            self.lines = lines
            self.grid = grid
        }
    }

    /// A row: its label and one cell per column, in `tools` order.
    public struct Row: Sendable, Equatable {
        public let label: String
        public let cells: [Cell]
        /// When not empty, drawn in place of the cells, across both tool columns; the cells keep
        /// the same lines for reading aloud.
        public let across: [Across]

        public init(label: String, cells: [Cell], across: [Across] = []) {
            self.label = label
            self.cells = cells
            self.across = across
        }
    }

    /// The key under the year grids: `Less`, five squares, `More`.
    public struct SquaresKey: Sendable, Equatable {
        public let less: String
        public let more: String

        public init(less: String, more: String) {
            self.less = less
            self.more = more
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
    /// The lines under each tool's name in the Limits table; absent: none.
    public let coverage: [Tool: [String]]
    public let limits: [Row]
    /// In place of the Limits rows when no shown tool has a limit fact to show.
    public let limitsEmptyLine: String?
    /// One line under the Limits table, when a counted window's ending was not seen.
    public let limitsCaution: String?
    /// The line under each tool's name in the Work table: whose work it is.
    public let workScope: [Tool: String]
    public let work: [Row]
    /// One line under the Work table, when squares are drawn.
    public let squaresNote: String?
    /// The key under the year grids, on `12 months`.
    public let squaresKey: SquaresKey?
    public let footerNotes: [String]
    public let planCheckLink: String

    /// No tool has a column: the page is the empty line alone.
    public var isEmpty: Bool { tools.isEmpty }
    /// The empty line, when the page is empty.
    public let emptyLine: String?

    /// One tool's cell of `row` as read aloud: the row, the tool, then the cell's lines.
    /// What one `12 months` block reads aloud: its own tool's cell, wherever the block stands.
    public func spokenBlock(_ row: Row, _ block: Across) -> String {
        spokenCell(row, column: tools.firstIndex(of: block.tool) ?? 0)
    }

    public func spokenCell(_ row: Row, column: Int) -> String {
        let tool = toolNames.indices.contains(column) ? [toolNames[column]] : []
        let lines = row.cells.indices.contains(column) ? row.cells[column].texts : []
        return ([row.label] + tool + lines).joined(separator: ", ")
    }

    /// Every string of the page, for the copy sweep.
    public var allStrings: [String] {
        var out = [title, limitsHeading, workHeading, loadingText, noReportText, eyebrow, headline,
                   planCheckLink]
        out += periodLabels + toolNames + footerNotes + coverage.values.flatMap { $0 }.sorted()
        out += workScope.values.sorted()
        out += [supporting, partialMark, emptyLine, limitsEmptyLine, limitsCaution, squaresNote,
                squaresKey?.less, squaresKey?.more].compactMap { $0 }
        for row in limits + work {
            out.append(row.label)
            out += row.cells.flatMap { $0.lines.flatMap(\.strings) }
            out += row.cells.indices.map { spokenCell(row, column: $0) }
            for block in row.across {
                out.append(block.name)
                out += block.lines.flatMap(\.strings)
                out += (block.grid?.months ?? []).map(\.text) + (block.grid?.weekdays ?? []).map(\.text)
            }
        }
        out += squareTips
        return out
    }

    /// What every square of the page says when hovered.
    public var squareTips: [String] {
        var tips: [String] = []
        for row in work {
            tips += row.cells.flatMap(\.squares).compactMap(\.tip)
            tips += row.across.flatMap { $0.grid?.weeks.flatMap { $0 } ?? [] }.compactMap(\.tip)
        }
        return tips
    }

    /// The strings of the Limits table's cells and the coverage lines: where no size may appear.
    public var limitStrings: [String] {
        coverage.values.flatMap { $0 }.sorted() + [limitsEmptyLine, limitsCaution].compactMap { $0 }
            + limits.flatMap { $0.cells.flatMap { $0.lines.flatMap(\.strings) } }
    }
}
