import XCTest
@testable import TokcatKit

final class ProviderAttributionTests: XCTestCase {
    func testKnownIDBeatsEarlierLookalikeForLiveAndHistoricalMatching() throws {
        let date = Date(timeIntervalSince1970: 100)
        let unnamed = TokenEvent(rowID: 1, timestamp: date, source: .codexCLI, model: "gpt-5",
                                 inputTokens: 123, outputTokens: 45, costUSD: 0.001)
        var named = unnamed
        named.rowID = 2
        named.requestId = "expected"
        let observation = ProviderAttribution.ProxyObservation(
            requestId: "session:expected", normalizedRequestId: "expected", providerId: "upstream",
            providerDisplayName: "Upstream", appType: "codex", source: .codexCLI, model: "gpt-5",
            timestamp: date, inputTokens: 123, outputTokens: 45, costUSD: 0.42, costIsEstimated: false)
        let attribution = ProviderAttribution(proxyObservations: [observation])
        for batch in [[unnamed, named], [named, unnamed]] {
            for result in [attribution.resolve(batch), attribution.enrichAgentEvents(batch).events] {
                XCTAssertEqual(result.filter { $0.normalizedRequestId == "expected" }.map(\.rowID), [2])
                XCTAssertEqual(result.first { $0.rowID == 2 }?.costUSD, 0.42)
                XCTAssertEqual(result.first { $0.rowID == 1 }?.costIsEstimated, true)
            }
        }
    }

    func testIndexedMatchDeclinesAmbiguityAndChecksCacheSplitAndTimeWindow() {
        let date = Date(timeIntervalSince1970: 1000)
        let native = TokenEvent(timestamp: date, source: .codexCLI, model: "gpt-5",
                                inputTokens: 1, outputTokens: 2, cacheReadTokens: 3, costUSD: 0.01)
        func proxy(_ id: String, _ seconds: TimeInterval, read: Int = 3) -> TokenEvent {
            var copy = native
            copy.timestamp.addTimeInterval(seconds)
            copy.dataOrigin = .ccSwitchProxy
            copy.requestId = id
            copy.cacheReadTokens = read
            copy.cacheWriteTokens = 3 - read
            return copy
        }
        let rows = [native, proxy("first", -120), proxy("late", 121), proxy("cache", 0, read: 2)]
        let attribution = ProviderAttribution()
        let result = attribution.resolve(rows)
        XCTAssertEqual(result.first { $0.dataOrigin == .agent }?.requestId, "first")
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(attribution.resolve(rows + [proxy("second", 120)]).count, 5)
    }

    func testRequestIdJoinFillsProviderAndDropsProxyDuplicate() {
        let agent = TokenEvent(
            timestamp: Date(timeIntervalSince1970: 1_000),
            source: .claudeCode,
            model: "gpt-5.6-sol",
            requestId: "chatcmpl-abc",
            inputTokens: 100,
            outputTokens: 20,
            cachedTokens: 0,
            costUSD: 0.01,
            costIsEstimated: true,
            dataOrigin: .agent
        )
        let proxy = TokenEvent(
            timestamp: Date(timeIntervalSince1970: 1_001),
            source: .claudeCode,
            model: "gpt-5.6-sol",
            provider: "botcf_chatgpt",
            providerId: "prov-botcf",
            requestId: "session:chatcmpl-abc",
            inputTokens: 100,
            outputTokens: 20,
            cachedTokens: 0,
            costUSD: 0.42,
            costIsEstimated: false,
            dataOrigin: .ccSwitchProxy
        )

        let resolved = ProviderAttribution().resolve([agent, proxy])
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved[0].dataOrigin, .agent)
        XCTAssertEqual(resolved[0].provider, "botcf_chatgpt")
        XCTAssertEqual(resolved[0].providerId, "prov-botcf")
        XCTAssertEqual(resolved[0].costUSD, 0.42, accuracy: 0.0001)
        XCTAssertEqual(resolved[0].costIsEstimated, false)
        XCTAssertEqual(resolved[0].normalizedRequestId, "chatcmpl-abc")
    }

    func testFuzzyMatchWhenRequestIdMissing() {
        let agent = TokenEvent(
            timestamp: Date(timeIntervalSince1970: 2_000),
            source: .claudeCode,
            model: "claude-haiku-4-5",
            inputTokens: 500,
            outputTokens: 40,
            cachedTokens: 0,
            costUSD: 0.01,
            dataOrigin: .agent
        )
        let obs = ProviderAttribution.ProxyObservation(
            requestId: "session:chatcmpl-xyz",
            normalizedRequestId: "chatcmpl-xyz",
            providerId: "prov-botcf",
            providerDisplayName: "botcf_chatgpt",
            appType: "claude-desktop",
            source: .claudeCode,
            model: "gpt-5.6-sol",
            timestamp: Date(timeIntervalSince1970: 2_002),
            inputTokens: 500,
            outputTokens: 40,
            cachedTokens: 0,
            costUSD: 0.2,
            costIsEstimated: false,
            costMultiplier: 1,
            latencyMs: 1000
        )
        let attribution = ProviderAttribution(proxyObservations: [obs])
        let resolved = attribution.resolve([agent])
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved[0].provider, "botcf_chatgpt")
        XCTAssertEqual(resolved[0].providerId, "prov-botcf")
        XCTAssertEqual(resolved[0].requestId, "session:chatcmpl-xyz")
    }

    func testCurrentProviderFallback() {
        let agent = TokenEvent(
            timestamp: Date(),
            source: .codexCLI,
            model: "grok-4.5",
            inputTokens: 10,
            outputTokens: 1,
            cachedTokens: 0,
            costUSD: 0,
            dataOrigin: .agent
        )
        let info = ProviderAttribution.ProviderInfo(
            id: "p1",
            name: "botcf_grok",
            displayName: "botcf_grok",
            appType: "codex",
            costMultiplier: 1,
            isCurrent: true
        )
        let attribution = ProviderAttribution(providersByAppType: ["codex": [info]])
        let resolved = attribution.resolve([agent])
        XCTAssertEqual(resolved[0].provider, "botcf_grok")
        XCTAssertEqual(resolved[0].providerId, "p1")
    }

    func testProxyOnlyTrafficKept() {
        let proxy = TokenEvent(
            timestamp: Date(),
            source: .claudeCode,
            model: "gpt-5.6-sol",
            provider: "OpenRouter · aggregator",
            providerId: "or1",
            requestId: "session:only-proxy",
            inputTokens: 11,
            outputTokens: 2,
            cachedTokens: 0,
            costUSD: 0.01,
            costIsEstimated: false,
            dataOrigin: .ccSwitchProxy
        )
        let resolved = ProviderAttribution().resolve([proxy])
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved[0].dataOrigin, .ccSwitchProxy)
        XCTAssertEqual(resolved[0].provider, "OpenRouter · aggregator")
    }

    func testNormalizeRequestIdStripsSessionPrefix() {
        XCTAssertEqual(TokenEvent.normalizeRequestId("session:chatcmpl-1"), "chatcmpl-1")
        XCTAssertEqual(TokenEvent.normalizeRequestId("chatcmpl-1"), "chatcmpl-1")
    }
}
