import Foundation
import Testing
@testable import CodexBarCore

struct CodexSolHistoricalPricingTests {
    @Test(arguments: ["gpt-5.6-sol", "gpt-5.6"], [100, 272_001])
    func `Sol keeps historical rates before its August repricing`(
        model: String, input: Int) throws
    {
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {"openai":{"id":"openai","models":{"gpt-5.6-sol":{
          "id":"gpt-5.6-sol","cost":{"input":4,"cache_read":0.4,"cache_write":5,"output":20}
        }}}}
        """#.utf8))
        let cutoff = try #require(ISO8601DateParser.parse("2026-08-21T00:00:00Z"))
        for sourceCatalog in [catalog, ModelsDevCatalog(providers: [:])] {
            let resolvers: [CostUsagePricing.CodexResolver?] = [nil, .init(catalog: sourceCatalog)]
            for resolver in resolvers {
                for (date, historical) in [(cutoff.addingTimeInterval(-1), true), (cutoff, false)] {
                    let longContext = input > 272_000
                    let inputRate = historical ? (longContext ? 10.0 : 5) : (longContext ? 8.0 : 4)
                    let outputRate = historical ? (longContext ? 45.0 : 30) : (longContext ? 30.0 : 20)
                    let expected = (Double(input - 30) * inputRate + inputRate + 25 * inputRate + 5 * outputRate)
                        / 1_000_000
                    let standard = try #require(CostUsagePricing.codexCostUSD(
                        model: model,
                        inputTokens: input,
                        cachedInputTokens: 10,
                        outputTokens: 5,
                        cacheWriteInputTokens: 20,
                        pricingDate: date,
                        modelsDevCatalog: sourceCatalog,
                        pricingResolver: resolver))
                    #expect(abs(standard - expected) < 1e-12)
                    let fast = CostUsagePricing.codexPriorityCostUSD(
                        model: model,
                        inputTokens: input,
                        cachedInputTokens: 10,
                        cacheWriteInputTokens: 20,
                        outputTokens: 5,
                        pricingDate: date,
                        modelsDevCatalog: sourceCatalog,
                        pricingResolver: resolver)
                    if longContext {
                        #expect(fast == nil)
                    } else {
                        let fast = try #require(fast)
                        #expect(abs(fast - expected * 2) < 1e-12)
                    }
                }
            }
        }
        #expect(CostUsagePricing.codexCostUSD(
            model: "fixture-unknown-model",
            inputTokens: input,
            cachedInputTokens: 0,
            outputTokens: 5,
            modelsDevCatalog: catalog) == nil)
    }

    /// Without a downloaded price list, and with one, a day of the promotion keeps its price and a later one does not.
    @Test
    func `the Sol promotion ends the day after its last promised day`() throws {
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {"openai":{"id":"openai","models":{"gpt-5.6-sol":{
          "id":"gpt-5.6-sol","cost":{"input":5,"cache_read":0.5,"cache_write":6.25,"output":30}
        }}}}
        """#.utf8))
        let end = try #require(ISO8601DateParser.parse("2026-11-22T00:00:00Z"))
        for source in [catalog, ModelsDevCatalog(providers: [:])] {
            for (date, expected) in [(end.addingTimeInterval(-1), 2.4), (end, 3.5), (nil, 3.5)] as [(Date?, Double)] {
                let cost = try #require(CostUsagePricing.codexCostUSD(
                    model: "gpt-5.6-sol",
                    inputTokens: 100_000,
                    cachedInputTokens: 0,
                    outputTokens: 100_000,
                    pricingDate: date,
                    modelsDevCatalog: source))
                #expect(abs(cost - expected) < 1e-9)
            }
        }
    }

    @Test(arguments: [(100_000, 0.4), (300_000, 2.4)])
    func `GPT-6 Sol Fast costs twice its Standard price, long prompts too`(input: Int, expected: Double) throws {
        let cost = try #require(CostUsagePricing.codexPriorityCostUSD(
            model: "gpt-6-sol",
            inputTokens: input,
            cachedInputTokens: 0,
            outputTokens: 0,
            modelsDevCatalog: ModelsDevCatalog(providers: [:])))
        #expect(abs(cost - expected) < 1e-9)
    }

    /// The two apps share the saved costs, and a different fingerprint makes each one read all history again.
    @Test
    func `the corrected prices keep the fingerprint of CodexBar 0_87_0`() throws {
        let lines = CostUsagePricing.codexBuiltInPricingFingerprint().split(separator: "\n")
        func line(_ model: String) throws -> [Substring] {
            try #require(lines.first { $0.hasPrefix("model=\(model)|") }).split(separator: "|")
        }
        let sol = try line("gpt-5.6-sol")
        #expect(sol[1...4].map { Double($0) } == [4e-6, 2e-5, 4e-7, 5e-6])
        #expect(sol[7...10].map { Double($0) } == [8e-6, 3e-5, 8e-7, 1e-5])
        #expect(sol.suffix(2) == ["2", "fastLongContext=false"])
        #expect(try line("gpt-6-sol").suffix(2) == ["nil", "fastLongContext=false"])
    }
}
