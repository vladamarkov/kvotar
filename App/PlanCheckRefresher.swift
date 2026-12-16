import Foundation
import KvotarCore
import KvotarUI

/// When the Plan check is read (docs/spec/stops-and-plan-check.md, "When it is read"): the app's
/// events, passed to the view model's one reader for each tool. After a committed run write, on
/// open and focus, after an account change, once a past-readings import finishes, once past
/// sessions got owners, on wake and when the clock or time zone changes. The
/// view model holds the rest: one read at a time, one timer at the earliest `recheckAt`, and the
/// retries after a failed read, with the window open or closed, for the window and the popover
/// line alike.
@MainActor
final class PlanCheckRefresher {
    private weak var viewModel: PlanCheckViewModel?

    func attach(_ viewModel: PlanCheckViewModel) {
        self.viewModel = viewModel
    }

    /// A committed run write, started or extended. The poll doesn't wait.
    func runWritten(_ tool: Tool) { viewModel?.ask(tool, .runWritten) }

    func windowOpened() { viewModel?.windowOpened() }

    func accountChanged(_ tool: Tool, to account: AccountKey?) { viewModel?.accountChanged(tool, to: account) }

    func wake() { viewModel?.wake() }

    /// The clock was set: every deadline and a close mark's seven days are read against the new time.
    func clockChanged() { viewModel?.wake() }

    func choicesChanged(_ tool: Tool) { viewModel?.ask(tool, .changed) }

    /// The coordinator's events that ask for a read: an account change, a committed run, a
    /// finished import and owners stored for past sessions. None is awaited.
    func listen(to coordinator: PollCoordinator) {
        coordinator.onPlanCheckAccountChanged = { [weak self] tool, account in
            self?.accountChanged(tool, to: account)
        }
        coordinator.onPlanCheckRunWritten = { [weak self] tool in self?.runWritten(tool) }
        coordinator.onPlanCheckPastReadings = { [weak self] tool in self?.choicesChanged(tool) }
        coordinator.onPlanCheckOwnersChanged = { [weak self] tool in self?.choicesChanged(tool) }
    }
}
