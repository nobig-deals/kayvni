import Foundation
import Testing
@testable import NodCore

@Test func pricesFollowTheListAndHaikuLongPromptTier() throws {
    // Opus 5.5: 1M input 4 USD, 1M output 20, 1M cache write 5, 1M cache read 0.20.
    let opus = UsageEvent(model: "claude-opus-5-5", purpose: "triage", inputTokens: 1_000_000, outputTokens: 1_000_000,
                          cacheWriteTokens: 1_000_000, cacheReadTokens: 1_000_000)
    #expect(abs(try #require(Pricing.cost(opus)) - 29.2) < 1e-9)
    // Haiku 5.5 is charged at the higher rate once the whole prompt passes 100,000 tokens.
    let short = UsageEvent(model: "claude-haiku-5-5", purpose: "triage", inputTokens: 90_000, outputTokens: 0)
    let long = UsageEvent(model: "claude-haiku-5-5", purpose: "triage", inputTokens: 90_000, outputTokens: 0, cacheReadTokens: 20_000)
    #expect(abs(try #require(Pricing.cost(short)) - 0.009) < 1e-12)
    let longExpected: Double = (90_000.0 * 0.50 + 20_000.0 * 0.05) / 1_000_000
    #expect(abs(try #require(Pricing.cost(long)) - longExpected) < 1e-12)
    #expect(Pricing.cost(UsageEvent(model: "claude-unknown-9", purpose: "triage", inputTokens: 1, outputTokens: 1)) == nil)
}

@Test func usageIsSummedByPeriodPurposeModelAndDay() throws {
    let store = try Store()
    let noon = Int64(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!.timeIntervalSince1970)
    try store.recordUsage(UsageEvent(date: noon, model: "claude-opus-5-5", purpose: "triage", inputTokens: 1_000, outputTokens: 500, cacheReadTokens: 9_000))
    try store.recordUsage(UsageEvent(date: noon + 60, model: "claude-opus-5-5", purpose: "person", inputTokens: 2_000, outputTokens: 400))
    try store.recordUsage(UsageEvent(date: noon - 86_400, model: "claude-unknown-9", purpose: "triage", inputTokens: 10, outputTokens: 10))

    let today = try store.usage(from: noon - 3_600, to: noon + 3_600)
    #expect(today.requests == 2)
    #expect(today.totalTokens == 1_000 + 500 + 9_000 + 2_000 + 400)
    let micro: Double = 1_000.0 * 4 + 500.0 * 20 + 9_000.0 * 0.20 + 2_000.0 * 4 + 400.0 * 20
    #expect(abs(today.cost - micro / 1_000_000) < 1e-12)
    #expect(today.unpriced == 0)

    let all = try store.usage(from: 0, to: noon + 3_600)
    #expect(all.requests == 3 && all.unpriced == 1)
    #expect(Set(try store.usageByPurpose(from: 0, to: noon + 3_600).map(\.purpose)) == ["triage", "person"])
    #expect(try store.usageByModel(from: 0, to: noon + 3_600).first?.model == "claude-opus-5-5")
    #expect(try store.usageByDay(from: 0, to: noon + 3_600).count == 2)
}
