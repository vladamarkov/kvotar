import Foundation
import KvotarCore

/// The panel any answer, follow-up choice or payer would give, worked out from the record one
/// read already holds (ruling 29 a, as ruling 26 d did for the payer): a click shows its panel in
/// its own frame, while the save runs behind. Nothing is read; an answer changes no reading.
public struct PlanCheckVariants: Sendable {
    let prepared: PlanCheck.Prepared
    /// The state the read settled on: the choices clicked since are made over it.
    let state: PlanCheckState
    let context: PlanCheckDisplay.Context

    public init(prepared: PlanCheck.Prepared, result: PlanCheckResult, context: PlanCheckDisplay.Context) {
        self.prepared = prepared
        self.state = result.state
        self.context = context
    }

    /// The panel after `choices`, made at `at` one after another as the store saves them; nil for
    /// a choice that changes what the record was read with (sharing, a reset's answer).
    public func panel(after choices: [PlanCheckChoice], at: Date) -> PlanCheckPanel? {
        prepared.result(after: choices, on: state, at: Int(at.timeIntervalSince1970))
            .map { PlanCheckDisplay.panel($0, context: context) }
    }
}

extension PlanCheckVariants: Equatable {
    /// Two are the same where they were read at the same time and settled on the same state:
    /// one record read once.
    public static func == (a: PlanCheckVariants, b: PlanCheckVariants) -> Bool {
        a.prepared.asOf == b.prepared.asOf && a.state == b.state && a.context.now == b.context.now
            && a.context.email == b.context.email && a.context.identified == b.context.identified
    }
}
