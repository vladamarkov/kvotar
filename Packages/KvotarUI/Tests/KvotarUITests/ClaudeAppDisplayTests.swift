import XCTest
import KvotarCore
@testable import KvotarUI

final class ClaudeAppDisplayTests: XCTestCase {
    func testActionsMatchStateAndGate() {
        let states: [ClaudeAppConnection.State] = [.unavailable, .signInRequired, .ready, .permissionRequired, .expired,
            .ambiguous, .accountChanged, .noEntry, .unreadable, .connected, .codeIdentityDiffers]
        for state in states {
            for gate in [true, false] {
                let connection = ClaudeAppConnection(state: state, gate: gate, appPresent: true, codeAbsent: true, usingApp: true)
                let card = DisplayFormatter.claudeAppCard(connection)
                XCTAssertEqual(card?.action != nil, connection.offersConnection)
                if let card {
                    let copy = [card.title, card.detail, card.permissionNote ?? ""].joined(separator: " ")
                    for word in UserCopyRules.pollingWords { XCTAssertFalse(copy.lowercased().contains(word.lowercased()), word) }
                }
                if state == .permissionRequired, gate { XCTAssertEqual(card?.action, "Retry") }
                if state == .accountChanged {
                    XCTAssertNil(card?.permissionNote)
                    XCTAssertFalse(card?.detail.contains("permission") ?? true)
                }
            }
        }
    }
    /// Beside an expired Claude Code sign-in the Terminal advice comes first, and the Claude app
    /// is named only while it can be connected.
    func testExpiredCodeNamesTheAppOnlyWhenConnectIsOffered() {
        func card(_ state: ClaudeAppConnection.State, gate: Bool = true) -> ClaudeAppCard? {
            DisplayFormatter.claudeAppCard(.init(state: state, gate: gate, appPresent: true, codeExpired: true))
        }
        let ready = card(.ready)
        XCTAssertEqual(ready?.title, "Claude Code sign-in expired")
        XCTAssertEqual(ready?.detail,
            "Run Claude Code in Terminal, or connect the Claude app to see that account’s quota.")
        XCTAssertEqual(ready?.action, "Connect Claude app")
        XCTAssertEqual(card(.permissionRequired)?.action, "Retry")
        for state in [ClaudeAppConnection.State.ready, .permissionRequired, .noEntry] {
            let offered = card(state)
            XCTAssertTrue(offered?.detail.hasPrefix("Run Claude Code in Terminal") == true)
            XCTAssertNotNil(offered?.permissionNote)
            let copy = [offered?.title, offered?.detail, offered?.permissionNote].compactMap { $0 }
                .joined(separator: " ").lowercased()
            for word in UserCopyRules.pollingWords { XCTAssertFalse(copy.contains(word.lowercased()), word) }
            XCTAssertNil(card(state, gate: false))
        }
        for state in [ClaudeAppConnection.State.unavailable, .signInRequired, .expired, .ambiguous, .unreadable] {
            XCTAssertNil(card(state), state.rawValue)
        }
        XCTAssertFalse(DisplayFormatter.codeExpiredLine.contains("Claude app"))
        for word in UserCopyRules.pollingWords {
            XCTAssertFalse(DisplayFormatter.codeExpiredLine.lowercased().contains(word.lowercased()), word)
        }
    }

    /// A launch with no saved reading has no verdict line, so the idle card says it.
    @MainActor
    func testIdleCardNamesTheExpiryWithNoSavedReading() {
        let vm = AppViewModel()
        vm.applyUnavailable(tool: .claude)
        vm.applyClaudeAppConnection(.init(state: .ready, gate: true, appPresent: true, codeExpired: true))
        XCTAssertEqual(vm.claudeState.phase, .idle)
        XCTAssertTrue(vm.detectedTools.contains(.claude))
        XCTAssertEqual(DisplayFormatter.claudeIdleDetail(vm.claudeAppConnection),
                       "Claude Code sign-in expired. Run Claude Code in Terminal.")
        XCTAssertEqual(vm.claudeAppCard?.action, "Connect Claude app")
        XCTAssertNil(DisplayFormatter.claudeIdleDetail(nil))
        XCTAssertNil(DisplayFormatter.claudeIdleDetail(.init(codeAbsent: true)))
        XCTAssertNil(DisplayFormatter.claudeIdleDetail(.init(usingApp: true, codeExpired: true)))
    }

    func testCLIUsersHaveNoAppSetupCardAndSourcesAreNamedOnlyWhenKnown() {
        let cli = ClaudeAppConnection(state: .unavailable, appPresent: true)
        XCTAssertNil(DisplayFormatter.claudeAppCard(cli))
        for (source, name) in [(QuotaSource.oauth, "Source: Claude Code"), (.claudeApp, "Source: Claude app")] {
            let snapshot = QuotaSnapshot(tool: .claude, primaryUsedPct: 12,
                primaryResetsAt: Date().addingTimeInterval(3600), secondaryUsedPct: nil,
                secondaryResetsAt: nil, rateLimitReached: false, source: source)
            let display = DisplayFormatter.claude(state: .healthy, snapshot: snapshot, forecast: nil)
            XCTAssertTrue(display.header?.sourceTag?.base.hasPrefix(name) == true)
        }
    }

