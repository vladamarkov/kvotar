import Foundation
import KvotarCore
import KvotarUI

/// Where a Plan check choice is written: to the account it was clicked for, also after a switch to
/// another account (the view model then no longer acts on it). Only a failed write stops it.
enum PlanCheckSaving {
    static func save(write: @escaping @Sendable (Tool, AccountKey, PlanCheckChoice) async throws -> Void)
        -> PlanCheckViewModel.Save {
        { tool, account, choice in try await write(tool, account, choice) }
    }
}
