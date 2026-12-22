import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's load rules (docs/spec/history-v2.md, "The page", "The period"), with a
/// loader the test answers by hand: every load is counted and lands when the test says.
@MainActor
final class HistoryPageViewModelTests: XCTestCase {

    /// A loader whose calls wait until the test answers them.
    @MainActor
    final class Loader {
        struct Call {
            let period: HistoryPeriod
            let continuation: CheckedContinuation<HistoryPage?, Never>
        }
        private(set) var calls: [Call] = []
        private(set) var periods: [HistoryPeriod] = []
        private(set) var cancelled = 0
        /// The most calls unanswered at one time: a cancelled call still runs until answered, as
        /// a real read runs to its next check.
        private(set) var mostAtOnce = 0
        private var answered = 0

        func load(_ period: HistoryPeriod) async -> HistoryPage? {
            periods.append(period)
            return await withTaskCancellationHandler {
                await withCheckedContinuation {
                    calls.append(Call(period: period, continuation: $0))
                    mostAtOnce = max(mostAtOnce, unanswered)
                }
            } onCancel: {
                Task { @MainActor in self.cancelled += 1 }
            }
        }

        /// Answers the oldest unanswered call.
        func answer(_ page: HistoryPage?) async {
            await settle()
            let call = calls[answered]
            answered += 1
            call.continuation.resume(returning: page)
            await settle()
        }

        var unanswered: Int { calls.count - answered }
    }

    private var loader: Loader!
    private var model: HistoryPageViewModel!

    override func setUp() async throws {
        loader = Loader()
        model = HistoryPageViewModel(load: { [loader] in await loader!.load($0) })
    }

    private static func settle() async { for _ in 0..<20 { await Task.yield() } }
    private func settle() async { await Self.settle() }

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// A page of `period`; `account` changes its dates, so two accounts' pages differ.
    private func page(_ period: HistoryPeriod, account: Int = 0) -> HistoryPage {
        HistoryDisplay.page(limits: [:], work: [:], period: period,
                            now: Date(timeIntervalSince1970: 1_800_000_000 + Double(account) * 86_400 * 40),
                            calendar: Self.utc, pricesCheckedOn: nil)
    }

    private func open() async {
        model.prepareForOpen()
        model.reload()
        await settle()
    }

    private func opened(on period: HistoryPeriod = .thirtyDays) async {
        await open()
        await loader.answer(page(.thirtyDays))
        if period != .thirtyDays {
            model.select(period)
            await loader.answer(page(period))
        }
    }

    // MARK: Opening and focus

