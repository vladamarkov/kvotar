import XCTest
import SwiftUI
import KvotarCore
@testable import KvotarUI

/// Every Plan check state drawn through a real offscreen `NSHostingView`, light and dark. Always
/// drawn in memory, so it proves each state draws; with `KVOTAR_SNAPSHOT_DIR` set it also writes
/// the pictures. Whether a state fits is checked by eye, and by the layout test at 460 and 340 pt.
@MainActor
final class PlanCheckSnapshots: XCTestCase {

    private var outDir: String? { ProcessInfo.processInfo.environment["KVOTAR_SNAPSHOT_DIR"] }
    static let narrow = ["five-hour-you-pay", "weekly-company-blocked", "request-amount", "compare-max", "overview", "request"]

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    /// What `view` draws once the main run loop has nothing more to change in it: drawn, the
    /// loop run over what is pending, drawn again, until two pictures agree. A fixed wait cost
    /// more than the drawing, and proved no more.
    static func settled(_ view: NSView, limit: TimeInterval = 2) throws -> NSBitmapImageRep {
        func picture() throws -> NSBitmapImageRep {
            let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep
        }
        func bytes(_ rep: NSBitmapImageRep) -> Data { Data(bytes: rep.bitmapData!, count: rep.bytesPerPlane) }
        let deadline = Date().addingTimeInterval(limit)
        var last = try picture()
        while true {
            RunLoop.main.run(mode: .default, before: Date())
            view.window?.layoutIfNeeded()
            let next = try picture()
            if bytes(next) == bytes(last) || Date() > deadline { return next }
            last = next
        }
    }

