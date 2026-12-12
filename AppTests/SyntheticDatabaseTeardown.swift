import XCTest
@testable import KvotarCore

/// The end of one coordinator test's synthetic database. A database file that is removed while a
/// connection still has it open makes SQLite print "vnode unlinked while in use" into the test
/// log, and such a line can land inside a "Test Case ... passed" line that scripts/test.sh counts.
/// So the order is: stop the coordinator's loops, let a table rebuild that is still running end,
/// close every connection of the pool, and only then remove the folder.
@MainActor
enum SyntheticDatabaseTeardown {
    static func finish(coordinator: PollCoordinator?, store: SQLiteStore?, directory: URL?) async {
        if let coordinator {
            coordinator.stop()
            // A rebuild writes the forecast tables after the poll that started it has returned.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline,
                  Tool.allCases.contains(where: coordinator.isShadowRebuildInFlightForTesting) {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        // `close()` waits for any read or write in progress; work that reaches the store later
        // fails with "connection is closed" and opens no file.
        if let store {
            await store.withPool { pool in
                do {
                    try pool.close()
                } catch {
                    XCTFail("the test database did not close: \(error)")
                }
            }
        }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }
}
