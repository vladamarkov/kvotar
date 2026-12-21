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
    /// `restate`: after a saved choice, the record last read evaluated again with what is stored
    /// now (`PlanCheckReader.reevaluate`). Each read also works out, from the same record, the
    /// panel each payer the developer could click would give, so a click shows it at once
    /// (ruling 26 d), and keeps the record evaluated, for any answer's (ruling 29 a).
    static func panel(reader: PlanCheckReader, store: SQLiteStore, table: PlanTable?, tool: Tool,
                      account: AccountKey, restate: Bool = false) async throws -> PlanCheckViewModel.Loaded {
        let result = restate
            ? try await reader.reevaluate(tool: tool, account: account)
            : try await reader.read(tool: tool, account: account)
        guard result.plan.firstOwnReading != nil else { return .noReadings }
        let known = ((try? await store.knownAccounts(tool: tool)) ?? []).first { $0.key == account }
        let context = PlanCheckDisplay.Context(
            email: known?.email, identified: !account.isUnidentified,
            planBadge: known?.planType.map { DisplayFormatter.planDisplayName($0, tool: tool) },
            table: table, now: result.asOf)
        // The payer as read and told needs no other panel; an assumed one, told, does.
        let others = [PlanTable.Payer.developer, .company].filter { !(result.payer.told && $0 == result.payer.value) }
        let byPayer = await withTaskGroup(of: (PlanTable.Payer, PlanCheckPanel?).self) { group in
            for payer in others {
                group.addTask {
                    let other = reader.withChoice(.payer(payer), after: result, tool: tool, account: account,
                                                  asOf: result.asOf)
                    return (payer, other.map { PlanCheckDisplay.panel($0, context: context) })
                }
            }
            var out: [PlanTable.Payer: PlanCheckPanel] = [:]
            for await (payer, panel) in group { out[payer] = panel }
            return out
        }
        // Any answer or follow-up choice from the same record, worked out at the click (ruling 29 a).
        let variants = reader.prepared(tool: tool, account: account)
            .map { PlanCheckVariants(prepared: $0, result: result, context: context) }
        return .panels(PlanCheckDisplay.panel(result, context: context), byPayer: byPayer, variants: variants)
    }
}
