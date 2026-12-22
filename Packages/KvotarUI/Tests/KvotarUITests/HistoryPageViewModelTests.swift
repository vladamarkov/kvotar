import XCTest
import KvotarCore
@testable import KvotarUI

/// The History page's three pages in memory and the one worker that reads them
/// (docs/spec/history.md, "Opening and living", "The period"), with a loader the test answers by hand:
/// every read is counted and lands when the test says.
@MainActor
final class HistoryPageViewModelTests: XCTestCase {

    /// A loader whose reads wait until the test answers them. Like the coordinator's, it may
    /// first wait for an owner pass (`holding`), then calls `pick`, then reads.
    @MainActor
    final class Loader {
        private var reads: [CheckedContinuation<HistoryPage?, Never>] = []
        private var holds: [CheckedContinuation<Void, Never>] = []
        /// The periods `pick` chose, in order: one per read.
        private(set) var periods: [HistoryPeriod] = []
        /// Calls whose `pick` returned nil.
        private(set) var emptyPicks = 0
        private(set) var cancelled = 0
        /// The most calls running at one time, holding or reading. A cancelled call still runs
        /// until answered, as a real read runs to its next check.
        private(set) var mostAtOnce = 0
        private var running = 0
        /// New calls wait for `release` before they pick.
        var holding = false

        func load(_ pick: HistoryPageViewModel.Pick) async -> HistoryPage? {
            running += 1
            mostAtOnce = max(mostAtOnce, running)
            defer { running -= 1 }
            if holding { await withCheckedContinuation { holds.append($0) } }
            guard let period = pick() else {
                emptyPicks += 1
                return nil
            }
            periods.append(period)
            return await withTaskCancellationHandler {
                await withCheckedContinuation { reads.append($0) }
            } onCancel: {
                Task { @MainActor in self.cancelled += 1 }
            }
        }

        /// Ends the owner pass every waiting call holds for.
        func release() async {
            await HistoryPageViewModelTests.settle()
            holding = false
            let waiting = holds
            holds = []
            waiting.forEach { $0.resume() }
            await HistoryPageViewModelTests.settle()
        }

        /// Answers the oldest unanswered read.
        func answer(_ page: HistoryPage?) async {
            await HistoryPageViewModelTests.settle()
            guard !reads.isEmpty else { return XCTFail("no read to answer") }
            reads.removeFirst().resume(returning: page)
            await HistoryPageViewModelTests.settle()
        }

        var unanswered: Int { reads.count }
        var waitingToPick: Int { holds.count }
    }

