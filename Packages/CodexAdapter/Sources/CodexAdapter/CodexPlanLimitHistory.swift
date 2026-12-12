import Foundation
import KvotarCore

/// The weekly history reply, `GET …/wham/usage/plan_limit_history?days=7`
/// (docs/spec/usage-breakdown.md, "Codex's weekly history"), decoded leniently: OpenAI documents
/// none of it, so every field is optional, each period decodes on its own and a bad one is
/// dropped, not the list. Only the `surface` group and the total are read; the other dimensions
/// (`thread_source`, `turn_trigger`, `model`) are never decoded into any value.
///
/// Times accept ISO-8601 with or without a fraction, and unix seconds. A period id is kept as
/// sent (`id`, else `period_id`; a number is written in decimal). Nothing here is logged but
/// counts.
enum CodexPlanLimitHistory {

    struct NotAnObject: Error {}

    /// Decodes `data` read at `readAt`. Throws only when the body is not a JSON object.
    static func decode(_ data: Data, readAt: Date) throws -> CodexHistoryReply {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NotAnObject()
        }
        let dataAsOf = date(object["data_as_of"])
        let approximate = object["approximate"] as? Bool
        let coverage = object["coverage_complete"] as? Bool
        let raw = object["periods"] as? [Any] ?? []
        var periods: [CodexWeekReport] = []
        var dropped = 0
        for item in raw {
            guard let period = item as? [String: Any],
                  let report = report(period, dataAsOf: dataAsOf, approximate: approximate,
                                      coverage: coverage, readAt: readAt) else {
                dropped += 1
                continue
            }
            periods.append(report)
        }
        return CodexHistoryReply(periods: periods, dropped: dropped)
    }

    private static func report(_ period: [String: Any], dataAsOf: Date?, approximate: Bool?,
                               coverage: Bool?, readAt: Date) -> CodexWeekReport? {
        guard let id = periodId(period["id"]) ?? periodId(period["period_id"]) else { return nil }
        var surface: [CodexWeekReport.Row]?
        if let groups = period["breakdowns"] as? [Any] {
            for case let group as [String: Any] in groups
            where group["dimension"] as? String == "surface" {
                let rows = group["rows"] as? [Any] ?? []
                surface = rows.compactMap { item in
                    guard let row = item as? [String: Any],
                          let key = row["key"] as? String, !key.isEmpty else { return nil }
                    return CodexWeekReport.Row(key: key, basisPoints: number(row["basis_points"]))
                }
                break
            }
        }
        let windowSeconds = integer(period["window_minutes"]).map { $0 * 60 }
            ?? integer(period["window_seconds"])
        return CodexWeekReport(
            periodId: id,
            plan: period["plan_type"] as? String ?? period["plan"] as? String,
            startsAt: date(period["starts_at"]),
            endsAt: date(period["ends_at"]),
            windowSeconds: windowSeconds,
            usedBasisPoints: number(period["used_basis_points"]),
            hasSurfaceGroup: surface != nil,
            rows: surface ?? [],
            accountingComplete: period["accounting_complete"] as? Bool,
            dataAsOf: date(period["data_as_of"]) ?? dataAsOf,
            approximate: period["approximate"] as? Bool ?? approximate,
            coverageComplete: period["coverage_complete"] as? Bool ?? coverage,
            readAt: readAt)
    }

    private static func periodId(_ value: Any?) -> String? {
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let double = number(value), double == double.rounded(), abs(double) < 1e15 {
            return String(Int64(double))
        }
        return nil
    }

    /// A finite number; a boolean is not one.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let double = number(value), double == double.rounded(),
              abs(double) < 1e12 else { return nil }
        return Int(double)
    }

    private static func date(_ value: Any?) -> Date? {
        if let seconds = number(value) { return Date(timeIntervalSince1970: seconds) }
        guard let string = value as? String else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        return ISO8601DateFormatter().date(from: string)
    }
}
