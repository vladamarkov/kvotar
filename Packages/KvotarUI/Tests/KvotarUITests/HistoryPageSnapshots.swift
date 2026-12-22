import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// The History page drawn through a real offscreen `NSHostingView`, from synthetic facts. Every
/// case is drawn at the opening frame (860 × 640), at its full height at 860 and at 560 wide, and
/// a few at the minimum window (560 × 420). Always drawn in memory, so each proves it draws; with
/// `KVOTAR_SNAPSHOT_DIR` set it also writes the pictures. Whether a case fits is checked by eye.
@MainActor
final class HistoryPageSnapshots: HistoryPageTestCase {

    private var outDir: String? { ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"] }

    /// The window's content size when it opens, and its minimum.
    static let opening = CGSize(width: 860, height: 640)
    static let minimum = CGSize(width: 560, height: 420)

    // MARK: Cases

    private func planWeeks(_ plans: [(String?, String?, Bool?)], last: String = "2026-12-17") -> [Facts.Window] {
        plans.enumerated().map { i, p in
            let end = d(last) - Double(plans.count - 1 - i) * 7 * day
            return window(end: iso(end), peak: 40 + Double(i * 3), plans: (p.0, p.1), changedInside: p.2)
        }
    }

    private func fiveHour(_ count: Int, hit: Int, partly: Int = 0) -> [Facts.Window] {
        (0..<(count + partly)).map { i in
            let end = d("2026-12-01 05:00") + Double(i) * 6 * hour
            return window(.fiveHour, end: iso(end), hit: i < hit ? iso(end - hour) : nil, seen: i < count)
        }
    }

    /// Every case, by the picture's name.
    private func cases() -> [(String, HistoryPage)] {
        let longWork: (Tool) -> Work = { tool in
            self.work(tool, tokens: 48_312_904, activeDays: 27, previous: 31_000_000, sessions: 1_164, value: 21_460.5,
                      approximate: true,
                      projects: [("/Users/someone/Documents/programming/a-very-long-project-folder-name-indeed", 30_000_000),
                                 ("/work/site", 9_000_000), (nil, 2_000_000)],
                      models: tool == .claude ? [("claude-fable-5-1-20261201", 40_000_000), (nil, 8_312_904)]
                                              : [("gpt-6-codex-preview-long-name", 40_000_000), (nil, 8_312_904)])
        }
        return [
            ("30-days-both", page(
                [limits(.claude, closed: closed(4, last: "2026-12-10 14:00", seconds: 4 * 3_600 + 5 * 60),
                        windows: weeks([60, 70, 80, 90]) + fiveHour(38, hit: 3, partly: 2)),
                 limits(.codex, closed: closed(0), windows: weeks([40, 50, 55, 45]) + fiveHour(22, hit: 0))],
                [work(.claude, previous: 1_000_000), work(.codex, tokens: 3_400_000, previous: 3_500_000)])),
            ("7-days-both", page(
                [limits(.claude, period: .sevenDays, closed: closed(0), windows: weeks([81])),
                 limits(.codex, period: .sevenDays, closed: closed(0), windows: weeks([55]))],
                [work(.claude, period: .sevenDays, tokens: 300_000, activeDays: 5, previous: 260_000),
                 work(.codex, period: .sevenDays, tokens: 90_000, activeDays: 3, previous: 90_200)],
                period: .sevenDays)),
            ("12-months-partial-two-dates", page(
                [limits(.claude, period: .twelveMonths, closed: closed(2, last: "2026-11-02", seconds: 7_200),
                        windows: weeks(Array(repeating: 50, count: 20) + [100, 64]),
                        stops: "2026-07-02", readings: "2026-07-02"),
                 limits(.codex, period: .twelveMonths, closed: closed(0), windows: weeks(Array(repeating: 40, count: 30)),
                        stops: "2026-04-29", readings: "2026-04-29")],
                [work(.claude, period: .twelveMonths, activeDays: 120, recordsFrom: "2026-07-02", covered: false),
                 work(.codex, period: .twelveMonths, activeDays: 160, recordsFrom: "2026-04-29", covered: false)],
                period: .twelveMonths)),
            ("both-closed", page(
                [limits(.claude, closed: closed(3, last: "2026-12-12 16:00", seconds: 2 * 3_600 + 40 * 60),
                        windows: weeks([90, 100, 70, 100])),
                 limits(.codex, closed: closed(2, last: "2026-12-15 10:00", seconds: 55 * 60),
                        windows: weeks([60, 100, 80, 75]))],
                [work(.claude), work(.codex, tokens: 3_400_000, previous: 3_500_000)])),
            ("one-tool", page([limits(.claude, closed: closed(0), windows: weeks([70, 60, 75, 81]))], [work(.claude)])),
            ("weekly-on-credits", page([limits(.claude, closed: closed(0), windows: [
                window(end: "2026-11-26", peak: 70), window(end: "2026-12-03", hit: "2026-12-02 10:00", access: .creditsSpent),
                window(end: "2026-12-10", peak: 81), window(end: "2026-12-17", hit: "2026-12-16 11:00", access: .creditsSpent)])],
                [work(.claude)])),
            ("fresh-install", page([limits(.claude, stops: nil, readings: nil), limits(.codex, stops: nil, readings: nil)],
                                   [work(.claude, activeDays: 22), work(.codex, activeDays: 25)])),
            ("empty", page([], [])),
            ("unread", page([limits(.claude, unread: [.stops, .readings]), limits(.codex, closed: closed(0))],
                            [unreadWork(.claude), unreadWork(.codex)])),
            ("unknown-owner", page([limits(.claude, closed: closed(0), windows: weeks([40, 50])),
                                    limits(.codex, closed: closed(0), windows: weeks([30, 20]))],
                                   [work(.claude, ownerKnown: true), work(.codex, ownerKnown: false)])),
            ("one-finished-week-on-pro", page(
                [limits(.claude, closed: closed(0), windows: planWeeks([("pro", "pro", false)]),
                        changes: [change(.planChanged, "2026-12-18", old: "pro", new: "max")])],
                [work(.claude)])),
            ("five-hour-one-window", page(
                [limits(.claude, windows: [window(.fiveHour, end: "2026-12-17 05:00", hit: "2026-12-17 04:00")]),
                 limits(.codex, windows: [window(.fiveHour, end: "2026-12-17 05:00", peak: 40)])],
                [work(.claude), noWork(.codex)])),
            ("earlier-reading", page([limits(closed: closed(0), windows: weeks([40, 50]) + [
                window(.model(key: "fable", name: "Fable"), end: "2026-12-03", hit: "2026-12-02"),
                window(.model(key: "m", name: nil), end: "2026-12-10", hit: "2026-12-09")],
                unplaced: .init(highestPct: 93, highestAt: d("2026-12-04"), reachedAt: nil))], [work(.claude)])),
            ("longest", page(
                [limits(.claude, closed: closed(14, last: "2026-12-18 22:00", seconds: 31 * 3_600 + 59 * 60),
                        windows: planWeeks([("pro", "pro", false), ("pro", "max", true), ("max", "max", false), ("max", "max", false)])
                            + fiveHour(140, hit: 23, partly: 11)
                            + [window(.model(key: "fable", name: "Fable"), end: "2026-12-03", hit: "2026-12-02"),
                               window(.model(key: "m", name: nil), end: "2026-12-10", hit: "2026-12-09")],
                        changes: [change(.planChanged, "2026-12-01", old: "pro", new: "max"),
                                  change(.earlyReset, "2026-11-29", type: "weekly"), change(.earlyReset, "2026-12-06", type: "weekly"),
                                  change(.windowWidthChanged, "2026-12-12", type: "weekly", old: "604800", new: "1209600")]),
                 limits(.codex, closed: closed(9, last: "2026-12-17 09:00", withoutLength: 2),
                        windows: weeks([100, 98, 100, 99], early: true) + fiveHour(90, hit: 12, partly: 4),
                        changes: [change(.planChanged, "2026-11-25", old: "plus", new: "pro"),
                                  change(.earlyReset, "2026-12-02", type: "weekly"), change(.earlyReset, "2026-12-09", type: "weekly"),
                                  change(.earlyReset, "2026-12-15", type: "weekly")])],
                [longWork(.claude), longWork(.codex)])),
        ]
    }

    // MARK: Drawing

    private func host(_ view: some View, _ size: CGSize) throws -> (NSWindow, NSBitmapImageRep) {
        let hosting = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        return (window, try PlanCheckSnapshots.settled(hosting))
    }

    /// The page's height at `width` with nothing cut: the header plus the body's own height.
    private func fullHeight(_ page: HistoryPage, width: CGFloat) -> CGFloat {
        let body = NSHostingView(rootView: HistoryPageBody(page: page, width: width - 2 * HistoryPageTheme.pagePadding)
            .frame(width: width - 2 * HistoryPageTheme.pagePadding))
        return body.fittingSize.height + 90
    }

    private func draw(_ model: HistoryPageViewModel, _ size: CGSize, name: String,
                      into pngs: PlanCheckSnapshots.PNGs) throws {
        let (window, rep) = try host(HistoryPageView(viewModel: model), size)
        defer { window.contentView = nil }
        pngs.encode(rep, name: name)
    }

    func testEveryCaseDraws() throws {
        let pngs = PlanCheckSnapshots.PNGs()
        let narrow: Set = ["30-days-both", "longest", "unread", "12-months-partial-two-dates", "unknown-owner"]
        for (name, page) in cases() {
            let model = HistoryPageViewModel(page: page)
            try draw(model, Self.opening, name: "\(name)-860x640", into: pngs)
            if !page.isEmpty {
                try draw(model, CGSize(width: 860, height: max(640, fullHeight(page, width: 860))),
                         name: "\(name)-860-full", into: pngs)
                try draw(model, CGSize(width: 560, height: max(420, fullHeight(page, width: 560))),
                         name: "\(name)-560-full", into: pngs)
            }
            if narrow.contains(name) {
                try draw(model, Self.minimum, name: "\(name)-560x420", into: pngs)
            }
        }
        try pngs.check(writingTo: outDir)
    }

    /// The popover's footer as drawn: the word from the formatter and the view's one chevron,
    /// `History ›`, light and dark.
    func testThePopoverFooterDraws() throws {
        let pngs = PlanCheckSnapshots.PNGs()
        for dark in [false, true] {
            let view = PopoverFooterView().environmentObject(AppViewModel()).frame(width: 340)
            let hosting = NSHostingView(rootView: AnyView(view))
            hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 40)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.layoutIfNeeded()
            pngs.encode(try PlanCheckSnapshots.settled(hosting), name: "popover-footer-\(dark ? "dark" : "light")")
            window.contentView = nil
        }
        try pngs.check(writingTo: outDir)
    }

    /// The switch moved and the page on screen is the old period's: dimmed, with the progress
    /// mark; and the first read, before any page.
    func testLoadingStatesDraw() throws {
        let pngs = PlanCheckSnapshots.PNGs()
        let thirty = try XCTUnwrap(cases().first { $0.0 == "30-days-both" }?.1)
        let waiting: HistoryPageViewModel.Load = { pick in
            _ = await pick()
            try? await Task.sleep(for: .seconds(3_600))
            return nil
        }
        let pending = HistoryPageViewModel(page: thirty, load: waiting)
        pending.select(.twelveMonths)
        XCTAssertTrue(pending.isDimmed)
        try draw(pending, Self.opening, name: "switching-to-12-months-860x640", into: pngs)

        let first = HistoryPageViewModel(load: waiting)
        first.open()
        XCTAssertTrue(first.isLoading)
        try draw(first, Self.opening, name: "first-read-860x640", into: pngs)
        try pngs.check(writingTo: outDir)
    }
}