    @MainActor
    func testRecheckAndConnectionActionsAreSeparateAndGateIsEnforced() {
        let vm = AppViewModel()
        var connections = 0, checks = 0
        vm.onConnectClaudeApp = { connections += 1 }
        vm.onRecheck = { _ in checks += 1 }
        vm.connectClaudeApp()
        XCTAssertEqual(connections, 0)
        vm.claudeAppConnection = .init(state: .ready, gate: true, appPresent: true, codeAbsent: true)
        vm.recheck(.claude)
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(connections, 0)
        vm.connectClaudeApp()
        XCTAssertEqual(connections, 1)
        vm.connectingClaudeApp = true
        vm.connectClaudeApp()
        XCTAssertEqual(connections, 1)
    }

    @MainActor
    func testSuccessfulConnectionLeavesSetupAndClearsPriorDelta() {
        let vm = AppViewModel()
        vm.openSetup(.claude)
        vm.deltaLines[.claude] = "old account"
        vm.resetClaudeAccountDisplay()
        XCTAssertNil(vm.transientSetupTool)
        XCTAssertNil(vm.deltaLines[.claude])
        XCTAssertEqual(vm.activeTab, .claude)
    }

    @MainActor
    func testStoppedSourceImmediatelyMarksRetainedQuotaHistorical() {
        let vm = AppViewModel()
        let now = Date()
        let snapshot = QuotaSnapshot(tool: .claude, primaryUsedPct: 12,
            primaryResetsAt: now.addingTimeInterval(3600), secondaryUsedPct: nil,
            secondaryResetsAt: nil, rateLimitReached: false, source: .claudeApp)
        let forecast = Forecast(tool: .claude, tier: .unknown, runwayMinutes: nil,
            burnRatePerMin: nil, isEstimate: false, pollCount: 0)
        vm.apply(tool: .claude, snapshot: snapshot, forecast: forecast, state: .healthy, now: now)
        vm.applyClaudeAppConnection(.init(state: .accountChanged, gate: true,
            appPresent: true, codeAbsent: true, usingApp: true))
        let source = vm.claudeState.header?.sourceTag?.base ?? ""
        XCTAssertTrue(source.contains("historical reading"))
        XCTAssertTrue(source.contains("as of"))
        XCTAssertEqual(vm.claudeState.dot, .grey)
    }

    func testAppExpiryExplanationNamesItsOwner() {
        let card = ExplanationRegistry.sourceTagCard(tool: .claude,
            tag: SourceTag(base: "Source: Claude app · exact"), freeze: .claudeAppExpired)
        XCTAssertTrue(card?.contains("waiting for the Claude app to renew it") == true)
        XCTAssertFalse(card?.contains("run Claude Code") == true)
    }

    func testExpiryGlossaryKeepsCodeCopyUnlessAppSourceIsInUse() {
        let sources: [QuotaSource?] = [nil, .oauth]
        for source in sources {
            let glossary = ExplanationRegistry.sourceTagGlossary(tool: .claude, source: source)
            XCTAssertTrue(glossary.hasSuffix("*sign-in expired* — run Claude Code in Terminal to renew it."))
            XCTAssertFalse(glossary.contains("Claude app"))
        }
        let app = ExplanationRegistry.sourceTagGlossary(tool: .claude, source: .claudeApp)
        XCTAssertTrue(app.hasSuffix("*sign-in expired* — waiting for the Claude app to renew it."))
        XCTAssertFalse(app.contains("run Claude Code"))
    }

    func testMissingAppSignInGuidanceNeverSendsUserToCodeOrOffersPermissionAction() {
        let signIn = ClaudeAppConnection(state: .signInRequired, appPresent: true, codeAbsent: true)
        let card = DisplayFormatter.claudeAppCard(signIn)
        XCTAssertEqual(card?.detail,
            "Kvotar cannot find a saved sign-in in the Claude app. Sign in to the Claude app, then re-check.")
        XCTAssertNil(card?.action)
        XCTAssertNil(card?.permissionNote)
        let unavailable = DisplayFormatter.claudeAppCard(.init(state: .unavailable,
            appPresent: true, codeAbsent: true))
        XCTAssertEqual(unavailable?.detail, "Kvotar cannot see the Claude app’s chat sign-in.")
    }

    func testHistoricalSourceAndChangedAccountFact() {
        let connection = ClaudeAppConnection(state: .accountChanged, gate: true, appPresent: true, codeAbsent: true, usingApp: true)
        XCTAssertEqual(DisplayFormatter.claudeAppSource(connection), "Source: Claude app · historical reading")
        let change = HistoryReport.AccountChange(at: Date(), kind: .accountRebound)
        XCTAssertEqual(DeltaLine.windowFactTokens([change], tool: .claude), ["Claude account changed"])
    }
}
