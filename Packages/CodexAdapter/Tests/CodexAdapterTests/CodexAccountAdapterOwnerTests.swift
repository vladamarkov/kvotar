import XCTest
import SQLite3
import KvotarCore
@testable import CodexAdapter

/// Whose reading is it (decision record 0006): the proof rule, the restart rules and the web
/// path's own ids. Every id is a made-up string from `SyntheticAccount`.
final class CodexAccountAdapterOwnerTests: XCTestCase {

    private static let isolatedMetadataReader = CodexSQLiteMetadataReader(
        statePath: URL(fileURLWithPath: "/nonexistent/state_5.sqlite"),
        goalsPath: URL(fileURLWithPath: "/nonexistent/goals_1.sqlite"))

    private func personal() throws -> CodexRPCReply {
        try rpcReply("account_read_personal", "ratelimits_personal")
    }

    private func business() throws -> CodexRPCReply {
        try rpcReply("account_read_business", "ratelimits_business")
    }

    private func failingWham() -> ScriptedWham {
        ScriptedWham([.failure(AccountAdapterError.httpStatus(500))])
    }

    private func adapter(_ rpc: CodexRPCPolling, _ wham: CodexWhamClient, _ auth: ScriptedCodexAuth,
                         budget: Duration = .seconds(18)) -> CodexAccountAdapter {
        CodexAccountAdapter(rpc: rpc, wham: wham, auth: auth,
                            metadataReader: Self.isolatedMetadataReader, overallBudget: budget)
    }

