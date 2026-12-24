import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Compare plans in a real offscreen window; the view reports where it placed its parts.
/// Review c6-2, Must 4: in a short sheet the range selector stays in the frame and the scrolling
/// body keeps a visible height. Item 58: the header never changes height while the target moves,
/// and the slider is one view, never rebuilt.
@MainActor
final class PlanCheckCompareFitTests: XCTestCase {

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    @MainActor final class Placed { var frames: [PlanCheckCompareSheetView.Part: CGRect] = [:] }

    /// The sheet as the window mounts it: one view, rebuilt from the view model as it changes.
    private struct Mounted: View {
        @ObservedObject var vm: PlanCheckViewModel
        let placed: (PlanCheckCompareSheetView.Part, CGRect) -> Void
        var body: some View {
            if let sheet = vm.compareSheet {
                PlanCheckCompareSheetView(sheet: sheet, options: vm.panel?.comparison, viewModel: vm, placed: placed)
            }
        }
    }

    private final class Window {
        let window: NSWindow
        let hosting: NSView
        let placed: Placed
        init(_ window: NSWindow, _ hosting: NSView, _ placed: Placed) {
            self.window = window; self.hosting = hosting; self.placed = placed
        }
    }

    private func mount(_ vm: PlanCheckViewModel, width: CGFloat, height: CGFloat) -> Window {
        let placed = Placed()
        let view = Mounted(vm: vm, placed: { part, frame in placed.frames[part] = frame })
            .frame(width: width, height: height, alignment: .topLeading)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        settle(window)
        return Window(window, hosting, placed)
    }

