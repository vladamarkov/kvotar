import XCTest

/// The test clock moves time only once the timers a step is meant to wake have reached their
/// sleep. A timer that reached it after time moved would take its deadline from the moved clock
/// and never wake: the hover tests then saw no card, on a busy main actor only.
@MainActor
final class ManualClockTests: XCTestCase {

    /// A timer that needs more turns of the main actor than the clock's own yields before it
    /// sleeps still wakes, because the clock waits for it.
    func testALateTimerStillWakes() async {
        let clock = ManualClock()
        var fired = false
        let timer = Task { @MainActor in
            for _ in 0..<200 { await Task.yield() }
            try? await clock.sleep(for: .milliseconds(20))
            if !Task.isCancelled { fired = true }
        }
        defer { timer.cancel() }
        await clock.advance(60, waking: 1)
        XCTAssertTrue(fired, "the timer reached its sleep late and was never woken")
    }

    /// Waiting for a timer that never arms is bounded, and fails loudly.
    func testATimerThatNeverArmsFailsLoudly() async {
        let clock = ManualClock()
        clock.armWait = .milliseconds(50)
        XCTExpectFailure("no timer was armed")
        await clock.advance(60, waking: 1)
    }
}
