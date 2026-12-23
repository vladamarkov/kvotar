import XCTest
@testable import KvotarCore

/// The only test in the suite that opens **the file the app actually ships**
/// (`Resources/pricing.json`, copied into `Kvotar.app/Contents/Resources` by `project.yml`).
///
/// Before STEP_91 no test read it: every pricing test built its own `PricingTable` fixture, so the
/// shipped file could have been empty, truncated, or carrying a two-times-wrong rate and the whole
/// suite would still have passed — which is exactly how `gpt-5.5` sat at a rate belonging to no
/// OpenAI model for five weeks. This is also the only mechanism by which a change to the rate table
/// can satisfy the project's verified-failing-pre-fix rule (REV-62 §5.3).
///
/// Ungated, unlike `LiveDiagnostics`: it reads a checked-in file, not the live machine.
final class ShippedPricingTableTests: XCTestCase {

    /// The repo-root `Resources/` directory — `pricing.json` is bundled into the **app target**,
    /// not the `KvotarCore` package, so there is no `Bundle.module` to reach it through.
    private func shippedTable() throws -> PricingTable {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }  // …/KvotarCoreTests/Tests/KvotarCore/Packages/<repo root>
        let file = url.appendingPathComponent("Resources/pricing.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path),
                      "Resources/pricing.json is missing at \(file.path)")
        return try JSONDecoder().decode(PricingTable.self, from: try Data(contentsOf: file))
    }

    func testShippedTableDecodes() throws {
        let table = try shippedTable()
        XCTAssertFalse(table.models.isEmpty, "the shipped table has no model rows")
        XCTAssertNotNil(table.fallback["claude"], "no Claude provider fallback")
        XCTAssertNotNil(table.fallback["codex"], "no Codex provider fallback")
    }

    func testEveryShippedRateIsNonNegative() throws {
        let table = try shippedTable()
        for (name, row) in table.models.merging(table.fallback, uniquingKeysWith: { a, _ in a }) {
            for (field, rate) in ["input": row.inputPerMtok, "output": row.outputPerMtok,
                                  "cache_creation": row.cacheCreationPerMtok,
                                  "cache_write_5m": row.cacheWrite5mPerMtok,
                                  "cache_write_1h": row.cacheWrite1hPerMtok,
                                  "cache_read": row.cacheReadPerMtok] {
                if let rate {
                    XCTAssertGreaterThanOrEqual(rate, 0, "\(name).\(field) is negative")
                }
            }
        }
    }

    /// An all-null row would read as "free" and, worse, would reclassify active local work as
    /// off-machine: `AttributionEngine.localValuePerMin` feeds `MonthlyAttributionEstimator` as a
    /// boolean `> 0` idle discriminator, so a model priced at nothing looks like an idle machine
    /// (REV-62 §4.6).
    func testNoShippedRowIsEntirelyNull() throws {
        let table = try shippedTable()
        for (name, row) in table.models.merging(table.fallback, uniquingKeysWith: { a, _ in a }) {
            let rates = [row.inputPerMtok, row.outputPerMtok,
                         row.cacheCreationPerMtok, row.cacheWrite5mPerMtok,
                         row.cacheWrite1hPerMtok, row.cacheReadPerMtok].compactMap { $0 }
            XCTAssertFalse(rates.allSatisfy { $0 == 0 } || rates.isEmpty,
                           "\(name) has no non-zero rate — it would price real work at $0")
        }
    }

    /// Kvotar prices **one** cached-input rate on Codex. OpenAI now prints cache-write prices for
    /// the GPT-5.6 and GPT-6 families, but session logs carry no write counts or durations, so
    /// they are not modelled. Kvotar's two cache columns hold that single cached-input quantity
    /// under two storage conventions (Baseline §8.4), so the two rates must be equal or half the
    /// stored corpus prices at the wrong one.
    func testCodexRowsCarryOneCachedRateInBothColumns() throws {
        let table = try shippedTable()
        let codexRows = table.models.filter { $0.value.provider == "codex" }
        XCTAssertFalse(codexRows.isEmpty, "no Codex rows in the shipped table")
        for (name, row) in codexRows {
            let write = try XCTUnwrap(row.cacheCreationPerMtok, "\(name) has no cache-creation rate")
            let read = try XCTUnwrap(row.cacheReadPerMtok, "\(name) has no cache-read rate")
            XCTAssertEqual(write, read, accuracy: 0.000_001,
                           "\(name): the two Codex cache rates differ; one convention would misprice")
        }
        let fallback = try XCTUnwrap(table.fallback["codex"])
        XCTAssertEqual(try XCTUnwrap(fallback.cacheCreationPerMtok),
                       try XCTUnwrap(fallback.cacheReadPerMtok), accuracy: 0.000_001)
    }

    /// Anthropic charges 1.25× input for a 5-minute cache write and 2× for a 1-hour one, and both
    /// tiers must be present on every Claude row: a missing 1-hour rate silently reverts that model
    /// to the flat pricing this step replaced, which understated 84.3% of writes (REV-62 §4.4).
    /// The multiples are asserted against each row's **own** input rate, so a future rate change
    /// cannot leave the write rates behind.
    func testClaudeRowsCarryBothCacheWriteTiersAtTheirPublishedMultiples() throws {
        let table = try shippedTable()
        let claudeRows = table.models.filter { $0.value.provider == "claude" }
        XCTAssertFalse(claudeRows.isEmpty, "no Claude rows in the shipped table")
        for (name, row) in claudeRows {
            let input = try XCTUnwrap(row.inputPerMtok, "\(name) has no input rate")
            let write5m = try XCTUnwrap(row.cacheWrite5mPerMtok, "\(name) has no 5-minute write rate")
            let write1h = try XCTUnwrap(row.cacheWrite1hPerMtok, "\(name) has no 1-hour write rate")
            XCTAssertEqual(write5m, input * 1.25, accuracy: 0.000_001,
                           "\(name): 5-minute cache write is not 1.25× input")
            XCTAssertEqual(write1h, input * 2.00, accuracy: 0.000_001,
                           "\(name): 1-hour cache write is not 2× input")
            XCTAssertNil(row.cacheCreationPerMtok,
                         "\(name): the untiered field must be gone — two fields holding the same "
                         + "rate drift apart, and its name does not say which tier it prices")
        }
        let fallback = try XCTUnwrap(table.fallback["claude"])
        let fallbackInput = try XCTUnwrap(fallback.inputPerMtok)
        XCTAssertEqual(try XCTUnwrap(fallback.cacheWrite5mPerMtok), fallbackInput * 1.25,
                       accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(fallback.cacheWrite1hPerMtok), fallbackInput * 2.00,
                       accuracy: 0.000_001)
    }

    /// Codex cache writes are not modelled: OpenAI prints write prices for some families, but the
    /// session logs give no write counts or durations to apply them to, so a Codex row carrying a
    /// write tier would price tokens Kvotar cannot see. Its `cache_creation_per_mtok` is the
    /// cached-input rate, not a write.
    func testCodexRowsCarryNoCacheWriteTier() throws {
        let table = try shippedTable()
        for (name, row) in table.models.filter({ $0.value.provider == "codex" }) {
            XCTAssertNil(row.cacheWrite5mPerMtok, "\(name) invents a 5-minute cache-write price")
            XCTAssertNil(row.cacheWrite1hPerMtok, "\(name) invents a 1-hour cache-write price")
        }
        let fallback = try XCTUnwrap(table.fallback["codex"])
        XCTAssertNil(fallback.cacheWrite5mPerMtok)
        XCTAssertNil(fallback.cacheWrite1hPerMtok)
    }

    /// Cached input must be strictly cheaper than uncached input on every Codex row — the whole
    /// point of splitting the input term (Baseline §12).
    func testCodexCachedRateIsBelowInputRate() throws {
        let table = try shippedTable()
        for (name, row) in table.models.filter({ $0.value.provider == "codex" }) {
            let input = try XCTUnwrap(row.inputPerMtok, "\(name) has no input rate")
            let cached = try XCTUnwrap(row.cacheCreationPerMtok, "\(name) has no cached rate")
            XCTAssertLessThan(cached, input, "\(name): cached input is not cheaper than uncached")
        }
    }

    /// `updated` is the table's age, and the age is the only defence against a rate that changed
    /// silently — no provider publishes an effective date (REV-62 §5.3). STEP_92 turns this into a
    /// staleness assertion; here it only has to be a real date.
    func testUpdatedParsesAsADate() throws {
        let table = try shippedTable()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        XCTAssertNotNil(formatter.date(from: table.updated),
                        "pricing.json `updated` (\(table.updated)) is not a yyyy-MM-dd date")
        XCTAssertFalse(table.version.isEmpty)
    }

    /// The staleness assertion itself (REV-62 §5.3 mechanism 3 / STEP_92): the suite fails when
    /// the shipped table is more than 90 days old. This is deliberate breakage on a schedule —
    /// neither provider publishes an effective date, so a silently changed rate is undetectable
    /// from its own source, and the only honest mitigation is to force a human re-check. The
    /// Sonnet 5 rate sat five weeks stale with a 2× error rendering daily because nothing did this.
    /// When this fails: re-verify every rate against the providers' published pages, then bump
    /// `updated` (and `version` if a rate moved) in `Resources/pricing.json`.
    func testShippedTableIsNotStale() throws {
        let table = try shippedTable()
        let age = try XCTUnwrap(table.ageInDays(),
                                "pricing.json `updated` (\(table.updated)) did not parse")
        XCTAssertGreaterThanOrEqual(age, 0, "pricing.json `updated` is in the future")
        XCTAssertLessThanOrEqual(
            age, PricingTable.stalenessLimitDays,
            """
            Resources/pricing.json is \(age) days old (limit \(PricingTable.stalenessLimitDays)). \
            Re-verify every rate against the providers' published pricing pages and bump `updated`.
            """)
    }

    /// The 89/91-day boundary, pinned with fixtures on a fixed clock (STEP_92 DoD).
    func testStalenessBoundary() {
        let table = PricingTable(version: "t", updated: "2026-01-01", models: [:], fallback: [:])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let stamp = utc.date(from: DateComponents(year: 2026, month: 1, day: 1))!
        let at89 = utc.date(byAdding: .day, value: 89, to: stamp)!
        let at91 = utc.date(byAdding: .day, value: 91, to: stamp)!
        XCTAssertLessThanOrEqual(table.ageInDays(asOf: at89)!, PricingTable.stalenessLimitDays,
                                 "89 days must pass the staleness limit")
        XCTAssertGreaterThan(table.ageInDays(asOf: at91)!, PricingTable.stalenessLimitDays,
                             "91 days must fail the staleness limit")
    }

    /// A malformed `updated` must read as unparseable, never as age zero — age zero would make a
    /// corrupt stamp immortally fresh.
    func testUnparseableUpdatedReturnsNil() {
        for bad in ["yesterday", "2026-13-40", "2026/01/01", ""] {
            let table = PricingTable(version: "t", updated: bad, models: [:], fallback: [:])
            XCTAssertNil(table.ageInDays(), "'\(bad)' should not parse")
        }
    }

    /// The models this machine actually runs must resolve **exactly**, not through the fallback.
    /// Earlier misses included Opus 5 and Haiku. Opus 5.6 and Sonnet 5.6 also used the fallback
    /// until their exact rows were added.
    func testModelsObservedOnThisMachineHaveExactRows() throws {
        let table = try shippedTable()
        for model in ["claude-opus-5", "claude-opus-4-8", "claude-fable-5", "claude-fable-5-1",
                      "claude-sonnet-5", "claude-sonnet-4-6", "claude-haiku-4-5-20251001",
                      "claude-haiku-4-5", "claude-opus-5-5", "claude-fable-5-2", "claude-haiku-5-5",
                      "claude-opus-5-6", "claude-sonnet-5-6",
                      "gpt-5.5", "gpt-5.4", "gpt-5.3-codex",
                      "gpt-5.6-sol", "gpt-5.6-terra", "gpt-6-astra", "gpt-6.2-astra",
                      "gpt-6.3-astra"] {
            XCTAssertNotNil(table.models[model], "\(model) has no exact pricing row")
        }
    }

    /// **Cache reads are 0.1× input on every Claude model except the ones named here.** Anthropic
    /// prices hits and refreshes on Claude Fable 5.1, Mythos 5.1, Fable 5.2 and Mythos 5.2 at
    /// **0.025×** — a quarter of what the same tier costs on Claude Fable 5, which stays at $1.00.
    /// Applying the usual multiple to Fable 5.1 would have given $1.00. On the dogfood
    /// corpus `claude-fable-5-1` carries 115.7M cache-read tokens in 30 days, so that slip prices
    /// $28.93 of reads at $115.73. The exception is asserted by name, and the rule is asserted for
    /// everyone else, so a future model inherits whichever branch it actually belongs in.
    /// Opus and Sonnet 5.5 and 5.6 are the other exceptions, at **0.05×** ($0.20 on a $4.00
    /// input, $0.10 on a $2.00 input).
    func testClaudeCacheReadsAreATenthOfInputExceptOnTheNamedModels() throws {
        let table = try shippedTable()
        let quarterPercentModels: Set<String> = ["claude-fable-5-1", "claude-mythos-5-1",
                                                 "claude-fable-5-2", "claude-mythos-5-2"]
        let halfTenthModels: Set<String> = ["claude-opus-5-5", "claude-sonnet-5-5",
                                             "claude-opus-5-6", "claude-sonnet-5-6"]

        for name in quarterPercentModels {
            let row = try XCTUnwrap(table.models[name], "\(name) has no pricing row")
            let input = try XCTUnwrap(row.inputPerMtok)
            XCTAssertEqual(try XCTUnwrap(row.cacheReadPerMtok), input * 0.025, accuracy: 0.000_001,
                           "\(name): cache reads are 0.025× input, not the usual 0.1×")
        }

        for name in halfTenthModels {
            let row = try XCTUnwrap(table.models[name], "\(name) has no pricing row")
            let input = try XCTUnwrap(row.inputPerMtok)
            XCTAssertEqual(try XCTUnwrap(row.cacheReadPerMtok), input * 0.05, accuracy: 0.000_001,
                           "\(name): cache reads are 0.05× input, not the usual 0.1×")
        }

        for (name, row) in table.models where row.provider == "claude"
            && !quarterPercentModels.contains(name) && !halfTenthModels.contains(name) {
            let input = try XCTUnwrap(row.inputPerMtok, "\(name) has no input rate")
            XCTAssertEqual(try XCTUnwrap(row.cacheReadPerMtok), input * 0.1, accuracy: 0.000_001,
                           "\(name): cache reads are 0.1× input on every model but Fable/Mythos "
                           + "5.1 and 5.2 and Opus/Sonnet 5.5 and 5.6")
        }

        let fallback = try XCTUnwrap(table.fallback["claude"])
        XCTAssertEqual(try XCTUnwrap(fallback.cacheReadPerMtok),
                       try XCTUnwrap(fallback.inputPerMtok) * 0.1, accuracy: 0.000_001)
    }

    func testOpusAndSonnet56CarryTheirPublishedRates() throws {
        let table = try shippedTable()
        XCTAssertEqual(table.models["claude-opus-5-6"],
                       ModelPricing(provider: "claude", inputPerMtok: 4.00, outputPerMtok: 20.00,
                                    cacheWrite5mPerMtok: 5.00, cacheWrite1hPerMtok: 8.00,
                                    cacheReadPerMtok: 0.20, currency: "USD"), "claude-opus-5-6")
        XCTAssertEqual(table.models["claude-sonnet-5-6"],
                       ModelPricing(provider: "claude", inputPerMtok: 2.00, outputPerMtok: 10.00,
                                    cacheWrite5mPerMtok: 2.50, cacheWrite1hPerMtok: 4.00,
                                    cacheReadPerMtok: 0.10, currency: "USD"), "claude-sonnet-5-6")
    }

    /// **`gpt-5.6-sol` is the heaviest Codex row** (409M input tokens in 30 days on this corpus).
    /// Its promotional price was guaranteed only through 2026-11-21; the standard price OpenAI
    /// prints, verified on 2026-12-02, is $5.00 in / $0.50 cached / $30.00 out. Pinned so a slip on the biggest row cannot pass.
    func testSolCarriesItsStandardRate() throws {
        let row = try XCTUnwrap(try shippedTable().models["gpt-5.6-sol"], "gpt-5.6-sol has no row")
        XCTAssertEqual(try XCTUnwrap(row.inputPerMtok), 5.00, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(row.cacheCreationPerMtok), 0.50, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(row.cacheReadPerMtok), 0.50, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(row.outputPerMtok), 30.00, accuracy: 0.000_001)
    }

    /// Every row added or corrected when the table became 1.5.0 (rates checked against the two
    /// providers' pricing and model pages on 2026-12-02), retired models and dated variants
    /// included, compared with the shipped file. Membership and
    /// shape tests cannot catch a missing row or a mistyped rate that still fits the multiples;
    /// this can. Claude rates are in / out / 5-minute write / 1-hour write / cache read; Codex
    /// rates are in / out / cached input (held in both cache fields).
    func testRowsAddedOrCorrectedIn150CarryTheirPublishedRates() throws {
        let table = try shippedTable()
        let claude: [String: [Double]] = [
            "claude-fable-5-2": [8.00, 40.00, 10.00, 16.00, 0.20],
            "claude-mythos-5-2": [8.00, 40.00, 10.00, 16.00, 0.20],
            // The rate for prompts up to 100 000 tokens; the higher tier above it is not modelled.
            "claude-haiku-5-5": [0.10, 0.50, 0.125, 0.20, 0.01],
            "claude-sonnet-5-5": [2.00, 10.00, 2.50, 4.00, 0.10],
            "claude-3-7-sonnet-20250219": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-3-5-sonnet-20241022": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-3-5-sonnet-20240620": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-3-opus-20240229": [15.00, 75.00, 18.75, 30.00, 1.50],
            "claude-3-7-sonnet-latest": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-3-5-sonnet-latest": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-4-sonnet-20250514": [3.00, 15.00, 3.75, 6.00, 0.30],
            "claude-3-5-haiku-latest": [0.80, 4.00, 1.00, 1.60, 0.08],
            "claude-3-opus-latest": [15.00, 75.00, 18.75, 30.00, 1.50],
            "claude-4-opus-20250514": [15.00, 75.00, 18.75, 30.00, 1.50],
        ]
        let codex: [String: [Double]] = [
            "gpt-6.2-astra": [8.00, 40.00, 0.40],
            "gpt-6.2-sol": [2.00, 10.00, 0.10],
            "gpt-6.1-terra": [1.00, 5.00, 0.05],
            "gpt-5.6-sol": [5.00, 30.00, 0.50],
            // No row of its own in OpenAI's price table: the GPT-5.6 Sol page says the alias
            // routes to Sol, so the maintainer gave it Sol's standard price.
            "gpt-5.6": [5.00, 30.00, 0.50],
            "gpt-5.2-codex": [1.75, 14.00, 0.175],
            "gpt-5.1-codex-max": [1.25, 10.00, 0.125],
            "gpt-5.1-codex": [1.25, 10.00, 0.125],
            "gpt-5.1-codex-mini": [0.25, 2.00, 0.025],
            "gpt-5-codex": [1.25, 10.00, 0.125],
            "codex-mini-latest": [1.50, 6.00, 0.375],
            "gpt-5-2025-08-07": [1.25, 10.00, 0.125],
            "gpt-5.1-2025-11-13": [1.25, 10.00, 0.125],
            "gpt-5-mini-2025-08-07": [0.25, 2.00, 0.025],
            "gpt-5-nano-2025-08-07": [0.05, 0.40, 0.005],
            "gpt-5.4-nano-2026-03-17": [0.20, 1.25, 0.02],
            "gpt-5.5-2026-04-23": [5.00, 30.00, 0.50],
            "gpt-5.4-2026-03-05": [2.50, 15.00, 0.25],
            "gpt-5.4-mini-2026-03-17": [0.75, 4.50, 0.075],
            "gpt-5.2-2025-12-11": [1.75, 14.00, 0.175],
            "gpt-4.1": [2.00, 8.00, 0.50],
            "gpt-4.1-2025-04-14": [2.00, 8.00, 0.50],
            "gpt-4.1-mini": [0.40, 1.60, 0.10],
            "gpt-4.1-mini-2025-04-14": [0.40, 1.60, 0.10],
            "gpt-4.1-nano": [0.10, 0.40, 0.025],
            "gpt-4.1-nano-2025-04-14": [0.10, 0.40, 0.025],
            "gpt-4o": [2.50, 10.00, 1.25],
            "gpt-4o-2024-11-20": [2.50, 10.00, 1.25],
            "gpt-4o-2024-08-06": [2.50, 10.00, 1.25],
            "gpt-4o-mini": [0.15, 0.60, 0.075],
            "gpt-4o-mini-2024-07-18": [0.15, 0.60, 0.075],
            "o3": [2.00, 8.00, 0.50],
            "o3-2025-04-16": [2.00, 8.00, 0.50],
            "o3-mini": [1.10, 4.40, 0.55],
            "o3-mini-2025-01-31": [1.10, 4.40, 0.55],
            "o4-mini": [1.10, 4.40, 0.275],
            "o4-mini-2025-04-16": [1.10, 4.40, 0.275],
            "o1": [15.00, 60.00, 7.50],
            "o1-2024-12-17": [15.00, 60.00, 7.50],
            "o1-mini": [1.10, 4.40, 0.55],
            "o1-mini-2024-09-12": [1.10, 4.40, 0.55],
            "o1-preview": [15.00, 60.00, 7.50],
            "o1-preview-2024-09-12": [15.00, 60.00, 7.50],
            "gpt-4.5-preview": [75.00, 150.00, 37.50],
            "gpt-4.5-preview-2025-02-27": [75.00, 150.00, 37.50],
        ]

        for (name, rates) in claude.sorted(by: { $0.key < $1.key }) {
            guard let row = table.models[name] else {
                XCTFail("\(name) has no pricing row"); continue
            }
            XCTAssertEqual(row.provider, "claude", "\(name) is not a Claude row")
            let shipped = [row.inputPerMtok, row.outputPerMtok, row.cacheWrite5mPerMtok,
                           row.cacheWrite1hPerMtok, row.cacheReadPerMtok]
            for (field, (actual, expected)) in zip(["in", "out", "write 5m", "write 1h", "read"],
                                                   zip(shipped, rates)) {
                XCTAssertEqual(actual ?? -1, expected, accuracy: 0.000_001, "\(name) \(field)")
            }
        }

        for (name, rates) in codex.sorted(by: { $0.key < $1.key }) {
            guard let row = table.models[name] else {
                XCTFail("\(name) has no pricing row"); continue
            }
            XCTAssertEqual(row.provider, "codex", "\(name) is not a Codex row")
            let shipped = [row.inputPerMtok, row.outputPerMtok, row.cacheCreationPerMtok,
                           row.cacheReadPerMtok]
            let expected = [rates[0], rates[1], rates[2], rates[2]]
            for (field, (actual, want)) in zip(["in", "out", "cached (creation)", "cached (read)"],
                                               zip(shipped, expected)) {
                XCTAssertEqual(actual ?? -1, want, accuracy: 0.000_001, "\(name) \(field)")
            }
        }
    }
}
