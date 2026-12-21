import XCTest
import KvotarCore
@testable import CodexAdapter

/// The limit readings on Codex's token lines (docs/spec/stops-and-plan-check.md, "What is imported
/// from Codex"). Every line is synthetic.
final class CodexPastLimitsTests: XCTestCase {

    private let user = "user-synthetic-0001"
    private let workspace = "00000000-0000-4000-8000-0000000000a1"

    private let base = 1_782_900_000

    private func stamp(_ seconds: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(base) + seconds))
    }

    private func window(_ pct: Any?, minutes: Any? = 300, resets: Any? = nil) -> String {
        var fields: [String] = []
        if let pct { fields.append(#""used_percent":\#(pct)"#) }
        if let minutes { fields.append(#""window_minutes":\#(minutes)"#) }
        fields.append(#""resets_at":\#(resets ?? (base + 3_600))"#)
        return "{" + fields.joined(separator: ",") + "}"
    }

    /// A token line at `seconds` after the base time.
    private func line(at seconds: Double = 0, envelope: String = "event_msg",
                      payloadType: String = "token_count", id: String? = #""codex""#,
                      name: String = "null", plan: String = #""synthplan""#,
                      primary: String? = nil, secondary: String? = nil,
                      timestamp: String? = nil) -> String {
        var limits: [String] = []
        if let id { limits.append(#""limit_id":\#(id)"#) }
        limits.append(#""limit_name":\#(name)"#)
        limits.append(#""primary":\#(primary ?? window(12.5))"#)
        limits.append(#""secondary":\#(secondary ?? window(40, minutes: 10_080, resets: base + 400_000))"#)
        limits.append(#""plan_type":\#(plan)"#)
        let time = timestamp ?? #""\#(stamp(seconds))""#
        return #"{"timestamp":\#(time),"type":"\#(envelope)","payload":{"type":"\#(payloadType)","info":null,"rate_limits":{\#(limits.joined(separator: ","))}}}"#
    }

    private func header(at seconds: Double = -60, owner: Bool = true, fork: String? = nil,
                        timestamp: String? = nil) -> CodexPastLimits.Header? {
        var payload = [#""originator":"codex_cli_rs""#]
        if owner {
            payload.append(#""creator_user_id":"\#(user)","creator_account_id":"\#(workspace)""#)
        }
        if let fork { payload.append(fork) }
        let time = timestamp ?? #""\#(stamp(seconds))""#
        return CodexPastLimits.header(Data(#"{"timestamp":\#(time),"type":"session_meta","payload":{\#(payload.joined(separator: ","))}}"#.utf8))
    }

    private func read(_ lines: [String], header: CodexPastLimits.Header? = nil)
        -> (readings: [PastLimitReading], counts: CodexPastLimits.Counts) {
        var counts = CodexPastLimits.Counts()
        let readings = CodexPastLimits.readings(
            in: Data((lines.joined(separator: "\n") + "\n").utf8), header: header, counts: &counts)
        return (readings, counts)
    }

    // MARK: What is read

    func testReadsBothWindowsAndPlan() {
        let (readings, _) = read([line()])
        XCTAssertEqual(readings, [
            PastLimitReading(tool: .codex, source: .codexLog, account: nil, readAt: base,
                             slot: .primary, usedPct: 12.5, resetsAt: base + 3_600,
                             windowSeconds: 18_000, planType: "synthplan"),
            PastLimitReading(tool: .codex, source: .codexLog, account: nil, readAt: base,
                             slot: .secondary, usedPct: 40, resetsAt: base + 400_000,
                             windowSeconds: 604_800, planType: "synthplan"),
        ])
    }

    func testAModelLimitOfTheSameWidthStaysApart() {
        let (readings, _) = read([
            line(),
            line(id: #""model_synthetic""#, name: #""Synthetic Model 1""#,
                 primary: window(70), secondary: "null"),
        ])
        XCTAssertEqual(readings.count, 3)
        let model = readings.filter { $0.limitKey == "model_synthetic" }
        XCTAssertEqual(model.count, 1)
        XCTAssertEqual(model.first?.limitName, "Synthetic Model 1")
        XCTAssertEqual(model.first?.windowSeconds, 18_000)
        XCTAssertEqual(readings.filter { $0.limitKey == PastLimitReading.accountLimit }.count, 2)
    }

    func testOnlyCodexIsTheAccountsLimit() {
        for id in [nil, "null"] {
            let (readings, counts) = read([line(id: id)])
            XCTAssertTrue(readings.isEmpty, id ?? "missing")
            XCTAssertEqual(counts.limitsWithoutId, 1, id ?? "missing")
            XCTAssertEqual(counts.limitsWithBadId, 0, id ?? "missing")
        }
        for id in ["42", #""""#, #""has space""#, #""codex/x""#,
                   #""\#(String(repeating: "a", count: 65))""#] {
            let (readings, counts) = read([line(id: id)])
            XCTAssertTrue(readings.isEmpty, id)
            XCTAssertEqual(counts.limitsWithBadId, 1, id)
            XCTAssertEqual(counts.limitsWithoutId, 0, id)
        }
        let (other, _) = read([line(id: #""Codex""#)])
        XCTAssertEqual(Set(other.map(\.limitKey)), ["Codex"], "only exactly `codex` is the account's")
    }

    func testAMissingPercentIsNoReading() {
        let (missing, _) = read([line(primary: window(nil), secondary: window("null"))])
        XCTAssertTrue(missing.isEmpty)
        let (negative, _) = read([line(primary: window(-1), secondary: window(#""40""#))])
        XCTAssertTrue(negative.isEmpty)
        let (noWindows, _) = read([line(primary: "null", secondary: "null")])
        XCTAssertTrue(noWindows.isEmpty, "a line with only a plan stores nothing")
        let (oneWindow, _) = read([line(secondary: "null")])
        XCTAssertEqual(oneWindow.map(\.slot), [.primary])
    }

    func testKeepsAPercentAboveOneHundred() {
        let (readings, _) = read([line(primary: window(105), secondary: window(1_001)),
                                  line(at: 60, primary: window("1e30"), secondary: "null")])
        XCTAssertEqual(readings.map(\.usedPct), [105, 1_001, 1e30])
    }

    func testWidthAndResetOutOfRangeAreUnknown() {
        let (readings, _) = read([
            line(primary: window(10, minutes: 0.5), secondary: window(10, minutes: 527_041)),
            line(at: 60, primary: window(10, minutes: "1e300", resets: 1_000),
                 secondary: window(10, minutes: 1, resets: "1e300")),
            line(at: 120, primary: window(10, resets: #""soon""#), secondary: "null"),
        ])
        XCTAssertEqual(readings.map(\.windowSeconds), [nil, nil, nil, 60, 18_000])
        XCTAssertEqual(readings.map(\.resetsAt), [base + 3_600, base + 3_600, nil, nil, nil])
    }

    func testBothEnvelopesCount() {
        let (readings, _) = read([
            line(envelope: "event_msg"),
            line(at: 60, envelope: "response_item"),
            line(at: 120, envelope: "turn_context"),
            line(at: 180, payloadType: "agent_message"),
        ])
        XCTAssertEqual(Set(readings.map(\.readAt)), [base, base + 60])
    }

    func testAFileWithNoHeaderStillCounts() {
        let (readings, _) = read([line()], header: nil)
        XCTAssertEqual(readings.count, 2)
        XCTAssertNil(CodexPastLimits.header(Data(line().utf8)), "a token line is no header")
    }

    func testTheHeaderGivesTheOwner() {
        XCTAssertEqual(header()?.account,
                       .identified(tool: .codex, userId: user, workspaceId: workspace))
        XCTAssertNil(header(owner: false)?.account)
        XCTAssertEqual(header(owner: false)?.fork, CodexPastLimits.Header.Fork.none)
    }

    func testALineWithNoTimeIsSkipped() {
        let (readings, counts) = read([line(timestamp: "null"), line(timestamp: #""yesterday""#)])
        XCTAssertTrue(readings.isEmpty)
        XCTAssertEqual(counts.linesWithoutTime, 2)
    }

    func testOneBadLineLosesOneLine() {
        let (readings, _) = read(["{not json \"rate_limits\"", line(),
                                  String(line(at: 60).dropLast(3))])
        XCTAssertEqual(readings.count, 2)
    }

    func testPlaceholderUsesTheLinesOwnTime() {
        // 0 % used, and reset − width equal to the line's own time: a window not started.
        let placeholder = window(0, minutes: 300, resets: base + 18_000)
        let (readings, _) = read([line(primary: placeholder, secondary: "null")])
        XCTAssertEqual(readings.count, 1)
        XCTAssertNil(readings[0].resetsAt)
        XCTAssertEqual(readings[0].windowSeconds, 18_000)
        XCTAssertEqual(readings[0].usedPct, 0)
        // The same line an hour later is a started window at 0 %.
        let (later, _) = read([line(at: 3_600, primary: placeholder, secondary: "null")])
        XCTAssertEqual(later.first?.resetsAt, base + 18_000)
    }

    // MARK: Text

    func testABadPlanBecomesNothing() {
        for plan in [#""""#, #""pl an""#, #""plan\u0000""#, #""\#(String(repeating: "p", count: 65))""#, "7"] {
            let (readings, counts) = read([line(plan: plan)])
            XCTAssertEqual(readings.count, 2, plan)
            XCTAssertNil(readings.first?.planType, plan)
            XCTAssertEqual(counts.textDropped, plan == "7" ? 0 : 1, plan)
        }
        let (kept, _) = read([line(plan: #""team.v2_x-1""#)])
        XCTAssertEqual(kept.first?.planType, "team.v2_x-1")
    }

    func testABadNameBecomesNothing() {
        for name in [#""""#, #""name\nline""#, #""naïve""#, #""\#(String(repeating: "n", count: 65))""#] {
            let (readings, counts) = read([line(id: #""model_x""#, name: name)])
            XCTAssertEqual(readings.count, 2, name)
            XCTAssertNil(readings.first?.limitName, name)
            XCTAssertEqual(counts.textDropped, 1, name)
        }
        let (kept, _) = read([line(id: #""model_x""#, name: #""Model X 2.5""#)])
        XCTAssertEqual(kept.first?.limitName, "Model X 2.5")
    }

    /// A provider that drops the id is told apart from one that sends a bad one: one mixed file,
    /// two counts.
    func testABadIdIsCountedApart() {
        let (readings, counts) = read([line(id: nil), line(id: "null"), line(id: #""model x""#),
                                       line(id: "7"), line(id: #""codex""#)])
        XCTAssertEqual(Set(readings.map(\.limitKey)), [PastLimitReading.accountLimit])
        XCTAssertEqual(counts.limitsWithoutId, 2)
        XCTAssertEqual(counts.limitsWithBadId, 2)
        XCTAssertEqual(counts.textDropped, 0)
    }

    // MARK: Forks

    func testAForkedCopyIsOneReading() {
        let parent = read([line()], header: header()).readings
        // The fork's file: the parent's line copied in under the fork's time, then the fork's own.
        let forkHeader = header(at: 600, fork: #""forked_from_id":"01900000-0000-7000-8000-0000000000f0""#)
        let fork = read([line(at: 600.003), line(at: 640)], header: forkHeader)
        XCTAssertEqual(parent.count, 2)
        XCTAssertEqual(fork.readings.map(\.readAt), [base + 640, base + 640])
        XCTAssertEqual(fork.counts.linesInherited, 1)
    }

    func testEarlierCopiedTimesAreInherited() {
        let forkHeader = header(at: 600, fork: #""forked_from_id":"f""#)
        let (readings, counts) = read([line(at: 10), line(at: 599), line(at: 602), line(at: 602.5)],
                                      header: forkHeader)
        XCTAssertEqual(counts.linesInherited, 3)
        XCTAssertEqual(Set(readings.map(\.readAt)), [base + 602])
    }

    func testAHeaderWithOnlyAMarker() {
        let only = CodexPastLimits.header(Data(#"{"timestamp":"\#(stamp(600))","type":"session_meta","payload":{"parent_thread_id":"p"}}"#.utf8))
        XCTAssertNotNil(only)
        XCTAssertNil(only?.account)
        let (readings, counts) = read([line(at: 600.5), line(at: 700)], header: only)
        XCTAssertEqual(counts.linesInherited, 1)
        XCTAssertEqual(Set(readings.map(\.readAt)), [base + 700])
    }

    func testAForkWithNoTimeIsSkipped() {
        let noTime = header(fork: #""forked_from_id":"f""#, timestamp: #""later""#)
        XCTAssertEqual(noTime?.fork, .noUsableTime)
        XCTAssertTrue(noTime?.skipsFile == true)
        XCTAssertTrue(read([line(at: 900)], header: noTime).readings.isEmpty)
        // With no marker, a header with no time is no fork.
        let plain = header(timestamp: "null")
        XCTAssertEqual(plain?.fork, CodexPastLimits.Header.Fork.none)
        XCTAssertEqual(read([line(at: 900)], header: plain).readings.count, 2)
    }

    func testAHelpersOwnTurnCounts() {
        // A helper carries a parent id but inherits nothing: its first turn is 16 s out.
        let helper = header(at: 0, fork: #""parent_thread_id":"p""#)
        let (readings, counts) = read([line(at: 16)], header: helper)
        XCTAssertEqual(counts.linesInherited, 0)
        XCTAssertEqual(readings.count, 2)
    }

    func testAMarkerOfAnotherShapeIsAMarker() {
        let odd = header(at: 600, fork: #""forked_from_id":{"id":"f"}"#)
        if case .at = odd?.fork {} else { XCTFail("a marker of any value but null counts") }
        let null = header(at: 600, fork: #""forked_from_id":null"#)
        XCTAssertEqual(null?.fork, CodexPastLimits.Header.Fork.none)
    }
}
