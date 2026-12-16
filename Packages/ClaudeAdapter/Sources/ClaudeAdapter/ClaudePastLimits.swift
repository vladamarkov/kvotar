import Foundation
import KvotarCore

/// Reads the Claude desktop app's own file of limit readings (docs/spec/stops-and-plan-check.md,
/// "What is imported from the Claude desktop app"). Pure: bytes in, readings out.
///
/// Only these fields are decoded: the file's `version`, and per sample `t` (milliseconds), `org`,
/// and in `u` the five-hour (`fh`) and weekly (`sd`) percent used. A sample is kept only when its
/// organization is the one given, compared as UUIDs so the spelling does not matter. The
/// organization goes no further: the readings carry the account key given, and nothing of the
/// organization.
enum ClaudePastLimits {

    /// The file, in the Claude desktop app's folder.
    static let fileName = "plan-usage-history.json"
    /// The largest file read.
    static let byteCap = 8 * 1024 * 1024
    /// The versions whose fields are known. Version 1 names no organization, so none of its
    /// samples is kept.
    static let knownVersions: Set<Int> = [1, 2]

    /// The readings of `organization`'s samples, under `account`; `.notRead` when the bytes are
    /// not a file of a known version.
    static func readings(in data: Data, organization: UUID, account: AccountKey)
        -> PastLimitFileRead {
        let file: RawFile
        do {
            file = try JSONDecoder().decode(RawFile.self, from: data)
        } catch {
            return .notRead(.notJSON)
        }
        guard let version = file.version, knownVersions.contains(version) else {
            return .notRead(.unknownVersion)
        }
        guard let samples = file.samples else { return .notRead(.notJSON) }
        var readings: [PastLimitReading] = []
        for sample in samples {
            guard let sample = sample.value,
                  let millis = sample.t, millis.isFinite,
                  sample.org.flatMap(UUID.init(uuidString:)) == organization else { continue }
            let seconds = (millis / 1_000).rounded(.down)
            guard seconds >= 0, seconds < 4_102_444_800 else { continue }
            let readAt = Int(seconds)
            for (slot, value, width) in [(PastLimitReading.Slot.primary, sample.fiveHour, 18_000),
                                         (.secondary, sample.weekly, 604_800)] {
                guard let used = value, used.isFinite, used >= 0 else { continue }
                readings.append(PastLimitReading(
                    tool: .claude, source: .claudeApp, account: account, readAt: readAt,
                    slot: slot, usedPct: used, windowSeconds: width))
            }
        }
        return .read(readings)
    }
}

// MARK: - The decoded fields, and nothing else

private struct RawFile: Decodable {
    let version: Int?
    let samples: [Lenient<RawSample>]?

    private enum Keys: String, CodingKey { case version, samples }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        version = try? container.decodeIfPresent(Int.self, forKey: .version)
        samples = try? container.decodeIfPresent([Lenient<RawSample>].self, forKey: .samples)
    }
}

/// One element of a list, nil when it does not decode: one bad sample loses that sample.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

private struct RawSample: Decodable {
    let t: Double?
    let org: String?
    let fiveHour: Double?
    let weekly: Double?

    private enum Keys: String, CodingKey { case t, org, u }
    private enum UsageKeys: String, CodingKey {
        case fiveHour = "fh"
        case weekly = "sd"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        t = (try? container.decodeIfPresent(Double.self, forKey: .t)) ?? nil
        org = (try? container.decodeIfPresent(String.self, forKey: .org)) ?? nil
        let usage = try? container.nestedContainer(keyedBy: UsageKeys.self, forKey: .u)
        fiveHour = (try? usage?.decodeIfPresent(Double.self, forKey: .fiveHour)) ?? nil
        weekly = (try? usage?.decodeIfPresent(Double.self, forKey: .weekly)) ?? nil
    }
}
