import Foundation
import KvotarCore
import KvotarUI

/// One Plan check read, for the window and the popover line: the result, with the account's email
/// and the plan name the popover gives it (`DisplayFormatter.planDisplayName` of the account's
/// stored plan word), where no table row names the plan. Off the main actor.
///
/// An account with no run yet, as one restored from before the update until its first poll is
/// written, has no readings: older readings alone never make a conclusion.
enum PlanCheckLoading {
    static func panel(reader: PlanCheckReader, store: SQLiteStore, table: PlanTable?, tool: Tool,
                      account: AccountKey) async throws -> PlanCheckViewModel.Loaded {
        let result = try await reader.read(tool: tool, account: account)
        guard result.plan.firstOwnReading != nil else { return .noReadings }
        let known = ((try? await store.knownAccounts(tool: tool)) ?? []).first { $0.key == account }
        return .panel(PlanCheckDisplay.panel(result, context: .init(
            email: known?.email, identified: !account.isUnidentified,
            planBadge: known?.planType.map { DisplayFormatter.planDisplayName($0, tool: tool) },
            table: table, now: result.asOf)))
    }
}
