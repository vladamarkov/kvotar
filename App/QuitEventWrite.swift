import Foundation

/// The store write Kvotar makes as it quits, in the order it must happen. Kept apart from
/// `AppDelegate` so a test can run the same order against a real store.
enum QuitEventWrite {
    /// Stops the past-limit imports from committing, then writes the quit event and waits for it
    /// up to `timeout`. The order matters: the quit event waits for the same store an import may
    /// hold, and an import that is let through while the event waits would finish its one-time
    /// work on the way out (docs/spec/stops-and-plan-check.md, "How an import runs").
    ///
    /// The write runs **off** the main actor: a `Task { }` here would inherit the caller's
    /// `@MainActor` isolation and need the very thread `semaphore.wait` is blocking, a deadlock
    /// that resolves itself by timing out and silently loses every quit row (observed live,
    /// STEP_72).
    @MainActor
    static func run(cancelImports: () -> Void,
                    write: @escaping @Sendable () async -> Void,
                    timeout: TimeInterval = 2) {
        cancelImports()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await write()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
    }
}