    private func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        window.layoutIfNeeded()
    }

    private func snapshot(_ w: Window, _ name: String) {
        // With KVOTAR_SNAPSHOT_DIR set, the sheet is also written as a picture.
        guard let dir = ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"],
              let rep = w.hosting.bitmapImageRepForCachingDisplay(in: w.hosting.bounds) else { return }
        w.hosting.cacheDisplay(in: w.hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func sliders(in view: NSView) -> [NSSlider] {
        (view as? NSSlider).map { [$0] } ?? view.subviews.flatMap(sliders)
    }

    /// The targets the header must hold steady through: the current plan, custom shares on both
    /// sides, a priced mark (Pro, with its price row) and a long verdict (Ultra over 12 weeks).
    private let targets: [(String, (PlanCheckViewModel) -> Void)] = [
        ("current", { $0.setCompareTarget(nil) }),
        ("custom 140", { $0.setComparePercent(140) }),
        ("Pro", { $0.setCompareTarget(.plan("claude-pro")) }),
        ("custom 37", { $0.setComparePercent(37) }),
        ("Ultra", { $0.setCompareTarget(.plan("claude-ultra")) }),
    ]

    /// A5: one mounted sheet; at each width the slider's frame, the weeks control's position and
    /// the body's origin are the same for every target, the long verdict included.
    /// G1: the allowance's end is a 1 pt line taller than the bar, so the track is readable
    /// without the grey's contrast: drawn where the track ends, nowhere else above the bar.
    func testTheTrackEndIsMarked() throws {
        func alphaAbove(_ fill: Double, _ track: Double, at xs: [Int]) throws -> [CGFloat] {
            let renderer = ImageRenderer(content: PlanCheckCompareRail(fill: fill, track: track).frame(width: 200, height: 14))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let rep = NSBitmapImageRep(cgImage: image)
            // Row 1: above the 8 pt bar, which spans rows 3 to 10.
            return xs.map { rep.colorAt(x: $0, y: 1)?.alphaComponent ?? 0 }
        }
        let half = try alphaAbove(0.1, 0.5, at: [100, 60, 20, 150])
        XCTAssertGreaterThan(half[0], 0.5, "the edge at the track's end")
        XCTAssertEqual(Array(half.dropFirst()), [0, 0, 0], "nothing else above the bar")
        let over = try alphaAbove(0.8, 0.25, at: [50, 120])
        XCTAssertGreaterThan(over[0], 0.5, "the edge stays where the over part starts")
        XCTAssertEqual(over[1], 0)
        XCTAssertGreaterThan(try alphaAbove(0.1, 1, at: [199])[0], 0.5, "inside the rail at its end")
    }

    /// A8, review 1 finding 7: use within the allowance is blue (amber when exactly full), use
    /// past it red from the track's end on, and nothing red at the boundary itself.
    func testTheOverflowIsRedFromTheTrackEnd() throws {
        func pixels(_ view: some View, width: CGFloat, at xs: [Int], y: Int) throws -> [NSColor] {
            let renderer = ImageRenderer(content: view.frame(width: width, height: 14))
            renderer.scale = 1
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
            return try xs.map { try XCTUnwrap(rep.colorAt(x: $0, y: y)?.usingColorSpace(.sRGB)) }
        }
        func colour(_ c: Color) throws -> NSColor { try pixels(Rectangle().fill(c), width: 4, at: [2], y: 7)[0] }
        func same(_ a: NSColor, _ b: NSColor) -> Bool {
            abs(a.redComponent - b.redComponent) < 0.02 && abs(a.greenComponent - b.greenComponent) < 0.02
                && abs(a.blueComponent - b.blueComponent) < 0.02
        }
        let (red, blue, amber) = (try colour(Theme.red), try colour(Theme.blue), try colour(Theme.amber))
        // Use at 80% of the rail, the allowance at 25%: blue to 50 pt, red from 52 to 160.
        let over = try pixels(PlanCheckCompareRail(fill: 0.8, track: 0.25), width: 200, at: [20, 45, 60, 150, 170], y: 7)
        XCTAssertTrue(same(over[0], blue) && same(over[1], blue), "within: \(over)")
        XCTAssertTrue(same(over[2], red) && same(over[3], red), "past the allowance: \(over)")
        XCTAssertFalse(same(over[4], red), "the red stops at the use: \(over[4])")
        // Exactly full: amber to the track's end, no red anywhere past it.
        let full = try pixels(PlanCheckCompareRail(fill: 0.5, track: 0.5, full: true), width: 200, at: [40, 95, 106, 150], y: 7)
        XCTAssertTrue(same(full[0], amber) && same(full[1], amber), "\(full)")
        XCTAssertFalse(same(full[2], red) || same(full[3], red), "\(full)")
    }

    /// Review 2, finding 1: one point of use past the allowance shows red, at 1x and 2x (the
    /// review's 14% week at 13% on a 200% scale, 200 pt wide), and the allowance's marker still
    /// shows above and below the bar.
    func testAOnePointOverflowIsRed() throws {
        func image(_ view: some View, scale: CGFloat) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: view.frame(width: 200, height: 14))
            renderer.scale = scale
            return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        }
        func near(_ a: NSColor?, _ b: NSColor?) -> Bool {
            guard let a = a?.usingColorSpace(.sRGB), let b = b?.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) < 0.02 && abs(a.greenComponent - b.greenComponent) < 0.02
                && abs(a.blueComponent - b.blueComponent) < 0.02 && a.alphaComponent > 0.98
        }
        let red = try image(Rectangle().fill(Theme.red), scale: 1).colorAt(x: 100, y: 7)
        let marker = try image(Rectangle().fill(Theme.textSecondary), scale: 1).colorAt(x: 100, y: 7)
        for scale: CGFloat in [1, 2] {
            let rep = try image(PlanCheckCompareRail(fill: 14.0 / 200, track: 13.0 / 200), scale: scale)
            let s = Int(scale)
            // x 13 to 14 pt is the overflow; the bar spans y 3 to 11 pt.
            for x in (13 * s)..<(14 * s) {
                XCTAssertTrue(near(rep.colorAt(x: x, y: 7 * s), red), "\(scale)x: \(String(describing: rep.colorAt(x: x, y: 7 * s)))")
                XCTAssertTrue(near(rep.colorAt(x: x, y: 1 * s), marker), "\(scale)x: the marker above the bar")
                XCTAssertTrue(near(rep.colorAt(x: x, y: 13 * s), marker), "\(scale)x: the marker below the bar")
            }
            XCTAssertFalse(near(rep.colorAt(x: 12 * s, y: 7 * s), red), "\(scale)x: within the allowance")
        }
    }

    func testTheHeaderKeepsItsHeightForEveryTarget() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let vm = state.viewModel
        vm.setCompareRange(.twelve)
        for width: CGFloat in [360, 428, 580] {
            vm.setCompareTarget(nil)
            let w = mount(vm, width: width, height: 640)
            var seen: [String: [PlanCheckCompareSheetView.Part: CGRect]] = [:]
            for (name, choose) in targets {
                choose(vm)
                settle(w.window)
                seen[name] = w.placed.frames
                snapshot(w, "compare-header-\(Int(width))-\(name.replacingOccurrences(of: " ", with: "-"))")
            }
            let first = try XCTUnwrap(seen["current"])
            for part in [PlanCheckCompareSheetView.Part.slider, .ranges] {
                XCTAssertNotNil(first[part], "\(part) placed at \(width)")
            }
            for (name, frames) in seen {
                XCTAssertEqual(frames[.slider], first[.slider], "slider frame at \(width), \(name)")
                XCTAssertEqual(frames[.ranges]?.origin, first[.ranges]?.origin, "weeks control at \(width), \(name)")
                XCTAssertEqual(frames[.body]?.minY, first[.body]?.minY, "body origin at \(width), \(name)")
            }
            w.window.contentView = nil
        }
        // The case is a long verdict: Ultra over 12 weeks has several lines under Details.
        vm.setCompareTarget(.plan("claude-ultra"))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(vm.compareSheet).details.count, 2, "\(String(describing: vm.compareSheet?.details))")
    }

    /// A6: the slider is one platform view for the life of the sheet: changing the target, the
    /// range or the price row never replaces it. Uninterrupted dragging is Vladimir's look.
    func testTheSliderIsNeverRebuilt() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let vm = state.viewModel
        for width: CGFloat in [360, 580] {
            vm.setCompareTarget(nil)
            let w = mount(vm, width: width, height: 640)
            let before = sliders(in: w.hosting)
            XCTAssertEqual(before.count, 1, "one slider at \(width)")
            for (name, choose) in targets + [("range 4", { $0.setCompareRange(.four) })] {
                choose(vm)
                settle(w.window)
                let now = sliders(in: w.hosting)
                XCTAssertEqual(now.count, 1, "\(name) at \(width)")
                XCTAssertTrue(now.first === before.first, "the slider was rebuilt for \(name) at \(width)")
            }
            w.window.contentView = nil
        }
    }

    /// A click at the middle of a placed frame, delivered as AppKit delivers one: through the
    /// window's `sendEvent`, to a window ordered in far off every display, as the popover's click
    /// tests do. Calling the hit view's `mouseDown` directly bypasses the window's event routing,
    /// which newer macOS uses for SwiftUI buttons: there such a click never reached `Details ›`.
    private func click(_ w: Window, _ frame: CGRect) {
        if !w.window.isVisible {
            w.window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            w.window.orderFrontRegardless()
            settle(w.window)
        }
        let point = NSPoint(x: frame.midX, y: w.hosting.bounds.height - frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: w.window.windowNumber, context: nil, eventNumber: 0,
                                                 clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            w.window.sendEvent(event)
        }
        settle(w.window)
    }

    /// Review 1, finding 7 (A7): `Details ›` opens the remaining lines and `Hide details` closes
    /// them again, clicked in the mounted sheet.
    func testDetailsOpenAndClose() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let sheet = try XCTUnwrap(state.viewModel.compareSheet)
        XCTAssertFalse(sheet.details.isEmpty)
        let w = mount(state.viewModel, width: 428, height: 900)
        XCTAssertNil(w.placed.frames[.details], "closed at first")
        let link = try XCTUnwrap(w.placed.frames[.detailsLink], "no Details link")
        click(w, link)
        let shown = try XCTUnwrap(w.placed.frames[.details], "Details didn't open")
        XCTAssertGreaterThan(shown.height, 14 * CGFloat(sheet.details.count) - 1, "every line: \(shown)")
        XCTAssertGreaterThanOrEqual(shown.minY, link.maxY, "under the link")
        w.placed.frames[.details] = nil
        click(w, try XCTUnwrap(w.placed.frames[.detailsLink]))
        XCTAssertNil(w.placed.frames[.details], "Details didn't close")
        click(w, try XCTUnwrap(w.placed.frames[.detailsLink]))
        XCTAssertNotNil(w.placed.frames[.details], "and opens again")
        w.window.orderOut(nil)
        w.window.contentView = nil
    }

    /// Review 1, finding 7 (R8): two Codex windows that end on one day, labelled by their ranges
    /// with times, are drawn whole in the narrowest sheet: no label is cut.
    func testRangeLabelsAreWholeAtTheNarrowestWidth() throws {
        typealias F = PlanCheckFixtures
        let (d, h) = (F.day, F.hour)
        let table = try PlanCheckTestTable.load()
        let r = F.Recorder(tool: .codex, account: F.codexKey)
        func window(from: TimeInterval, due: TimeInterval, end: TimeInterval?, to: TimeInterval = 0, weekly: Double) {
            var t = from
            let last = end.map { $0 - 2 * h } ?? to
            while t <= last {
                let late = end.map { t >= $0 - d } ?? false
                r.write(r.codex(five: F.L(4, t + 5 * h), weekly: F.L(late ? weekly : min(weekly, 10), due), at: t), at: t)
                t += 4 * h
            }
        }
        window(from: 25 * d, due: 32 * d, end: 32 * d, weekly: 20)
        window(from: 32 * d, due: 39 * d, end: 36 * d, weekly: 94)
        window(from: 36 * d, due: 43 * d, end: 41 * d, weekly: 97)
        window(from: 41 * d, due: 48 * d, end: 41 * d + 8 * h, weekly: 97)
        window(from: 41 * d + 8 * h, due: 48 * d + 8 * h, end: nil, to: 47 * d, weekly: 20)
        let result = r.evaluate(asOf: 47 * d, table: table)
        let panel = PlanCheckDisplay.panel(result, context: .init(email: nil, table: table, now: F.base + 47 * d))
        let vm = PlanCheckViewModel(tools: [.codex], selected: .codex, load: { _, _ in .panel(panel) },
                                    save: { _, _, _ in }, copy: { _ in true }, clock: .fixed(F.base + 47 * d))
        vm.seed(.codex, account: F.codexKey, content: .available(panel))
        vm.select(.codex)
        vm.open(.comparison)
        let sheet = try XCTUnwrap(vm.compareSheet)
        let weekly = try XCTUnwrap(sheet.limits.first { $0.name == "Weekly" })
        let ranged = weekly.rows.map(\.label).filter { !$0.hasPrefix("Week to ") }
        XCTAssertEqual(ranged.count, 2, "\(ranged)")
        let w = mount(vm, width: 360, height: 1200)
        snapshot(w, "compare-codex-same-day-360")
        for label in ranged {
            XCTAssertTrue(label.contains("am") || label.contains("pm"), label)
            let frame = try XCTUnwrap(w.placed.frames[.label(label)], "\(label) not drawn")
            // What the label needs at its column's width, with no line limit.
            let need = ImageRenderer(content: Text(label).font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true).frame(width: 128, alignment: .leading))
            let needed = try XCTUnwrap(need.nsImage?.size.height)
            let line = try XCTUnwrap(ImageRenderer(content: Text("Mar").font(.system(size: 12)).fixedSize()).nsImage?.size.height)
            XCTAssertLessThanOrEqual(needed, 2 * line + 1, "\(label) needs more than two lines")
            XCTAssertGreaterThanOrEqual(frame.height + 0.5, needed, "\(label) cut: \(frame) < \(needed)")
            XCTAssertLessThanOrEqual(frame.width, 128.5, "\(label): \(frame)")
        }
        w.window.contentView = nil
    }

    /// The short sheet: the weeks control in the frame, the body with a visible height.
    func testTheRangeSelectorAndBodyStayVisibleInAShortSheet() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        state.viewModel.setCompareRange(.twelve)
        for width: CGFloat in [360, 428] {
            let height: CGFloat = 360
            let w = mount(state.viewModel, width: width, height: height)
            snapshot(w, "short-compare-ultra-12-\(Int(width))x\(Int(height))")
            let ranges = try XCTUnwrap(w.placed.frames[.ranges], "no selector at \(width)")
            XCTAssertLessThanOrEqual(ranges.maxY, height, "selector below the frame at \(width): \(ranges)")
            let body = try XCTUnwrap(w.placed.frames[.body], "no body at \(width)")
            let visible = min(body.maxY, height) - max(body.minY, 0)
            XCTAssertGreaterThanOrEqual(visible, 100, "body visible \(visible) pt at \(width)")
            w.window.contentView = nil
        }
    }
}