    private var loader: Loader!
    private var model: HistoryPageViewModel!
    private var day = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        loader = Loader()
        model = HistoryPageViewModel(load: { [loader] pick in await loader!.load(pick) },
                                     today: { [unowned self] in self.day })
    }

    override func tearDown() async throws {
        XCTAssertLessThanOrEqual(loader.mostAtOnce, 1, "never two reads at once")
    }

    static func settle() async { for _ in 0..<30 { await Task.yield() } }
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

    /// Answers the oldest read with the page of the period it read.
    private func answerRead(account: Int = 0) async {
        await settle()
        guard loader.unanswered > 0 else { return XCTFail("no read to answer") }
        let period = loader.periods[loader.periods.count - loader.unanswered]
        await loader.answer(page(period, account: account))
    }

    /// Opened, and all three pages read.
    private func opened() async {
        model.open()
        for _ in 0..<3 { await answerRead() }
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(loader.unanswered, 0)
    }

    // MARK: Opening

    /// The open reads 30 days, then 7 days and 12 months behind it, and stops.
    func testAnOpenReadsThirtyThenSevenThenTwelve() async {
        model.open()
        await settle()
        XCTAssertTrue(model.isLoading)
        XCTAssertEqual(loader.periods, [.thirtyDays], "one read at a time")
        await answerRead()
        XCTAssertEqual(model.page?.period, .thirtyDays, "shown as soon as it lands")
        await answerRead()
        await answerRead()
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(model.page?.period, .thirtyDays, "the pages behind it never take the screen")
        XCTAssertEqual(Set(model.held.keys), Set(HistoryPeriod.allCases))
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(loader.unanswered, 0)
    }

    /// A focus while the open reads adds nothing; a focus later reads nothing while the pages are
    /// fresh.
    func testAFocusReadsNothingWhileThePagesAreFresh() async {
        model.open()
        model.focus()
        await answerRead()
        await answerRead()
        await answerRead()
        model.focus()
        await settle()
        XCTAssertEqual(loader.periods.count, 3)
        XCTAssertFalse(model.isLoading)
    }

    /// A chosen period always goes first: picked while 30 days reads, it is read next, ahead
    /// of 7 days.
    func testAChosenPeriodGoesFirst() async {
        model.open()
        await settle()
        model.select(.twelveMonths)
        await answerRead()
        XCTAssertNil(model.page, "30 days is held, not shown over 12 months")
        await answerRead()
        XCTAssertEqual(model.page?.period, .twelveMonths)
        await answerRead()
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths, .sevenDays])
        XCTAssertEqual(model.page?.period, .twelveMonths)
    }

    /// Every open starts on 30 days, and a closed window kept nothing.
    func testEveryOpenStartsOnThirtyDays() async {
        await opened()
        model.select(.twelveMonths)
        model.close()
        XCTAssertNil(model.page)
        model.open()
        XCTAssertEqual(model.target, .thirtyDays)
        await settle()
        XCTAssertEqual(loader.periods.last, .thirtyDays)
        XCTAssertEqual(loader.periods.count, 4)
        await answerRead()
        await answerRead()
        await answerRead()
    }

    // MARK: Switching

    /// A held page swaps in at once: no wait, no dimming, no read.
    func testAWarmSwitchHasNoWait() async {
        await opened()
        model.select(.twelveMonths)
        XCTAssertEqual(model.page?.period, .twelveMonths, "in the same turn")
        XCTAssertFalse(model.isDimmed)
        XCTAssertFalse(model.isLoading)
        model.select(.sevenDays)
        XCTAssertEqual(model.page?.period, .sevenDays)
        await settle()
        XCTAssertEqual(loader.periods.count, 3, "nothing read")
    }

    /// A page not held yet dims the page on screen, with the progress mark, until it lands.
    func testAPageNotHeldDimsTheShownPage() async {
        model.open()
        await answerRead()
        model.select(.twelveMonths)
        XCTAssertEqual(model.target, .twelveMonths, "the switch moves at once")
        XCTAssertEqual(model.page?.period, .thirtyDays)
        XCTAssertTrue(model.isDimmed)
        XCTAssertFalse(model.contentIsAccessible, "the 30-day figures are not read as 12 months'")
        XCTAssertEqual(model.progressLabel, HistoryDisplay.pageLoadingText)
        await answerRead()   // 7 days, already reading
        XCTAssertTrue(model.isDimmed)
        await answerRead()   // 12 months
        XCTAssertEqual(model.page?.period, .twelveMonths)
        XCTAssertFalse(model.isDimmed)
        XCTAssertTrue(model.contentIsAccessible)
        XCTAssertNil(model.progressLabel)
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .twelveMonths])
    }

    /// A period asked for that cannot be read sets the switch back to the page on screen.
    func testAPeriodThatCannotBeReadSetsTheSwitchBack() async {
        model.open()
        await answerRead()
        await answerRead()
        model.select(.twelveMonths)
        await loader.answer(nil)
        XCTAssertEqual(model.target, .thirtyDays, "the switch returns")
        XCTAssertFalse(model.isDimmed)
        XCTAssertTrue(model.contentIsAccessible)
        XCTAssertFalse(model.isLoading, "no retry loop")
        await settle()
        XCTAssertEqual(loader.periods.count, 3)
        model.select(.twelveMonths)
        await answerRead()
        XCTAssertEqual(loader.periods.count, 4, "asked for again: read again")
        XCTAssertEqual(model.page?.period, .twelveMonths)
    }

    /// A page behind that cannot be read neither spins nor moves the switch; the next one is
    /// read, and a focus tries it again.
    func testANilBackgroundResultDoesNotSpinOrSwitch() async {
        model.open()
        await answerRead()
        await loader.answer(nil)   // 7 days
        XCTAssertEqual(model.target, .thirtyDays)
        XCTAssertEqual(model.page?.period, .thirtyDays)
        await answerRead()         // 12 months
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .twelveMonths], "7 days is not read again by itself")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.held[.sevenDays])
        model.focus()
        await answerRead()
        XCTAssertEqual(loader.periods.last, .sevenDays)
        XCTAssertNotNil(model.held[.sevenDays])
    }

    // MARK: Stale pages

    /// New rows make all three pages stale; they stay on screen and are read again quietly, the
    /// one shown first.
    func testNewRowsReadAllThreeAgainShownFirst() async {
        await opened()
        model.select(.twelveMonths)
        let before = model.page
        model.recordsChanged()
        XCTAssertEqual(model.page, before, "the page stays")
        XCTAssertFalse(model.isDimmed, "quietly")
        XCTAssertEqual(model.stale, Set(HistoryPeriod.allCases))
        for _ in 0..<3 { await answerRead(account: 2) }
        XCTAssertEqual(Array(loader.periods.suffix(3)), [.twelveMonths, .thirtyDays, .sevenDays])
        XCTAssertEqual(model.page, page(.twelveMonths, account: 2))
        XCTAssertEqual(model.stale, [])
        XCTAssertEqual(model.held[.sevenDays], page(.sevenDays, account: 2))
    }

    /// Rows that change while a page reads leave that page stale: exactly one more read of it,
    /// however many changes came. Its refresh just had its turn, so the page tried longest ago
    /// goes between; then the page shown, then the last.
    func testAChangeDuringAReadOwesExactlyOneMore() async {
        await opened()
        model.recordsChanged()
        await settle()
        XCTAssertEqual(loader.periods.last, .thirtyDays)
        model.recordsChanged()
        model.recordsChanged()
        model.focus()
        for _ in 0..<4 { await answerRead() }
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.thirtyDays, .sevenDays, .thirtyDays, .twelveMonths])
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertFalse(model.isLoading)
    }

    /// Review case 2: owners assigned while the read waits for the owner pass are read by it;
    /// the read starts only when the pass clears, and nothing is read twice.
    func testAChangeWhileTheReadWaitsIsReadByIt() async {
        await opened()
        loader.holding = true
        model.recordsChanged()
        await settle()
        XCTAssertEqual(loader.waitingToPick, 1)
        model.recordsChanged()   // owners assigned during the pass
        model.recordsChanged()
        await loader.release()
        for _ in 0..<3 { await answerRead() }
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(loader.unanswered, 0)
        XCTAssertEqual(loader.emptyPicks, 0)
    }

    /// A choice made while the read waits for the owner pass: the period is picked when the pass
    /// clears, so what is wanted then is read first.
    func testThePeriodIsPickedWhenTheReadStarts() async {
        model.open()
        await settle()
        loader.holding = true
        await answerRead()
        XCTAssertEqual(loader.waitingToPick, 1, "7 days' read waits")
        model.select(.twelveMonths)
        await loader.release()
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths], "the year is read first, as asked")
        await answerRead()
        XCTAssertEqual(model.page?.period, .twelveMonths)
        await answerRead()
        XCTAssertEqual(loader.periods, [.thirtyDays, .twelveMonths, .sevenDays])
    }

    /// A new local day makes all three stale; a focus on the same day reads nothing.
    func testANewDayMakesThePagesStale() async {
        await opened()
        model.focus()
        await settle()
        XCTAssertEqual(loader.periods.count, 3)
        day = day.addingTimeInterval(86_400)
        model.focus()
        for _ in 0..<3 { await answerRead() }
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.thirtyDays, .sevenDays, .twelveMonths])
        day = day.addingTimeInterval(86_400)
        model.checkDay()   // a wake
        await settle()
        XCTAssertEqual(loader.periods.count, 7)
        for _ in 0..<3 { await answerRead() }
    }

    /// Review 4, finding 4: a refresh that gives nothing leaves what the page held, and it stays
    /// stale. It is not tried again by itself; a focus tries it, and then it is fresh.
    func testAFailedRefreshKeepsYesterdaysPageStale() async {
        await opened()
        day = day.addingTimeInterval(86_400)
        model.checkDay()
        await loader.answer(nil)    // 30 days, shown
        await answerRead()          // 7 days
        await answerRead()          // 12 months
        await settle()
        XCTAssertEqual(model.page, page(.thirtyDays), "yesterday's page stays on screen")
        XCTAssertEqual(model.stale, [.thirtyDays], "and is still owed a read")
        XCTAssertEqual(loader.periods.count, 6, "no spin")
        XCTAssertFalse(model.isLoading)
        model.focus()
        await answerRead(account: 1)
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(6)), [.thirtyDays])
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
        XCTAssertEqual(model.stale, [])
    }

    /// Review 4, finding 4: rows that change while a read fails are not lost: that page is read
    /// once more for them.
    func testAChangeDuringAFailedReadIsReadAfterIt() async {
        await opened()
        model.recordsChanged()
        await settle()
        model.recordsChanged()      // during 30 days' read
        await loader.answer(nil)
        await answerRead()          // 7 days: the refresh of the page shown just had its turn
        await answerRead()          // 30 days again
        await answerRead()          // 12 months
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.thirtyDays, .sevenDays, .thirtyDays, .twelveMonths])
        XCTAssertEqual(model.stale, [])
        XCTAssertEqual(loader.unanswered, 0)
    }

    /// Review 5, finding 3: a window opened just before midnight. The first read is stamped with
    /// the day it was picked on, so it is stale when it lands; the page on screen shows
    /// yesterday's dates, and its refresh goes before the two pages behind it.
    func testAReadAcrossMidnightIsStale() async {
        model.open()
        await settle()
        day = day.addingTimeInterval(86_400)
        await answerRead()          // 30 days, picked yesterday
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .thirtyDays], "the page shown is corrected first")
        await answerRead()          // 30 days, picked today
        await answerRead()          // 7 days
        await answerRead()          // 12 months
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(model.stale, [])
    }

    /// Review 4, known gaps: a day check while some pages still hold yesterday does not make a
    /// page already read today stale again.
    func testADayCheckLeavesAPageReadTodayAlone() async {
        await opened()
        day = day.addingTimeInterval(86_400)
        model.checkDay()            // midnight
        await answerRead()          // 30 days, read today
        model.checkDay()            // a wake, 7 and 12 still hold yesterday
        model.focus()
        await answerRead()
        await answerRead()
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.thirtyDays, .sevenDays, .twelveMonths])
        XCTAssertEqual(loader.unanswered, 0)
    }

    /// Review 4, known gaps: changes that keep coming, each released before the last read is
    /// done, do not keep the page asked for read again and again: the other two take their turn.
    func testAStormOfChangesStarvesNoPage() async {
        await opened()
        model.select(.twelveMonths)
        for _ in 0..<6 {
            model.recordsChanged()
            await answerRead()
        }
        await settle()
        XCTAssertEqual(Array(loader.periods.dropFirst(3).prefix(6)),
                       [.twelveMonths, .thirtyDays, .twelveMonths, .sevenDays, .twelveMonths, .thirtyDays])
        while loader.unanswered > 0 { await answerRead() }
    }

    /// Review 5, finding 2: the year asked for fails on every read, and a change is released
    /// during each. Each release lets it be tried again, but never twice in a row while the
    /// other two are owed a read: across several releases both are read.
    func testAPageThatKeepsFailingStarvesNoOther() async {
        await opened()
        model.select(.twelveMonths)
        model.recordsChanged()
        for _ in 0..<8 {
            await settle()
            let reading = loader.periods.last
            model.recordsChanged()
            if reading == .twelveMonths { await loader.answer(nil) } else { await answerRead() }
        }
        await settle()
        let after = Array(loader.periods.dropFirst(3).prefix(8))
        XCTAssertEqual(after, [.twelveMonths, .thirtyDays, .twelveMonths, .sevenDays,
                               .twelveMonths, .thirtyDays, .twelveMonths, .sevenDays])
        while loader.unanswered > 0 { await loader.answer(nil) }
    }

    /// Review 5, finding 2: a zone change at noon moves local midnight an hour earlier. The year
    /// asked for is read on the new day while a change is released during every read; the day is
    /// compared for equality, so the year's new day does not sort before the others' and both
    /// other pages are read.
    func testAZoneChangeStarvesNoPage() async {
        await opened()
        model.select(.twelveMonths)
        day = day.addingTimeInterval(-3_600)
        model.checkDay()
        for _ in 0..<6 {
            await settle()
            model.recordsChanged()
            await answerRead()
        }
        await settle()
        let after = Array(loader.periods.dropFirst(3).prefix(6))
        XCTAssertTrue(after.contains(.thirtyDays) && after.contains(.sevenDays), "\(after)")
        XCTAssertEqual(after, [.twelveMonths, .thirtyDays, .twelveMonths, .sevenDays, .twelveMonths, .thirtyDays])
        while loader.unanswered > 0 { await answerRead() }
    }

    /// Review 4, finding 3: a change counted before a read is picked is in that read. Released
    /// afterwards, it asks for nothing more; a change after the pick owes exactly one read.
    func testAChangeCountedBeforeThePickIsUsedUpByIt() async {
        model.open()
        await settle()
        model.noteRecordsChanged()  // after 30 days was picked
        await answerRead()          // 30 days
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays], "7 days picked after the change")
        model.releaseChanges()      // the burst's time is up
        await answerRead()          // 7 days
        await answerRead()          // 30 days, shown, owed for the change after its pick
        await answerRead()          // 12 months, not held yet
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays, .sevenDays, .thirtyDays, .twelveMonths])
        XCTAssertEqual(loader.periods.filter { $0 == .thirtyDays }.count, 2, "one follow-up, for the change after its pick")
        XCTAssertEqual(loader.periods.filter { $0 == .sevenDays }.count, 1, "picked after the change: used it up")
        XCTAssertEqual(loader.periods.filter { $0 == .twelveMonths }.count, 1)
        XCTAssertEqual(model.stale, [])
        XCTAssertEqual(loader.unanswered, 0)
    }

    func testAClosedWindowReadsNothing() async {
        await opened()
        model.close()
        model.recordsChanged()
        model.checkDay()
        model.focus()
        model.accountChanged()
        await settle()
        XCTAssertEqual(loader.periods.count, 3)
        XCTAssertNil(model.page)
        XCTAssertTrue(model.held.isEmpty)
    }

    // MARK: Account changes and closing

    /// An account change empties the screen and all three pages at once; the period stays; a
    /// read from before it never comes back.
    func testAnAccountChangeEmptiesAllThree() async {
        await opened()
        model.select(.sevenDays)
        model.recordsChanged()
        await settle()
        model.accountChanged()
        XCTAssertNil(model.page, "the previous account's page leaves at once")
        XCTAssertTrue(model.held.isEmpty, "and so do the pages behind it")
        XCTAssertEqual(model.target, .sevenDays, "the period stays")
        await settle()
        XCTAssertEqual(loader.cancelled, 1, "the running read is cancelled")
        await loader.answer(page(.sevenDays, account: 0))
        XCTAssertNil(model.page, "a result read before the change never comes back")
        await answerRead(account: 1)
        XCTAssertEqual(model.page, page(.sevenDays, account: 1))
        await answerRead(account: 1)
        await answerRead(account: 1)
        XCTAssertEqual(Array(loader.periods.suffix(3)), [.sevenDays, .thirtyDays, .twelveMonths])
        XCTAssertEqual(model.held[.twelveMonths], page(.twelveMonths, account: 1))
    }

    /// Review case 1: the account changes while the year reads, then 7 days is picked while the
    /// cancelled read finishes. The next read is 7 days, for the new account, once the cancelled
    /// one has ended: never the obsolete year first, never two at once.
    func testASwitchWhileACancelledYearFinishes() async {
        model.open()
        await answerRead()
        await answerRead()
        await settle()
        XCTAssertEqual(loader.periods.last, .twelveMonths)
        model.accountChanged()
        model.select(.sevenDays)
        await settle()
        XCTAssertEqual(loader.periods.count, 3, "nothing new until the cancelled read ends")
        await loader.answer(page(.twelveMonths, account: 0))
        XCTAssertNil(model.held[.twelveMonths])
        XCTAssertEqual(loader.periods.last, .sevenDays)
        await answerRead(account: 1)
        XCTAssertEqual(model.page, page(.sevenDays, account: 1))
        await answerRead(account: 1)
        await answerRead(account: 1)
        XCTAssertEqual(Array(loader.periods.dropFirst(3)), [.sevenDays, .thirtyDays, .twelveMonths])
    }

    /// Closed mid-read and opened again: the next read waits for the cancelled one, and reads
    /// 30 days.
    func testAQuickReopenWaitsForTheCancelledRead() async {
        model.open()
        await settle()
        model.close()
        model.open()
        await settle()
        XCTAssertEqual(loader.periods, [.thirtyDays])
        await loader.answer(page(.thirtyDays, account: 0))
        XCTAssertNil(model.page, "the dropped read's result is not shown")
        await answerRead(account: 1)
        XCTAssertEqual(model.page, page(.thirtyDays, account: 1))
        await answerRead()
        await answerRead()
    }
}