    private func hosting(_ picture: String, width: CGFloat, height: CGFloat,
                         dark: Bool) throws -> (NSHostingView<AnyView>, NSWindow, NSBitmapImageRep) {
        let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture)
        let root = AnyView(PlanCheckPreviews.view(state).frame(width: width, height: height, alignment: .topLeading))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        return (hosting, window, try Self.settled(hosting))
    }

    /// Draws a state and hands its picture to `pngs`, which encodes it while the next one draws.
    private func draw(_ picture: String, width: CGFloat = 640, height: CGFloat = 660, dark: Bool,
                      name: String, into pngs: PNGs) throws {
        let (_, window, rep) = try hosting(picture, width: width, height: height, dark: dark)
        defer { window.contentView = nil }
        pngs.encode(rep, name: name)
    }

    /// Pictures encoded as PNG off the main thread, each its own picture; `check` waits for all
    /// of them and asserts on each in the order drawn: encoded, not blank, and written when asked.
    final class PNGs: @unchecked Sendable {
        private let group = DispatchGroup()
        private let lock = NSLock()
        private var encoded: [(name: String, png: Data?)] = []
        private var order: [String] = []

        func encode(_ rep: NSBitmapImageRep, name: String) {
            order.append(name)
            let box = Box(rep: rep)
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                let png = box.rep.representation(using: .png, properties: [:])
                self.lock.withLock { self.encoded.append((name, png)) }
            }
        }

        func check(writingTo outDir: String?) throws {
            group.wait()
            let byName = lock.withLock { Dictionary(encoded.map { ($0.name, $0.png) }, uniquingKeysWith: { a, _ in a }) }
            for name in order {
                let png = try XCTUnwrap(byName[name] ?? nil, name)
                XCTAssertGreaterThan(png.count, 1_000, name)
                if let outDir {
                    try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png"))
                }
            }
        }

        /// A picture no other thread touches once handed over.
        private struct Box: @unchecked Sendable { let rep: NSBitmapImageRep }
    }

    /// A picture of a sheet has one, with something in it: never a blank sheet over the window.
    func testEverySheetHasContent() throws {
        let sheets = ["overview-compare", "compare", "compare-own-price", "compare-max", "compare-max-ultra", "price", "request", "request-neutral", "request-no-readings",
                      "request-amount", "request-shared", "request-changed", "request-gone", "request-replace",
                      "request-work-unticked"]
        for picture in PlanCheckPreviews.pictures {
            let vm = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture).viewModel
            guard sheets.contains(picture) else {
                XCTAssertNil(vm.sheet, picture)
                continue
            }
            switch vm.sheet {
            case .request?:
                XCTAssertTrue(vm.draftChanged || (vm.draftFacts != nil && vm.draft != nil), picture)
            case .comparison?:
                let sheet = try XCTUnwrap(vm.compareSheet, picture)
                XCTAssertFalse(sheet.limits.isEmpty, picture)
            case .price?:
                XCTAssertNotNil(vm.panel?.priceForm, picture)
            case nil:
                XCTFail("\(picture): no sheet")
            }
        }
    }

    func testEveryStateDraws() throws {
        let pngs = PNGs()
        for picture in PlanCheckPreviews.pictures {
            for dark in [false, true] {
                try draw(picture, dark: dark, name: "\(picture)-\(dark ? "dark" : "light")", into: pngs)
            }
        }
        // The layout plan's two widths: every state at 460 pt too.
        for picture in PlanCheckPreviews.pictures {
            for dark in [false, true] {
                try draw(picture, width: 460, dark: dark, name: "narrow-\(picture)-\(dark ? "dark" : "light")",
                         into: pngs)
            }
        }
        try pngs.check(writingTo: outDir)
    }

    /// The message field is as tall as its text, sign-off included, at both widths (coordinator,
    /// c10): no line hidden below the field's visible area, the weekly request's longest.
    func testTheMessageFieldShowsTheWholeMessage() throws {
        func textViews(_ view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
        }
        for picture in ["request", "request-shared"] {
            for width: CGFloat in [640, 460] {
                let (hosting, window, _) = try hosting(picture, width: width, height: 900, dark: false)
                defer { window.contentView = nil }
                let editor = try XCTUnwrap(textViews(hosting).first { $0.isEditable }, picture)
                XCTAssertTrue(editor.string.hasSuffix("Thanks!"), editor.string)
                let manager = try XCTUnwrap(editor.layoutManager)
                let container = try XCTUnwrap(editor.textContainer)
                manager.ensureLayout(for: container)
                let used = manager.usedRect(for: container).height + 2 * editor.textContainerInset.height
                let visible = try XCTUnwrap(editor.enclosingScrollView).contentView.bounds.height
                XCTAssertLessThanOrEqual(used, visible + 0.5, "\(picture) at \(width): the message is cut off")
            }
        }
    }

    /// The weeks below the fold (review c6-1, must fix 1): tall pictures of the states whose
    /// rows were cramped or stretched, at both widths, light and dark.
    func testTheWeeksDrawTall() throws {
        let pngs = PNGs()
        for picture in ["claude-max-model", "codex-over-allowance", "codex-two-weeks", "early-look-claude", "blocked-now"] {
            for width: CGFloat in [640, 460] {
                for dark in [false, true] {
                    try draw(picture, width: width, height: 1390, dark: dark,
                             name: "tall-\(Int(width))-\(picture)-\(dark ? "dark" : "light")", into: pngs)
                }
            }
        }
        try pngs.check(writingTo: outDir)
    }

    /// The question before an answer and after each one (ruling 29 b), tall enough to show the
    /// question box under the reasons, at both widths, light and dark.
    func testTheAnswersDrawTall() throws {
        let pngs = PNGs()
        for picture in PlanCheckPreviews.pictures where picture.hasPrefix("answer-") {
            for width: CGFloat in [640, 460] {
                for dark in [false, true] {
                    try draw(picture, width: width, height: 1100, dark: dark,
                             name: "tall-\(Int(width))-\(picture)-\(dark ? "dark" : "light")", into: pngs)
                }
            }
        }
        try pngs.check(writingTo: outDir)
    }

    /// At a narrow width nothing refuses to wrap: offered only a width, the panel draws no wider
    /// than it, and grows downward, where the window scrolls, by no more than a narrow column
    /// needs. A line that can't wrap, or a part that won't shrink, draws wider and fails.
    func testTheLayoutFitsNarrowWidths() throws {
        for picture in ["five-hour-you-pay", "weekly-company-blocked", "monthly-company", "room-to-spare",
                        "claude-max-model", "codex-two-weeks", "codex-over-allowance", "week-open"] {
            let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()))
            let panel = try XCTUnwrap(state.viewModel.panel)
            func size(_ width: CGFloat) -> CGSize {
                let renderer = ImageRenderer(content: PlanCheckPanelView(
                    panel: panel, current: true, keptNote: nil, viewModel: state.viewModel,
                    whyOpen: .constant(true), questionOpen: .constant(true), showAllStops: .constant(false)))
                renderer.proposedSize = ProposedViewSize(width: width, height: nil)
                return renderer.nsImage?.size ?? .zero
            }
            let wide = size(640 - 48)
            XCTAssertGreaterThan(wide.height, 0, picture)
            for width: CGFloat in [460, 340] {
                let narrow = size(width - 48)
                XCTAssertGreaterThan(narrow.width, 0, "\(picture) at \(width): nothing drawn")
                XCTAssertGreaterThan(narrow.height, 0, "\(picture) at \(width): nothing drawn")
                XCTAssertLessThanOrEqual(narrow.width, width - 48 + 0.5, "\(picture) at \(width): wider than offered")
                XCTAssertLessThanOrEqual(narrow.height, wide.height * 2.5, "\(picture) at \(width): grew too long")
            }
        }
    }

    /// The Overview and the header at 640, 460 and 340 pt: no wider than offered; at 460 the
    /// cards stack rather than squeeze.
    func testTheOverviewFitsNarrowWidths() throws {
        let state = try XCTUnwrap(PlanCheckPreviews.state("overview", table: PlanCheckTestTable.load()))
        XCTAssertTrue(state.viewModel.showsOverview)
        for width: CGFloat in [640, 460, 340] {
            let narrow = width < 540
            let side: CGFloat = narrow ? 16 : 24
            // The window is never narrower than 460 pt: the header is measured at its widths.
            var views = [("overview", AnyView(PlanCheckOverviewView(viewModel: state.viewModel, narrow: narrow)))]
            if width >= 460 { views.append(("header", AnyView(PlanCheckHeader(viewModel: state.viewModel, side: side)))) }
            for (name, view) in views {
                let renderer = ImageRenderer(content: view)
                renderer.proposedSize = ProposedViewSize(width: width - (name == "header" ? 0 : 2 * side), height: nil)
                let size = renderer.nsImage?.size ?? .zero
                XCTAssertGreaterThan(size.height, 0, "\(name) at \(width): nothing drawn")
                XCTAssertLessThanOrEqual(size.width, width - (name == "header" ? 0 : 2 * side) + 0.5,
                                         "\(name) at \(width): wider than offered")
            }
        }
    }

    /// Compare plans at the sheet's widths: offered only a width, it draws no wider than it.
    func testTheComparisonFitsNarrowWidths() throws {
        for picture in ["compare-max", "compare-max-ultra", "compare"] {
            let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()))
            let sheet = try XCTUnwrap(state.viewModel.compareSheet, picture)
            for width: CGFloat in [600, 460, 360] {
                let renderer = ImageRenderer(content: PlanCheckCompareSheetView(
                    sheet: sheet, options: state.viewModel.panel?.comparison, viewModel: state.viewModel, scrolls: false))
                renderer.proposedSize = ProposedViewSize(width: width, height: nil)
                let size = renderer.nsImage?.size ?? .zero
                XCTAssertGreaterThan(size.height, 0, "\(picture) at \(width): nothing drawn")
                XCTAssertLessThanOrEqual(size.width, width + 0.5, "\(picture) at \(width): wider than offered")
            }
        }
    }

    // MARK: The popover line (step 4)

    private let popoverNow = Date(timeIntervalSince1970: 1_789_000_000)

    private func claudeState(_ appState: AppState, used: Double, blocked: Bool = false,
                             runway: Double = 400) -> ClaudeDisplayState {
        let snapshot = QuotaSnapshot(
            tool: .claude, primaryUsedPct: used, primaryResetsAt: popoverNow.addingTimeInterval(2 * 3600),
            primaryWindowSeconds: 18_000, secondaryUsedPct: 40,
            secondaryResetsAt: popoverNow.addingTimeInterval(5 * 86_400), rateLimitReached: blocked,
            extraUsage: .disabled, source: .oauth, planType: "max")
        let forecast = Forecast(tool: .claude, tier: .fullRunway, runwayMinutes: runway, burnRatePerMin: 0.6,
                                isEstimate: false, pollCount: 10)
        let base = DisplayFormatter.claude(state: appState, snapshot: snapshot, forecast: forecast,
                                           pollAsOf: popoverNow.addingTimeInterval(-35), now: popoverNow)
        return ClaudeDisplayState(dot: base.dot, phase: .content, header: base.header,
                                  recommendation: base.recommendation,
                                  recommendationSeverity: base.recommendationSeverity,
                                  otherLimits: base.otherLimits,
                                  localActivity: Stub.local(tool: .claude, tokens: "1.2M", sessions: "3 sessions"))
    }

    private func sparkState() -> CodexDisplayState {
        let spark = AdditionalRateLimit(
            id: "spark", name: "GPT-5.3-Codex-Spark", usedPercent: 0,
            resetsAt: popoverNow.addingTimeInterval(2 * 3600), primaryWindowSeconds: 18_000,
            secondary: .init(usedPercent: 97, resetsAt: popoverNow.addingTimeInterval(5 * 86_400),
                             windowSeconds: 604_800))
        let snapshot = QuotaSnapshot(
            tool: .codex, primaryUsedPct: 2, primaryResetsAt: popoverNow.addingTimeInterval(5 * 86_400),
            primaryWindowSeconds: 604_800, secondaryUsedPct: nil, secondaryResetsAt: nil,
            rateLimitReached: false, additionalRateLimits: [spark], source: .appServerRPC, planType: "pro")
        let forecast = Forecast(tool: .codex, tier: .fullRunway, runwayMinutes: 1_000, burnRatePerMin: 0.005,
                                isEstimate: false, pollCount: 10)
        let base = DisplayFormatter.codex(state: .healthy, snapshot: snapshot, forecast: forecast,
                                          pollAsOf: popoverNow.addingTimeInterval(-35), now: popoverNow)
        return CodexDisplayState(dot: base.dot, phase: .content, header: base.header,
                                 windowGrain: base.windowGrain, otherLimits: base.otherLimits,
                                 localActivity: Stub.local(tool: .codex, tokens: "14.4M", sessions: "4 threads"))
    }

    /// The popover with a Plan check line taken from a fixture's own panel, so its words are the
    /// rules' words.
    private func popover(_ name: String) throws -> (AppViewModel, CGFloat?) {
        let table = try PlanCheckTestTable.load()
        let claude = AccountKey(rawValue: "claude:synthetic-pictures")
        let codex = AccountKey(rawValue: "codex:synthetic-pictures")
        let vm = AppViewModel()
        vm.forcedFixtures = [:]
        vm.setAccount(tool: .claude, account: claude)
        vm.setAccount(tool: .codex, account: codex)
        func line(_ fixture: String, _ tool: Tool, _ account: AccountKey,
                  _ choices: [PlanCheckChoice] = []) throws -> PlanCheckPopoverLine {
            let panel = try XCTUnwrap(PlanCheckFixtures.fixture(fixture, table: table, choices: choices)?.panel, fixture)
            let l = try XCTUnwrap(panel.line, fixture)
            return .init(tool: tool, account: account, text: l.text, spoken: l.spoken, icon: l.icon,
                         reason: panel.popoverReason)
        }
        // Ruling 29 c: the row on either tool, one fixture per recommendation kind.
        func row(_ tool: Tool, _ fixture: String, _ choices: [PlanCheckChoice] = []) throws {
            if tool == .claude {
                vm.claudeState = claudeState(.healthy, used: 45)
                vm.setPlanCheckLines([.claude: try line(fixture, .claude, claude, choices)])
            } else {
                vm.activeTab = .codex
                vm.codexState = sparkState()
                vm.setPlanCheckLines([.codex: try line(fixture, .codex, codex, choices)])
            }
        }
        var maxHeight: CGFloat?
        vm.activeTab = .claude
        switch name {
        case "line-claude":
            vm.claudeState = claudeState(.healthy, used: 45)
            vm.setPlanCheckLines([.claude: try line("max", .claude, claude)])
        case "line-under-advice":
            vm.claudeState = claudeState(.atRisk, used: 82, runway: 30)
            XCTAssertNotNil(vm.claudeState.recommendation, "advice above the line")
            vm.setPlanCheckLines([.claude: try line("max", .claude, claude)])
        case "line-block":
            vm.claudeState = claudeState(.overQuota, used: 100, blocked: true)
            vm.setPlanCheckLines([.claude: try line("weekly-company-blocked", .claude, claude)])
        case "line-long-model-name":
            vm.activeTab = .codex
            vm.codexState = sparkState()
            let long = try line("model-long-name", .codex, codex)
            // The line is the recommendation (ruling 28 a), the model's name in the window only.
            XCTAssertEqual(long.text, "Keep Plus for now", "the recommendation")
            vm.setPlanCheckLines([.codex: long])
            if let header = vm.codexState.header { vm.togglePinnedCard(ExplanationTarget(header.heroExplanation)) }
            maxHeight = 420
        case "row-keep-claude": try row(.claude, "compare-max", [.answer(.once)])
        case "row-keep-codex": try row(.codex, "fits")
        case "row-keep-for-now-claude": try row(.claude, "max")
        case "row-keep-for-now-codex": try row(.codex, "codex-two-weeks")
        case "row-upgrade-claude": try row(.claude, "max", [.answer(.often)])
        case "row-upgrade-codex": try row(.codex, "five-hour-you-pay", [.answer(.often)])
        case "row-downgrade-claude": try row(.claude, "compare-max", [.answer(.never)])
        case "row-downgrade-codex": try row(.codex, "compare-max", [.answer(.never)])
        case "row-credits-claude": try row(.claude, "credits-spend", [.answer(.once)])
        case "row-ask-limit-codex": try row(.codex, "company-paid", [.answer(.often)])
        case "row-blocked-claude":
            vm.claudeState = claudeState(.overQuota, used: 100, blocked: true)
            vm.setPlanCheckLines([.claude: try line("weekly-company-blocked", .claude, claude)])
        case "row-blocked-codex":
            vm.activeTab = .codex
            vm.codexState = sparkState()
            vm.setPlanCheckLines([.codex: try line("blocked-now", .codex, codex)])
        case "row-set-aside-claude":
            // Set aside: no line, the row shows the plan alone.
            vm.claudeState = claudeState(.healthy, used: 45)
            let set = try XCTUnwrap(PlanCheckFixtures.fixture("set-aside", table: table))
            XCTAssertNil(set.panel.line, "set aside: no line")
            vm.setPlanCheckLines([:])
        case "row-set-aside-codex":
            vm.activeTab = .codex
            vm.codexState = sparkState()
            vm.setPlanCheckLines([:])
        case "no-line-footer":
            vm.claudeState = claudeState(.healthy, used: 45)
        case "loading-row":
            vm.claudeState = ClaudeDisplayState(dot: .grey, phase: .loading)
        case "idle-row":
            vm.activeTab = .codex
            vm.codexState = CodexDisplayState(dot: .grey, phase: .idle)
        default:
            XCTFail(name)
        }
        return (vm, maxHeight)
    }

    static let popoverPictures = ["line-claude", "line-under-advice", "line-block", "line-long-model-name",
                                  "no-line-footer", "loading-row", "idle-row",
                                  "row-keep-claude", "row-keep-codex", "row-keep-for-now-claude", "row-keep-for-now-codex",
                                  "row-upgrade-claude", "row-upgrade-codex", "row-downgrade-claude", "row-downgrade-codex",
                                  "row-credits-claude", "row-ask-limit-codex", "row-blocked-claude", "row-blocked-codex",
                                  "row-set-aside-claude", "row-set-aside-codex"]

    /// Each picture with a line differs from the same popover without it, so the line is drawn;
    /// `no-line-footer` has none to take away.
    ///
    /// Each popover is drawn at its own height, as the app sizes it. The hosting view caps its
    /// window at that height on a later turn of the main loop, so a popover drawn at any other
    /// height (once a 200 pt floor, taller than the loading popover's 176) came out at either
    /// height, depending on whether that turn came before the drawing settled.
    func testThePopoverLineDraws() throws {
        func draw(_ vm: AppViewModel, maxHeight: CGFloat?, dark: Bool) throws -> NSBitmapImageRep {
            vm.popoverMaxHeight = maxHeight
            let hosting = NSHostingView(rootView: PopoverView().environmentObject(vm))
            hosting.frame = NSRect(x: 0, y: 0, width: 340, height: 900)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered,
                                  defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.layoutIfNeeded()
            defer { window.contentView = nil }
            _ = try Self.settled(hosting)
            let height = hosting.fittingSize.height
            hosting.frame.size.height = height
            window.setContentSize(hosting.frame.size)
            window.layoutIfNeeded()
            let rep = try Self.settled(hosting)
            // The settled drawing is the popover at its own height, not one it is still leaving.
            XCTAssertEqual(hosting.bounds.height, height)
            XCTAssertEqual(CGFloat(rep.pixelsHigh), height * window.backingScaleFactor)
            return rep
        }
        func bytes(_ rep: NSBitmapImageRep) -> Data { Data(bytes: rep.bitmapData!, count: rep.bytesPerPlane) }
        for name in Self.popoverPictures {
            for dark in [false, true] {
                let (vm, maxHeight) = try popover(name)
                let rep = try draw(vm, maxHeight: maxHeight, dark: dark)
                let (bare, _) = try popover(name)
                bare.setPlanCheckLines([:])
                let without = try draw(bare, maxHeight: maxHeight, dark: dark)
                if ["no-line-footer", "loading-row", "idle-row", "row-set-aside-claude", "row-set-aside-codex"].contains(name) {
                    XCTAssertEqual(bytes(rep), bytes(without), name)
                } else {
                    XCTAssertNotEqual(bytes(rep), bytes(without), "\(name): the line is drawn")
                }
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), name)
                if let outDir {
                    try png.write(to: URL(fileURLWithPath: outDir)
                        .appendingPathComponent("popover-\(name)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