extension PlanCheckCompareFitTests {
    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    private func scrollDown(_ w: Window, _ scroll: NSScrollView, to offset: CGFloat = 80) throws {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(w.window)
        let title = try XCTUnwrap(w.placed.frames[.title])
        let body = try XCTUnwrap(w.placed.frames[.body])
        XCTAssertLessThan(title.maxY, body.minY)
    }

    private func checkTop(_ w: Window, _ scroll: NSScrollView, initial: CGRect) throws {
        let title = try XCTUnwrap(w.placed.frames[.title])
        let body = try XCTUnwrap(w.placed.frames[.body])
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
        XCTAssertEqual(title.minY, initial.minY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(title.minY, body.minY)
        XCTAssertLessThanOrEqual(title.maxY, body.maxY)
    }

    func testRangeChangeReturnsToTheTitleEvenWithIdenticalRows() throws {
        let fixture = try PlanCheckCompareTests.codexPeriods(4)
        let panel = fixture.panel
        let vm = PlanCheckViewModel(tools: [.codex], selected: .codex, load: { _, _ in .panel(panel) },
                                    save: { _, _, _ in }, copy: { _ in true }, clock: .fixed(fixture.result.asOf))
        vm.seed(.codex, account: PlanCheckFixtures.codexKey, content: .available(panel))
        vm.select(.codex)
        vm.open(.comparison)
        vm.setComparePercent(140)
        let w = mount(vm, width: 470, height: 520)
        defer { w.window.contentView = nil }
        let scroll = try XCTUnwrap(scrollView(in: w.hosting))
        let initial = try XCTUnwrap(w.placed.frames[.title])
        let original = try XCTUnwrap(vm.compareSheet)
        XCTAssertEqual(original.range, .eight)
        XCTAssertEqual(original.limits.first?.rows.count, 4)
        for range in [PlanComparison.Range.twelve, .eight] {
            try scrollDown(w, scroll)
            vm.setCompareRange(range)
            settle(w.window)
            let shown = try XCTUnwrap(vm.compareSheet)
            XCTAssertEqual(shown.range, range)
            XCTAssertEqual(shown.limits, original.limits)
            XCTAssertEqual(shown.summaryTitle, original.summaryTitle)
            XCTAssertEqual(shown.lead, original.lead)
            XCTAssertEqual(shown.percent, 140)
            try checkTop(w, scroll, initial: initial)
            if range == .twelve { snapshot(w, "compare-four-of-twelve") }
        }

        let refreshed = try PlanCheckCompareTests.codexPeriods(5).panel
        try scrollDown(w, scroll)
        for change in [{ vm.setCompareRange(.eight) }, { vm.setComparePercent(150) },
                       { vm.show(.codex, content: .available(refreshed)) }] {
            change()
            settle(w.window)
            XCTAssertEqual(scroll.contentView.bounds.minY, 80, accuracy: 1)
        }
        XCTAssertEqual(vm.compareSheet?.percent, 150)
        XCTAssertEqual(vm.compareSheet?.limits.first?.rows.count, 5)
    }

    func testRangeChangeReturnsToTheTitleWhenRowsShrinkWithDetailsOpen() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("compare-max-ultra", table: PlanCheckTestTable.load()))
        let vm = state.viewModel
        let w = mount(vm, width: 360, height: 540)
        defer {
            w.window.orderOut(nil)
            w.window.contentView = nil
        }
        let scroll = try XCTUnwrap(scrollView(in: w.hosting))
        let initial = try XCTUnwrap(w.placed.frames[.title])
        let slider = try XCTUnwrap(sliders(in: w.hosting).first)
        let price = try XCTUnwrap(vm.compareSheet?.price)
        click(w, try XCTUnwrap(w.placed.frames[.detailsLink]))
        XCTAssertNotNil(w.placed.frames[.details])
        for range in [PlanComparison.Range.twelve, .four] {
            try scrollDown(w, scroll, to: range == .four ? 600 : 80)
            w.placed.frames[.details] = nil
            vm.setCompareRange(range)
            settle(w.window)
            XCTAssertEqual(vm.compareSheet?.limits.first?.rows.count, range.rawValue)
            XCTAssertEqual(vm.compareTarget, .plan("claude-ultra"))
            XCTAssertEqual(vm.compareSheet?.price, price)
            XCTAssertTrue(sliders(in: w.hosting).first === slider)
            try checkTop(w, scroll, initial: initial)
            XCTAssertNotNil(w.placed.frames[.details])
            if range == .four { snapshot(w, "compare-narrow-four-details") }
        }
    }
}
