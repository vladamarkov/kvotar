import Foundation
import KvotarCore
import KvotarUI

/// When the Plan check is read (docs/spec/stops-and-plan-check.md, "When it is read"): the one
/// owner of its reads. After a committed run write, on open and focus, after an account change,
/// once a past-readings import finishes, and once for each tool after launch restore. One read at
/// a time for each tool (the view model coalesces), one timer at the earliest `recheckAt`, which
/// already lies a second past each inclusive edge (a block proven for 600 seconds goes at 601). A
/// failed read is tried again after a minute, then every ten. Step 3 reads only while the window
/// is visible.
@MainActor
final class PlanCheckRefresher {
    private weak var viewModel: PlanCheckViewModel?
    var isVisible: () -> Bool = { false }
    private let now: () -> Date
    /// Waits the given seconds; real time in the app, a manual clock in tests.
    private let sleep: (TimeInterval) async -> Void
    private var deadline: Task<Void, Never>?
    private var retries: [Tool: Task<Void, Never>] = [:]
    private var failures: [Tool: Int] = [:]
    /// Reads after poll writes at most once a minute for each tool, the last one always made,
    /// while the read is slower than 100 ms and no request preview is open.
    var throttlePollReads = false
    private var lastPollRead: [Tool: Date] = [:]
    private var pendingPollRead: [Tool: Task<Void, Never>] = [:]

    init(now: @escaping () -> Date = Date.init,
         sleep: @escaping (TimeInterval) async -> Void = { seconds in
             try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
         }) {
        self.now = now
        self.sleep = sleep
    }

    func attach(_ viewModel: PlanCheckViewModel) {
        self.viewModel = viewModel
    }

    // MARK: Triggers

    /// A committed run write, started or extended. The poll doesn't wait.
    func runWritten(_ tool: Tool) {
        viewModel?.markChanged(tool)
        guard isVisible() else { return }
        if throttlePollReads, viewModel?.sheet != .request,
           let last = lastPollRead[tool], now().timeIntervalSince(last) < 60 {
            guard pendingPollRead[tool] == nil else { return }
            let delay = 60 - now().timeIntervalSince(last)
            let sleep = self.sleep
            pendingPollRead[tool] = Task { [weak self] in
                await sleep(delay)
                guard !Task.isCancelled else { return }
                self?.pendingPollRead[tool] = nil
                self?.read(tool, afterPoll: true)
            }
            return
        }
        read(tool, afterPoll: true)
    }

    func windowOpened() {
        for tool in viewModel?.tools ?? [] { read(tool) }
    }

    func accountChanged(_ tool: Tool, to account: AccountKey?) {
        viewModel?.accountChanged(tool, to: account)
        failures[tool] = nil
        retries[tool]?.cancel()
        if isVisible() { read(tool) }
    }

    func wake() {
        for tool in viewModel?.tools ?? [] {
            viewModel?.markChanged(tool)
            if isVisible() { read(tool) }
        }
    }

    func choicesChanged(_ tool: Tool) {
        if isVisible() { read(tool) }
    }

    // MARK: Reading

    func read(_ tool: Tool, afterPoll: Bool = false) {
        guard let viewModel else { return }
        if afterPoll { lastPollRead[tool] = now() }
        Task { [weak self] in
            await viewModel.reload(tool)
            self?.settled(tool)
        }
    }

    private func settled(_ tool: Tool) {
        guard let viewModel else { return }
        let failed: Bool
        switch viewModel.contents[tool] {
        case .failed?, .kept?: failed = true
        default: failed = false
        }
        retries[tool]?.cancel()
        if failed {
            let count = (failures[tool] ?? 0) + 1
            failures[tool] = count
            let delay: TimeInterval = count == 1 ? 60 : 600
            let sleep = self.sleep
            retries[tool] = Task { [weak self] in
                await sleep(delay)
                guard !Task.isCancelled, let self, self.isVisible() else { return }
                self.read(tool)
            }
        } else {
            failures[tool] = nil
        }
        scheduleDeadline()
    }

    /// One timer for the earliest `recheckAt` of the panels shown. Core puts it a second past
    /// each inclusive edge, so the timer adds nothing.
    private func scheduleDeadline() {
        deadline?.cancel()
        guard let viewModel else { return }
        let times = viewModel.tools.compactMap { tool -> Date? in
            if case .available(let p)? = viewModel.contents[tool] { return p.recheckAt }
            return nil
        }
        guard let earliest = times.min() else { return }
        let delay = max(0, earliest.timeIntervalSince(now()))
        let sleep = self.sleep
        deadline = Task { [weak self] in
            await sleep(delay)
            guard !Task.isCancelled, let self else { return }
            for tool in viewModel.tools {
                if case .available(let p)? = viewModel.contents[tool], p.recheckAt <= self.now() {
                    viewModel.markChanged(tool)
                    if self.isVisible() { self.read(tool) }
                }
            }
        }
    }
}