    private func assertOwnerNotEstablished(
        _ adapter: CodexAccountAdapter, file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected ownerNotEstablished", file: file, line: line)
        } catch AccountAdapterError.ownerNotEstablished {
            let health = await adapter.health
            XCTAssertEqual(health, .unknown, file: file, line: line)
        } catch {
            XCTFail("expected ownerNotEstablished, got \(error)", file: file, line: line)
        }
    }

    // MARK: The proof rule

    func testChildReadingAcceptedWhenBothCallsAgree() async throws {
        let rpc = ScriptedCodexRPC(try personal())
        let wham = failingWham()
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
        XCTAssertEqual(snap.source, .appServerRPC)
        XCTAssertEqual(snap.planType, "prolite")
        XCTAssertEqual(snap.primaryUsedPct, 9)
        XCTAssertEqual(rpc.restartCount, 0)
        XCTAssertEqual(wham.fetchCount, 0, "no extra web call proves the owner")
    }

    /// Restart rule 2: the child still answers for the account it started with. It is restarted,
    /// and nothing of its reading is kept.
    func testChildWorkspaceDifferentFromFileRestartsAndStoresNothing() async throws {
        let rpc = ScriptedCodexRPC(try personal(), afterRestart: [try business()])
        let wham = failingWham()
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(rpc.restartCount, 1)
        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)
        XCTAssertEqual(snap.planType, "team")
        XCTAssertEqual(snap.primaryUsedPct, 0, "the old child's 9% is not carried over")
        XCTAssertEqual(snap.primaryWindowSeconds, 18_000)
        XCTAssertEqual(wham.fetchCount, 0)
    }

    /// Restart rule 3: one call answered for one workspace and the other for another.
    func testCallsNamingTwoWorkspacesAreNotAccepted() async throws {
        let mixed: CodexRPCReply = (try personal().account, try business().rateLimits)
        let rpc = ScriptedCodexRPC(mixed)
        let wham = ScriptedWham([.success(try whamReply("wham_personal"))])
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

        await assertOwnerNotEstablished(adapter)

        XCTAssertEqual(rpc.restartCount, 1, "restarted once, asked once more")
        XCTAssertEqual(rpc.pollCount, 2)
        XCTAssertEqual(wham.fetchCount, 0, "a conflict does not use the web path")
    }

    /// The sign-in file names one account while the child, also after a restart, answers for
    /// another. Neither is believed.
    func testStaleFileForOneAccountWhileAnotherIsActive() async throws {
        let rpc = ScriptedCodexRPC(try business())
        let wham = ScriptedWham([.success(try whamReply("wham_personal"))])
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(wham.fetchCount, 0)
    }

    // MARK: The sign-in file as a hint

    /// Rule 1, and that a file change alone is not a switch.
    func testFileChangeRestartsChildOnce() async throws {
        let rpc = ScriptedCodexRPC(try personal())
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let adapter = adapter(rpc, failingWham(), auth)

        _ = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(rpc.restartCount, 0)

        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal, revision: "r2"))
        _ = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(rpc.restartCount, 1)

        _ = try await adapter.fetchQuotaSnapshot()
        _ = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(rpc.restartCount, 1, "once per fingerprint")
    }

    func testTokenRotationOnSameAccountKeepsKey() async throws {
        let rpc = ScriptedCodexRPC(try personal())
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let adapter = adapter(rpc, failingWham(), auth)

        let before = try await adapter.fetchQuotaSnapshot()
        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal, revision: "rotated"))
        let after = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(before.accountKey, after.accountKey)
        XCTAssertEqual(after.email, "name@example.com")
        XCTAssertEqual(after.planType, "prolite")
        XCTAssertEqual(rpc.restartCount, 1, "rotation costs one child restart and nothing else")
    }

    /// Rule 4: the file changed while the two calls ran.
    func testFileChangedDuringPollDropsTheResult() async throws {
        let rpc = ScriptedCodexRPC(try personal(), afterRestart: [try business()])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        rpc.duringPoll = { number in
            if number == 1 {
                auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
            }
        }
        let wham = ScriptedWham([.success(try whamReply("wham_business"))])
        let adapter = adapter(rpc, wham, auth)

        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(wham.fetchCount, 0, "a dropped result does not use the web path")

        // The next poll starts with rule 1 and reads the new account.
        let snap = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(rpc.restartCount, 1)
        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)
    }

    /// Rule 4 when the child's call fails: the file changed meanwhile, so the web path, which
    /// would start from the new sign-in, is not taken in this poll.
    func testFileChangedWhileTheCallFailsMakesNoWebCall() async throws {
        let rpc = ScriptedCodexRPC([.failure(CodexRPCClient.ClientError.unavailable)])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        rpc.duringPoll = { _ in
            auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        }
        let wham = ScriptedWham([.success(try whamReply("wham_business"))])
        let adapter = adapter(rpc, wham, auth)

        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(wham.fetchCount, 0, "no web call in the poll the file changed under")
    }

    // MARK: No file, a bad file, missing ids

    func testNoSignInFileWithWorkingChildIsUnidentified() async throws {
        let rpc = ScriptedCodexRPC(try personal())
        let adapter = adapter(rpc, failingWham(), ScriptedCodexAuth(.absent))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(snap.accountKey, .unidentified)
        XCTAssertEqual(snap.primaryUsedPct, 9)
        XCTAssertEqual(rpc.restartCount, 0)
    }

    /// A file that is there and cannot be used is a failed poll, never the
    /// "account not identified" mode.
    func testMalformedOrUnreadableFileIsNotUnidentified() async throws {
        for status in [CodexSignInFile.Status.malformed, .unreadable] {
            let file = CodexSignInFile(
                status: status,
                fingerprint: status == .unreadable ? .unreadable : .contents(Data("bad".utf8)))
            let wham = ScriptedWham([.success(try whamReply("wham_personal"))])
            let adapter = adapter(ScriptedCodexRPC(try personal()), wham, ScriptedCodexAuth(file))

            await assertOwnerNotEstablished(adapter)
            XCTAssertEqual(wham.fetchCount, 0)
        }
    }

    /// Replies without ids are not accepted from the child. The web reply names its own owner.
    func testMissingIdsAreNotAccepted() async throws {
        let noUser = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: "\"userId\"", with: "\"userIdGone\"")
        }
        let noLimitsWorkspace = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: "\"accountId\"", with: "\"accountIdGone\"")
        }
        for reply in [noUser, noLimitsWorkspace] {
            let rpc = ScriptedCodexRPC(reply)
            let wham = ScriptedWham([.success(
                try whamReply("wham_personal", sent: SyntheticAccount.personal))])
            let adapter = adapter(rpc, wham, ScriptedCodexAuth(
                ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

            let snap = try await adapter.fetchQuotaSnapshot()

            XCTAssertEqual(snap.source, .wham)
            XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
            XCTAssertEqual(rpc.restartCount, 0)
        }

        // And when the web reply has none either, the poll fails.
        let wham = ScriptedWham([.success(try whamReply("wham_personal") {
            $0.replacingOccurrences(of: "\"user_id\"", with: "\"user_id_gone\"")
        })])
        let adapter = adapter(ScriptedCodexRPC(noUser), wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))
        await assertOwnerNotEstablished(adapter)
    }

    /// `workspaceRouting` is experimental upstream. Its absence is not a conflict and restarts
    /// nothing.
    func testMissingWorkspaceRoutingIsNotAConflict() async throws {
        let reply = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: "\"workspaceRouting\"", with: "\"workspaceRoutingGone\"")
        }
        let rpc = ScriptedCodexRPC(reply)
        let wham = ScriptedWham([.success(
            try whamReply("wham_personal", sent: SyntheticAccount.personal))])
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(snap.source, .wham)
        XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
        XCTAssertEqual(rpc.restartCount, 0)
    }

    // MARK: The web path

    func testWebReplyGivesKeyAndMustMatchSentWorkspace() async throws {
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let rpc = ScriptedCodexRPC([.failure(CodexRPCClient.ClientError.unavailable)])

        let matching = adapter(rpc, ScriptedWham([.success(
            try whamReply("wham_business", sent: SyntheticAccount.business))]), auth)
        let snap = try await matching.fetchQuotaSnapshot()
        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)
        XCTAssertEqual(snap.planType, "team")

        // Asked for Business, answered for the personal workspace.
        let other = adapter(rpc, ScriptedWham([.success(
            try whamReply("wham_personal", sent: SyntheticAccount.business))]), auth)
        await assertOwnerNotEstablished(other)
    }

    /// The supplement is a second request. When it answers for another account, the poll keeps
    /// the app-server's reading and takes nothing from it.
    func testSupplementFromAnotherAccountIsDiscarded() async throws {
        // A Business-shaped reading that asks for the supplement: null window, no monthly limit.
        let reply = try rpcReply("account_read_business", "ratelimits_null_window_enterprise") {
            $0.replacingOccurrences(of: "\"team\"", with: "\"business\"")
                .replacingOccurrences(of: "\"rateLimitsByLimitId\"", with: """
                    "accountId": "\(SyntheticAccount.business)", "rateLimitsByLimitId"
                    """)
        }
        let foreign = try whamReply("wham_monthly_limit_enterprise")  // ids of another account
        let wham = ScriptedWham([.success(foreign)])
        let adapter = adapter(ScriptedCodexRPC(reply), wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(wham.fetchCount, 1, "the supplement was asked for")
        XCTAssertNil(snap.monthlyLimit)
        XCTAssertEqual(snap.source, .appServerRPC)
        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)
    }

    /// The key is set once per poll and kept through everything that rebuilds the reading: the
    /// monthly supplement, the goals signal, and the store's write and read-back.
    func testAccountKeySurvivesSupplementGoalSignalAndRestore() async throws {
        let reply = try rpcReply("account_read_business", "ratelimits_null_window_enterprise") {
            $0.replacingOccurrences(of: "\"team\"", with: "\"business\"")
                .replacingOccurrences(of: "\"rateLimitsByLimitId\"", with: """
                    "accountId": "\(SyntheticAccount.business)", "rateLimitsByLimitId"
                    """)
        }
        let own = try whamReply("wham_monthly_limit_enterprise", sent: SyntheticAccount.business) {
            $0.replacingOccurrences(of: "user-fixture", with: SyntheticAccount.user)
                .replacingOccurrences(of: "acct-fixture", with: SyntheticAccount.business)
        }
        let fixture = try goalsFixture([("t1", (SyntheticAccount.user, SyntheticAccount.business))])
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let adapter = CodexAccountAdapter(
            rpc: ScriptedCodexRPC(reply), wham: ScriptedWham([.success(own)]),
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.business)),
            metadataReader: fixture.reader)

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertNotNil(snap.monthlyLimit, "the supplement was merged in")
        XCTAssertEqual(snap.rateLimitReached, true, "the goals signal was applied")
        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)

        let store = try SQLiteStore(
            path: fixture.directory.appendingPathComponent("kvotar.sqlite").path)
        try await store.writePoll(snapshot: snap, now: Date())
        let restored = try await store.readLatestPollSnapshot(
            tool: .codex, account: SyntheticAccount.businessKey)
        XCTAssertEqual(restored?.snapshot.accountKey, SyntheticAccount.businessKey)
    }

    /// An old request that fails after the sign-in changed belongs to the previous sign-in. It
    /// must not mark the current account signed out.
    func testLateFailureFromPreviousSignInDoesNotTouchLiveAccount() async throws {
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let wham = ScriptedWham([.failure(AccountAdapterError.reauthRequired)])
        wham.duringFetch = { _ in
            auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        }
        let adapter = adapter(
            ScriptedCodexRPC([.failure(CodexRPCClient.ClientError.unavailable)]), wham, auth)

        await assertOwnerNotEstablished(adapter)
        let health = await adapter.health
        XCTAssertNotEqual(health, .reauthRequired)

        // The same failure with an unchanged file is the account's own, as before.
        wham.duringFetch = nil
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected reauthRequired")
        } catch AccountAdapterError.reauthRequired {
        } catch { XCTFail("unexpected \(error)") }
    }

    /// The Business-shaped reading that asks for the monthly supplement.
    private func supplementAskingReply() throws -> CodexRPCReply {
        try rpcReply("account_read_business", "ratelimits_null_window_enterprise") {
            $0.replacingOccurrences(of: "\"team\"", with: "\"business\"")
                .replacingOccurrences(of: "\"rateLimitsByLimitId\"", with: """
                    "accountId": "\(SyntheticAccount.business)", "rateLimitsByLimitId"
                    """)
        }
    }

    /// The sign-in changes while the supplement is in flight. Whether that call then succeeds
    /// or fails, the reading taken before the change is not published.
    func testSignInChangeDuringSupplementFailsThePoll() async throws {
        let outcomes: [Result<CodexWhamResult, Error>] = [
            .success(try whamReply("wham_business", sent: SyntheticAccount.business)),
            .failure(AccountAdapterError.httpStatus(500)),
        ]
        for outcome in outcomes {
            let auth = ScriptedCodexAuth(
                ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
            let wham = ScriptedWham([outcome])
            wham.duringFetch = { _ in
                auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
            }
            let adapter = adapter(ScriptedCodexRPC(try supplementAskingReply()), wham, auth)

            await assertOwnerNotEstablished(adapter)
            XCTAssertEqual(wham.fetchCount, 1)
        }
    }

    /// With the sign-in unchanged, a supplement that is unavailable leaves the reading standing.
    func testUnavailableSupplementUnderUnchangedSignInKeepsReading() async throws {
        let wham = ScriptedWham([.failure(AccountAdapterError.httpStatus(500))])
        let adapter = adapter(ScriptedCodexRPC(try supplementAskingReply()), wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))

        let snap = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(snap.accountKey, SyntheticAccount.businessKey)
        XCTAssertEqual(snap.source, .appServerRPC)
    }

    // MARK: A conflict comes before a missing id

    /// Two workspace ids that disagree are a conflict also when another id is missing. It is
    /// never answered from the web path.
    func testConflictWithAMissingIdIsStillAConflict() async throws {
        let noUser = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: "\"userId\"", with: "\"userIdGone\"")
        }
        let wham = ScriptedWham([.success(try whamReply("wham_business"))])
        let rpc = ScriptedCodexRPC(noUser, afterRestart: [noUser])
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))

        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(rpc.restartCount, 1)
        XCTAssertEqual(wham.fetchCount, 0)
    }

    /// The restart after a conflict fails, or the call after it does: still no web path.
    func testFailedRestartAfterConflictDoesNotUseWebPath() async throws {
        let wham = ScriptedWham([.success(try whamReply("wham_business")),
                                 .success(try whamReply("wham_business"))])
        let failingRestart = ScriptedCodexRPC(try personal())
        failingRestart.restartError = CodexRPCClient.ClientError.unavailable
        let first = adapter(failingRestart, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))
        await assertOwnerNotEstablished(first)

        let failingCall = ScriptedCodexRPC(
            [.success(try personal())],
            afterRestart: [[.failure(CodexRPCClient.ClientError.unavailable)]])
        let second = adapter(failingCall, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))
        await assertOwnerNotEstablished(second)

        XCTAssertEqual(wham.fetchCount, 0)
    }

    /// A blank id is a missing id on both transports.
    func testBlankIdsAreNotAnOwner() async throws {
        let blankUser = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: SyntheticAccount.user, with: "")
        }
        let blankWeb = try whamReply("wham_personal", sent: SyntheticAccount.personal) {
            $0.replacingOccurrences(of: SyntheticAccount.user, with: "")
        }
        let wham = ScriptedWham([.success(blankWeb)])
        let adapter = adapter(ScriptedCodexRPC(blankUser), wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))

        await assertOwnerNotEstablished(adapter)
        XCTAssertEqual(wham.fetchCount, 1, "the blank child id sent the poll to the web path")
    }

    // MARK: Nothing borrowed at a switch

    func testIdentityAndRawAnchorClearedAtSwitch() async throws {
        // The business reply carries no email and no plan: nothing may be filled in from the
        // personal account that was read just before.
        let bare = try rpcReply("account_read_business", "ratelimits_business") {
            $0.replacingOccurrences(of: "\"email\"", with: "\"emailGone\"")
                .replacingOccurrences(of: "\"planType\"", with: "\"planTypeGone\"")
        }
        let rpc = ScriptedCodexRPC(try personal(), afterRestart: [bare])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let adapter = adapter(rpc, failingWham(), auth)

        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(first.email, "name@example.com")
        XCTAssertEqual(first.planType, "prolite")

        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let second = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(second.accountKey, SyntheticAccount.businessKey)
        XCTAssertNil(second.email)
        XCTAssertNil(second.planType)
    }

    /// The previous account's raw reset anchor is not what the new account's first reading is
    /// compared with. A's reading leaves an anchor one week out; B's first reading is a fresh
    /// five-hour window. Compared with A's anchor it would read as a real, standing deadline;
    /// on its own it is a window that has not started.
    func testRawAnchorOfPreviousAccountIsNotCompared() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let idleWeek = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: "\"usedPercent\": 9", with: "\"usedPercent\": 0")
                .replacingOccurrences(of: "1900000000", with: "\(now + 604_800)")
        }
        let freshFiveHours = try rpcReply("account_read_business", "ratelimits_business") {
            $0.replacingOccurrences(of: "1899500000", with: "\(now + 18_000)")
        }
        let rpc = ScriptedCodexRPC(idleWeek, afterRestart: [freshFiveHours])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let adapter = adapter(rpc, failingWham(), auth)

        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertTrue(first.primaryWindowIsUnanchored, "A's reading leaves a raw anchor behind")

        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let second = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(second.accountKey, SyntheticAccount.businessKey)
        XCTAssertTrue(second.primaryWindowIsUnanchored,
                      "judged with no predecessor, not against A's anchor")
    }

    /// The same for the weekly's own raw anchor. A's reading leaves a not-started weekly behind;
    /// B's first weekly opened 20 s before its poll. Compared with A's pair the 20 s drift would
    /// keep B's reset; judged with no predecessor it is dropped, which is the proof A's pair was
    /// cleared.
    func testSecondaryRawAnchorOfPreviousAccountIsNotCompared() async throws {
        let now = Int(Date().timeIntervalSince1970)
        let idleWeek = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(
                of: "\"secondary\": null",
                with: "\"secondary\": {\"usedPercent\": 0, \"windowDurationMins\": 10080, "
                    + "\"resetsAt\": \(now + 604_800)}")
        }
        let startedWeek = try rpcReply("account_read_business", "ratelimits_business") {
            $0.replacingOccurrences(of: "1899500000", with: "\(now + 10_000)")
                .replacingOccurrences(of: "1900000000", with: "\(now + 604_800 - 20)")
        }
        let rpc = ScriptedCodexRPC(idleWeek, afterRestart: [startedWeek])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let adapter = adapter(rpc, failingWham(), auth)

        let first = try await adapter.fetchQuotaSnapshot()
        XCTAssertTrue(first.secondaryWindowIsUnanchored, "A's reading leaves a raw weekly anchor")

        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let second = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(second.accountKey, SyntheticAccount.businessKey)
        XCTAssertTrue(second.secondaryWindowIsUnanchored,
                      "judged with no predecessor, not against A's weekly anchor")
        XCTAssertNotNil(second.primaryResetsAt, "B's live primary is untouched")
    }

    /// A sign-out and a sign-in on one adapter: the poll in between fails, and the poll after
    /// the new sign-in is answered by a fresh child, not left on the web path.
    func testSignOutThenSignInReturnsToTheChild() async throws {
        let gone: Result<CodexRPCReply, Error> = .failure(AccountAdapterError.setupRequired)
        let rpc = ScriptedCodexRPC([.success(try personal())],
                                   afterRestart: [[gone], [.success(try business())]])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let wham = failingWham()
        let adapter = adapter(rpc, wham, auth)

        let before = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(before.accountKey, SyntheticAccount.personalKey)

        auth.set(.absent)
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("a signed-out poll gives no reading")
        } catch {}

        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let after = try await adapter.fetchQuotaSnapshot()

        XCTAssertEqual(after.accountKey, SyntheticAccount.businessKey)
        XCTAssertEqual(after.source, .appServerRPC)
        XCTAssertEqual(rpc.restartCount, 2, "one fresh child per change of the file")
    }

    /// A child that answers and names no owner sends the poll to the web call for proof. When
    /// that call says "sign in again" under an unchanged sign-in, the owner is not established:
    /// the working child contradicts "signed out". A wait the endpoint asks for is passed on.
    func testWebFailureAfterAnOwnerlessChildIsAnUnprovenPoll() async throws {
        let ownerless = try rpcReply("account_read_personal", "ratelimits_personal") {
            $0.replacingOccurrences(of: SyntheticAccount.user, with: "\\n")
        }
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))

        let rejected = adapter(ScriptedCodexRPC(ownerless),
                               ScriptedWham([.failure(AccountAdapterError.reauthRequired)]), auth)
        await assertOwnerNotEstablished(rejected)
        let health = await rejected.health
        XCTAssertNotEqual(health, .reauthRequired)

        let waiting = adapter(ScriptedCodexRPC(ownerless), ScriptedWham([.failure(
            AccountAdapterError.rateLimited(retryAfter: 120, details: nil))]), auth)
        do {
            _ = try await waiting.fetchQuotaSnapshot()
            XCTFail("expected the endpoint's wait")
        } catch AccountAdapterError.rateLimited(let retryAfter, _) {
            XCTAssertEqual(retryAfter, 120)
        }
    }

    /// The destination shares the source's workspace (another user) or its reset time. It is
    /// still another account and its reading stands on its own.
    func testSameWorkspaceOrSameResetDoesNotShareNumbers() async throws {
        let colleague = try rpcReply("account_read_business", "ratelimits_business") {
            $0.replacingOccurrences(of: SyntheticAccount.user, with: SyntheticAccount.otherUser)
                .replacingOccurrences(of: "\"usedPercent\": 0", with: "\"usedPercent\": 40")
        }
        let rpc = ScriptedCodexRPC(try business(), afterRestart: [colleague])
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let adapter = adapter(rpc, failingWham(), auth)

        let first = try await adapter.fetchQuotaSnapshot()
        // Same workspace id in the file: only the bytes differ, as after another login.
        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.business, revision: "other"))
        let second = try await adapter.fetchQuotaSnapshot()

        XCTAssertNotEqual(first.accountKey, second.accountKey)
        XCTAssertEqual(second.accountKey, AccountKey.identified(
            tool: .codex, userId: SyntheticAccount.otherUser, workspaceId: SyntheticAccount.business))
        XCTAssertEqual(first.primaryUsedPct, 0)
        XCTAssertEqual(second.primaryUsedPct, 40)
        XCTAssertEqual(first.primaryResetsAt, second.primaryResetsAt, "same reset, two accounts")
    }

    // MARK: Limits on the restart

    /// The one retry runs inside the poll's own deadline: a restart that takes too long ends the
    /// poll, it does not extend it.
    func testRetryRunsOnlyInsideTheSharedDeadline() async throws {
        let rpc = ScriptedCodexRPC(try personal(), afterRestart: [try business()])
        rpc.duringPoll = { number in
            if number == 2 { try? await Task.sleep(for: .seconds(5)) }
        }
        let wham = ScriptedWham([.success(try whamReply("wham_business"))])
        let adapter = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)),
                              budget: .milliseconds(300))

        let started = Date()
        do {
            _ = try await adapter.fetchQuotaSnapshot()
            XCTFail("expected the budget to end the poll")
        } catch is CodexAccountAdapter.OverallBudgetExceeded {
        } catch { XCTFail("unexpected \(error)") }

        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(rpc.restartCount, 1)
        XCTAssertEqual(wham.fetchCount, 0)
    }

    func testPersistentMismatchStopsRestarting() async throws {
        let rpc = ScriptedCodexRPC(try personal())  // answers for personal whatever happens
        let auth = ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.business))
        let adapter = adapter(rpc, failingWham(), auth)

        for _ in 0..<5 { await assertOwnerNotEstablished(adapter) }
        XCTAssertEqual(rpc.restartCount, CodexAccountAdapter.maxMismatchPolls,
                       "three polls restart it, later ones only fail")

        // A changed file is a new reason to restart.
        auth.set(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal))
        let snap = try await adapter.fetchQuotaSnapshot()
        XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
        XCTAssertEqual(rpc.restartCount, CodexAccountAdapter.maxMismatchPolls + 1)
    }

    func testOwnerConflictAndCancelledPollDoNotUseWebPath() async throws {
        // A conflict: covered with its own assertions above; here only the web call count.
        let conflictWham = ScriptedWham([.success(try whamReply("wham_business"))])
        let conflict = adapter(ScriptedCodexRPC(try personal()), conflictWham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.business)))
        await assertOwnerNotEstablished(conflict)
        XCTAssertEqual(conflictWham.fetchCount, 0)

        // A cancelled poll.
        let rpc = ScriptedCodexRPC(try personal())
        rpc.duringPoll = { _ in try? await Task.sleep(for: .seconds(5)) }
        let wham = ScriptedWham([.success(try whamReply("wham_personal"))])
        let cancelled = adapter(rpc, wham, ScriptedCodexAuth(
            ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)))
        let task = Task { try await cancelled.fetchQuotaSnapshot() }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        } catch { XCTFail("unexpected \(error)") }
        XCTAssertEqual(wham.fetchCount, 0)
    }

    // MARK: The goals signal belongs to an account

    /// A goals database and session files in a temporary folder. Each `(thread, owner)` gets a
    /// `usage_limited` row and a session file tagged with that owner's made-up ids; a nil owner
    /// gets a file with no tag.
    private func goalsFixture(
        _ rows: [(thread: String, owner: (user: String, workspace: String)?)]
    ) throws -> (reader: CodexSQLiteMetadataReader, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-goal-owner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var stateSQL = "CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT);"
        var goalsSQL = "CREATE TABLE thread_goals (thread_id TEXT PRIMARY KEY, status TEXT);"
        for row in rows {
            let file = directory.appendingPathComponent("rollout-\(row.thread).jsonl")
            let tag = row.owner.map {
                #","creator_user_id":"\#($0.user)","creator_account_id":"\#($0.workspace)""#
            } ?? ""
            let meta = #"{"type":"session_meta","payload":{"originator":"codex_cli_rs"\#(tag)}}"#
            try Data((meta + "\n").utf8).write(to: file)
            stateSQL += "INSERT INTO threads VALUES ('\(row.thread)', '\(file.path)');"
            goalsSQL += "INSERT INTO thread_goals VALUES ('\(row.thread)', 'usage_limited');"
        }
        let statePath = directory.appendingPathComponent("state_5.sqlite")
        let goalsPath = directory.appendingPathComponent("goals_1.sqlite")
        for (path, sql) in [(statePath, stateSQL), (goalsPath, goalsSQL)] {
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(path.path, &db), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            sqlite3_close(db)
        }
        return (CodexSQLiteMetadataReader(statePath: statePath, goalsPath: goalsPath), directory)
    }

    private func personalAdapter(_ reader: CodexSQLiteMetadataReader) throws -> CodexAccountAdapter {
        CodexAccountAdapter(
            rpc: ScriptedCodexRPC(try personal()), wham: failingWham(),
            auth: ScriptedCodexAuth(ScriptedCodexAuth.present(workspace: SyntheticAccount.personal)),
            metadataReader: reader)
    }

    /// Another account's usage-limited goal, or one whose file has no tag, says nothing about
    /// the live account.
    func testGoalSignalFromAnotherAccountIgnored() async throws {
        let fixture = try goalsFixture([
            ("t1", (SyntheticAccount.user, SyntheticAccount.business)),
            ("t2", (SyntheticAccount.otherUser, SyntheticAccount.personal)),
            ("t3", nil),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snap = try await personalAdapter(fixture.reader).fetchQuotaSnapshot()

        XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
        XCTAssertNotEqual(snap.rateLimitReached, true)
    }

    /// Every row is resolved, not only the first: the live account's goal is found behind
    /// another account's.
    func testSecondGoalRowOfLiveAccountIsFoundAfterAnotherAccounts() async throws {
        let fixture = try goalsFixture([
            ("t1", (SyntheticAccount.user, SyntheticAccount.business)),
            ("t2", (SyntheticAccount.user, SyntheticAccount.personal)),
        ])
        defer { try? FileManager.default.removeItem(at: fixture.directory) }

        let snap = try await personalAdapter(fixture.reader).fetchQuotaSnapshot()

        XCTAssertEqual(snap.rateLimitReached, true)
        XCTAssertEqual(snap.accountKey, SyntheticAccount.personalKey)
    }
}