    func testAnOpenIsOneLoadAndAFocusDuringItIsAbsorbed() async {
        await open()
        model.reload()   // the window becomes key while the open's load runs
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays], "open + becoming key = one load")
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(model.page?.period, .thirtyDays)
        XCTAssertEqual(loader.periods, [.thirtyDays], "no load follows")
        XCTAssertEqual(loader.unanswered, 0)
        model.reload()   // a focus later
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .thirtyDays], "a later focus is one more")
    }

    func testEveryOpenStartsOnThirtyDaysAndAFocusKeepsThePeriod() async {
        await opened(on: .twelveMonths)
        XCTAssertEqual(model.target, .twelveMonths)
        model.reload()   // focus
        await loader.answer(page(.twelveMonths))
        XCTAssertEqual(model.target, .twelveMonths, "a focus keeps the period")
        XCTAssertEqual(loader.periods.last, .twelveMonths)

        model.prepareForOpen()
        XCTAssertEqual(model.target, .thirtyDays, "an open resets the switch")
        XCTAssertTrue(model.isDimmed, "12 months stays on screen, dimmed, until 30 days lands")
        model.reload()
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(model.page?.period, .thirtyDays)
        XCTAssertFalse(model.isDimmed)
    }

    /// Opened again while another period is read: that result is dropped and 30 days is read.
    func testReopeningMidReadEndsOnThirtyDays() async {
        await opened()
        model.select(.twelveMonths)
        await settle()
        model.prepareForOpen()
        model.reload()
        await loader.answer(page(.twelveMonths))
        XCTAssertEqual(model.page?.period, .thirtyDays, "the 12-month result is dropped")
        XCTAssertEqual(loader.unanswered, 1, "30 days is read again")
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(model.page?.period, .thirtyDays)
        XCTAssertEqual(loader.unanswered, 0)
    }

    // MARK: Never blank

    func testALoadNeverBlanksThePage() async {
        await opened()
        let before = model.page
        model.reloadAfterChange()
        await settle()
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(model.page, before, "the old page stays while the new one loads")
        XCTAssertFalse(model.isDimmed, "same period: not dimmed")
        await loader.answer(nil)
        XCTAssertEqual(model.page, before, "a load that returns nothing keeps the page")
    }

    // MARK: The switch

    func testTheSwitchMovesAtOnceAndThePageFollows() async {
        await opened()
        model.select(.sevenDays)
        XCTAssertEqual(model.target, .sevenDays, "the switch moves at once")
        XCTAssertEqual(model.page?.period, .thirtyDays, "the old page stays")
        XCTAssertTrue(model.isDimmed, "and is dimmed")
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(model.page?.period, .sevenDays)
        XCTAssertFalse(model.isDimmed)
    }

    func testSelectingThePeriodShownDoesNothing() async {
        await opened()
        model.select(.thirtyDays)
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays])
    }

    /// 30 → 7 → 30 quickly: ends on 30, the 7-day result dropped, no load more than the 7-day.
    func testAQuickThereAndBackEndsOnThePeriodAsked() async {
        await opened()
        model.select(.sevenDays)
        model.select(.thirtyDays)
        XCTAssertFalse(model.isDimmed, "back on the page shown")
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(model.page?.period, .thirtyDays, "the 7-day result is dropped")
        XCTAssertEqual(model.target, .thirtyDays)
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays], "at most one extra load")
        XCTAssertEqual(loader.unanswered, 0)
    }

    /// A switch while another period loads: the running result is dropped and the period asked
    /// for is read next.
    func testASwitchDuringALoadReadsThePeriodAskedNext() async {
        await opened()
        model.select(.sevenDays)
        model.select(.twelveMonths)
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(model.page?.period, .thirtyDays, "7 days is no longer asked for")
        await loader.answer(page(.twelveMonths))
        XCTAssertEqual(model.page?.period, .twelveMonths)
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .twelveMonths])
    }

    func testAPeriodThatCannotBeReadSetsTheSwitchBack() async {
        await opened()
        model.select(.twelveMonths)
        await loader.answer(nil)
        XCTAssertEqual(model.target, .thirtyDays, "the switch returns")
        XCTAssertFalse(model.isDimmed)
        XCTAssertEqual(model.page?.period, .thirtyDays)
    }

    // MARK: Data changes

    func testDataChangesDuringALoadQueueExactlyOneMore() async {
        await opened()
        model.reload()
        await settle()
        model.reloadAfterChange()
        model.reloadAfterChange()
        model.reload()
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(loader.unanswered, 1, "one follow-up")
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(loader.periods.count, 3)
        XCTAssertEqual(loader.unanswered, 0)
    }

    // MARK: Account changes

    func testAnAccountChangeEmptiesThePageAndDropsTheRunningResult() async {
        await opened()
        model.reloadAfterChange()
        await settle()
        model.accountChanged(reload: true)
        XCTAssertNil(model.page, "the previous account's page leaves at once")
        XCTAssertEqual(loader.cancelled, 0)
        await settle()
        XCTAssertEqual(loader.cancelled, 1, "the running read is cancelled")
        await loader.answer(page(.thirtyDays, account: 0))
        XCTAssertNil(model.page, "a result read before the change never comes back")
        XCTAssertEqual(loader.unanswered, 1, "an open window loads again")
        await loader.answer(page(.thirtyDays, account: 1))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
    }

    func testAnAccountChangeKeepsThePeriodOfAnOpenWindow() async {
        await opened(on: .sevenDays)
        model.accountChanged(reload: true)
        await settle()
        XCTAssertEqual(loader.periods.last, .sevenDays)
        XCTAssertEqual(model.target, .sevenDays)
    }

    /// A closed window never loads: its account change empties the page, drops the running and
    /// the queued load, and the next open loads.
    func testAClosedWindowsAccountChangeLoadsNothingUntilTheNextOpen() async {
        await opened()
        model.reloadAfterChange()
        model.reloadAfterChange()   // a queued reload
        await settle()
        model.accountChanged(reload: false)
        XCTAssertNil(model.page)
        await loader.answer(page(.thirtyDays, account: 0))
        XCTAssertNil(model.page, "no old result reappears")
        XCTAssertEqual(loader.unanswered, 0, "nothing is loaded while closed")
        await open()
        XCTAssertEqual(loader.unanswered, 1, "the next open loads")
        await loader.answer(page(.thirtyDays, account: 1))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
    }

    /// A pass starts during a refresh and its owners are assigned while the replacement load
    /// still waits for the refresh to end: the replacement reads after the owners, so nothing
    /// more is owed. The read from before the pass never shows.
    func testOwnersAssignedWhileTheReplacementWaitsOweNothing() async {
        await opened()
        model.reloadAfterChange()
        await settle()
        model.accountChanged(reload: true)          // the pass's hold starts
        model.reloadAfterChange()                   // the owners are assigned when it ends
        await settle()
        XCTAssertEqual(loader.unanswered, 1, "the replacement waits for the cancelled read")
        await loader.answer(page(.thirtyDays, account: 0))
        XCTAssertNil(model.page, "the read from before the pass never shows")
        await loader.answer(page(.thirtyDays, account: 1))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
        XCTAssertEqual(loader.periods.count, 3, "no load more")
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(loader.mostAtOnce, 1)
    }

    /// The rows change after the replacement started reading: one more load, after it. Its page
    /// shows meanwhile, then the later one.
    func testAChangeAfterTheReplacementStartedReadingOwesOneLoad() async {
        await opened()
        model.reloadAfterChange()
        await settle()
        model.accountChanged(reload: true)
        await loader.answer(page(.thirtyDays, account: 0))
        XCTAssertNil(model.page)
        XCTAssertEqual(loader.unanswered, 1, "the replacement reads")
        model.reloadAfterChange()
        await loader.answer(page(.thirtyDays, account: 1))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1), "the replacement's page shows meanwhile")
        await loader.answer(page(.thirtyDays, account: 2))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 2))
        XCTAssertEqual(loader.periods.count, 4)
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(loader.mostAtOnce, 1)
    }

    // MARK: Closing (round 3)

    /// Closed with work queued and no account change: the running read is dropped, the queued
    /// period never starts, and the next open is exactly one `30 days` load.
    func testClosingDropsQueuedWorkAndTheNextOpenLoadsThirtyDaysOnce() async {
        await opened()
        model.select(.sevenDays)
        model.select(.twelveMonths)
        await settle()
        model.close()
        await settle()
        XCTAssertEqual(loader.cancelled, 1, "the running read is cancelled")
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays], "nothing more starts while closed")
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(model.page?.period, .thirtyDays)
        await open()
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .thirtyDays], "one 30-day load")
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertFalse(model.isLoading)
    }

    /// Closed during a year's read and opened again before that read returns: the new `30 days`
    /// load starts only once the year's read has ended, whose page never shows. One load at a
    /// time throughout.
    func testAQuickReopenWaitsForTheCancelledRead() async {
        await opened()
        model.select(.twelveMonths)
        await settle()
        model.close()
        await open()
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths], "nothing new while the year still reads")
        XCTAssertEqual(model.target, .thirtyDays)
        await loader.answer(page(.twelveMonths))
        XCTAssertEqual(model.page?.period, .thirtyDays, "the year's page never shows")
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths, .thirtyDays], "then exactly one 30-day load")
        await loader.answer(page(.thirtyDays, account: 1))
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(loader.mostAtOnce, 1)
    }

    /// The same with an account change in an open window: the new account's load waits for the
    /// cancelled read, and the old account's page never comes back.
    func testAnAccountChangeWaitsForTheCancelledRead() async {
        await opened()
        model.select(.twelveMonths)
        await settle()
        model.accountChanged(reload: true)
        await settle()
        XCTAssertNil(model.page)
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths])
        await loader.answer(page(.twelveMonths, account: 0))
        XCTAssertNil(model.page, "the old account's year never shows")
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths, .twelveMonths], "one load of the period asked for")
        await loader.answer(page(.twelveMonths, account: 1))
        XCTAssertEqual(model.page, page(.twelveMonths, account: 1))
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(loader.mostAtOnce, 1)
    }

    // MARK: A choice taken back is not a refresh (round 3)

    /// A focus refresh of 30 days runs; 7 days, then back to 30: the refresh answers it, and
    /// nothing reads again.
    func testAChoiceTakenBackDuringARefreshReadsNothingMore() async {
        await opened()
        model.reload()
        await settle()
        model.select(.sevenDays)
        model.select(.thirtyDays)
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(loader.periods, [.thirtyDays, .thirtyDays])
        XCTAssertEqual(loader.unanswered, 0, "no trailing read")
        XCTAssertFalse(model.isDimmed)
    }

    /// From idle: 30 → 7 → 12 months → 30. Only 7 days was ever started; it is dropped, and
    /// nothing reads after it.
    func testThereAndBackThroughTwoPeriodsReadsOnlyWhatWasStarted() async {
        await opened()
        model.select(.sevenDays)
        model.select(.twelveMonths)
        model.select(.thirtyDays)
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays])
        XCTAssertEqual(loader.unanswered, 0, "no trailing read")
        XCTAssertEqual(model.page?.period, .thirtyDays)
    }

    /// The same, with the rows changed meanwhile: exactly one refresh of the period asked for.
    func testThereAndBackWithChangedRowsRefreshesOnce() async {
        await opened()
        model.select(.sevenDays)
        model.reloadAfterChange()
        model.select(.twelveMonths)
        model.select(.thirtyDays)
        await loader.answer(page(.sevenDays))
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .thirtyDays])
        await loader.answer(page(.thirtyDays))
        XCTAssertEqual(loader.unanswered, 0)
    }

    // MARK: What VoiceOver reads (round 3)

    /// While the page on screen is another period's, its content is hidden from accessibility
    /// and the progress mark speaks the loading words; restored when the page lands or the
    /// period cannot be read.
    func testADimmedPageIsHiddenFromAccessibility() async {
        await opened()
        XCTAssertTrue(model.contentIsAccessible)
        XCTAssertNil(model.progressLabel)
        model.select(.twelveMonths)
        XCTAssertFalse(model.contentIsAccessible, "the 30-day figures are not read as 12 months'")
        XCTAssertEqual(model.progressLabel, HistoryDisplay.pageLoadingText)
        await loader.answer(page(.twelveMonths))
        XCTAssertTrue(model.contentIsAccessible)
        XCTAssertNil(model.progressLabel)
        model.select(.sevenDays)
        XCTAssertFalse(model.contentIsAccessible)
        await loader.answer(nil)
        XCTAssertTrue(model.contentIsAccessible, "restored when the period cannot be read")
        XCTAssertNil(model.progressLabel)
    }
}
