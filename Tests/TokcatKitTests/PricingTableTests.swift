import XCTest
@testable import TokcatKit

final class PricingTableTests: XCTestCase {
    func testConcurrentLookupsStayScopedToCatalogAndProvider() {
        func table(_ amount: Double) -> PricingTable {
            PricingTable(entries: [
                PricingEntry(modelKey: "test", pricing: ModelPricing(inputPerMillion: amount, outputPerMillion: 1)),
                PricingEntry(modelKey: "test", providerKey: "relay",
                             pricing: ModelPricing(inputPerMillion: amount * 2, outputPerMillion: 2))
            ])
        }
        let original = table(1), edited = table(7)
        DispatchQueue.concurrentPerform(iterations: 1_200) { index in
            let current = index.isMultiple(of: 2) ? original : edited
            let amount = index.isMultiple(of: 2) ? 1.0 : 7.0
            XCTAssertEqual(current.pricing(forModel: "test").inputPerMillion, amount)
            XCTAssertEqual(current.pricing(forModel: "test", provider: "relay").inputPerMillion, amount * 2)
            XCTAssertNil(current.matchedEntry(forModel: "unknown-\(index)"))
        }
    }

    func testPricingTableMatchesVersionedModelName() {
        let pricing = PricingTable.anthropicDefault.pricing(forModel: "claude-opus-4-1-20250805")
        XCTAssertEqual(pricing.inputPerMillion, 15)
        XCTAssertEqual(pricing.outputPerMillion, 75)
    }

    func testPricingTableFallsBackForUnknownModel() {
        let fallback = ModelPricing(inputPerMillion: 1, outputPerMillion: 2, cacheWritePerMillion: 3, cacheReadPerMillion: 4)
        let table = PricingTable(pricingByModelKey: [:], fallback: fallback)
        XCTAssertEqual(table.pricing(forModel: "some-unknown-model"), fallback)
        XCTAssertEqual(table.rateLabel(model: "some-unknown-model"), "$1.00/$2.00 · 默认估算")
        XCTAssertEqual(table.rateLabel(model: "some-unknown-model", costIsEstimated: false), "上报实价")
    }

    func testRateLabelsKeepFallbackOfficialRelayAndReportedPricesDistinct() {
        let price = ModelPricing(inputPerMillion: 1, outputPerMillion: 2)
        let table = PricingTable(entries: [
            PricingEntry(modelKey: "known-model", pricing: price),
            PricingEntry(modelKey: "known-model", providerKey: "relay", pricing: price)
        ], fallback: price)
        XCTAssertEqual(table.rateLabel(model: "other", provider: "relay"), "$1.00/$2.00 · 默认估算")
        XCTAssertEqual(table.rateLabel(model: "known-model"), "$1.00/$2.00 · 官方")
        XCTAssertEqual(table.rateLabel(model: "known-model", provider: "relay"), "$1.00/$2.00 · relay")
        XCTAssertEqual(table.rateLabel(model: "known-model", provider: "relay", costIsEstimated: false),
                       "上报实价 · 参考 $1.00/$2.00 · relay")
    }

    func testCostComputationBlendsAllTokenKinds() {
        let table = PricingTable(
            pricingByModelKey: [
                "test-model": ModelPricing(
                    inputPerMillion: 1_000_000, outputPerMillion: 2_000_000,
                    cacheWritePerMillion: 3_000_000, cacheReadPerMillion: 4_000_000
                )
            ],
            fallback: ModelPricing(inputPerMillion: 0, outputPerMillion: 0, cacheWritePerMillion: 0, cacheReadPerMillion: 0)
        )
        let cost = table.cost(model: "test-model", inputTokens: 1, outputTokens: 1, cacheWriteTokens: 1, cacheReadTokens: 1)
        XCTAssertEqual(cost, 1 + 2 + 3 + 4, accuracy: 1e-9)
    }

    func testEstimatedCostUsesSplitCacheRates() {
        let table = PricingTable(
            pricingByModelKey: [
                "test-model": ModelPricing(
                    inputPerMillion: 1_000_000,
                    outputPerMillion: 2_000_000,
                    cacheWritePerMillion: 3_000_000,
                    cacheReadPerMillion: 4_000_000
                )
            ],
            fallback: ModelPricing(inputPerMillion: 0, outputPerMillion: 0)
        )
        let event = TokenEvent(
            timestamp: Date(),
            source: .claudeCode,
            model: "test-model",
            inputTokens: 1,
            outputTokens: 1,
            cacheReadTokens: 1,
            cacheWriteTokens: 1,
            costUSD: 0,
            costIsEstimated: true
        )
        // Must not collapse write into read.
        XCTAssertEqual(table.estimatedCost(for: event), 1 + 2 + 3 + 4, accuracy: 1e-9)
    }
}
