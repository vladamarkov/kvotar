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
    static let narrow = ["five-hour-you-pay", "weekly-company-blocked", "request-amount"]

    override func setUp() {
        super.setUp()
        FixtureTimeZone.pin(self)
    }

    private func hosting(_ picture: String, width: CGFloat, height: CGFloat,
                         dark: Bool) throws -> (NSHostingView<AnyView>, NSWindow) {
        let state = try XCTUnwrap(PlanCheckPreviews.state(picture, table: PlanCheckTestTable.load()), picture)
        let root = AnyView(PlanCheckPreviews.view(state).frame(width: width, height: height, alignment: .topLeading))
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        return (hosting, window)
    }

    private func draw(_ picture: String, width: CGFloat = 640, height: CGFloat = 660, dark: Bool,
                      name: String) throws {
        let (hosting, window) = try hosting(picture, width: width, height: height, dark: dark)
        defer { window.contentView = nil }
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds), name)
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]), name)
        XCTAssertGreaterThan(png.count, 1_000, name)
        if let outDir {
            try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("\(name).png"))
        }
    }

    /// A picture of a sheet has one, with something in it: never a blank sheet over the window.
    func testEverySheetHasContent() throws {
        let sheets = ["compare", "compare-own-price", "price", "request", "request-no-readings",
                      "request-amount", "request-shared", "request-changed", "request-gone"]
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
                XCTAssertFalse(vm.panel?.comparison?.options.isEmpty ?? true, picture)
            case .price?:
                XCTAssertNotNil(vm.panel?.comparison?.priceForm, picture)
            case nil:
                XCTFail("\(picture): no sheet")
            }
        }
    }

    func testEveryStateDraws() throws {
        for picture in PlanCheckPreviews.pictures {
            for dark in [false, true] {
                try draw(picture, dark: dark, name: "\(picture)-\(dark ? "dark" : "light")")
            }
        }
        for picture in Self.narrow {
            for dark in [false, true] {
                try draw(picture, width: 460, dark: dark, name: "narrow-\(picture)-\(dark ? "dark" : "light")")
            }
        }
    }

    /// At a narrow width nothing refuses to wrap: offered only a width, the panel draws no wider
    /// than it, and grows downward, where the window scrolls, by no more than a narrow column
    /// needs. A line that can't wrap, or a part that won't shrink, draws wider and fails.
    func testTheLayoutFitsNarrowWidths() throws {
        for picture in ["five-hour-you-pay", "weekly-company-blocked", "monthly-company", "room-to-spare"] {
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
        func line(_ fixture: String, _ tool: Tool, _ account: AccountKey) throws -> PlanCheckPopoverLine {
            let l = try XCTUnwrap(PlanCheckFixtures.fixture(fixture, table: table)?.panel.line, fixture)
            return .init(tool: tool, account: account, text: l.text, spoken: l.spoken)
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
            XCTAssertEqual(long.text, "Your GPT-5.3-Codex-Spark weekly limit keeps running out ›", "the rules' words")
            vm.setPlanCheckLines([.codex: long])
            if let header = vm.codexState.header { vm.togglePinnedCard(ExplanationTarget(header.heroExplanation)) }
            maxHeight = 420
        case "no-line-footer":
            vm.claudeState = claudeState(.healthy, used: 45)
        default:
            XCTFail(name)
        }
        return (vm, maxHeight)
    }

    static let popoverPictures = ["line-claude", "line-under-advice", "line-block", "line-long-model-name",
                                  "no-line-footer"]

    /// Each picture with a line differs from the same popover without it, so the line is drawn;
    /// `no-line-footer` has none to take away.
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
            RunLoop.main.run(until: Date().addingTimeInterval(0.35))
            hosting.frame.size.height = max(hosting.fittingSize.height, 200)
            window.setContentSize(hosting.frame.size)
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            defer { window.contentView = nil }
            let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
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
                if name == "no-line-footer" {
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
