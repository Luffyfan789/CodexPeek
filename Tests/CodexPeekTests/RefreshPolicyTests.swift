import Foundation
import Testing
@testable import CodexPeek

struct RefreshPolicyTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func manualRefreshRestartsTheFiveMinuteWindow() {
        var policy = RefreshPolicy()
        #expect(RefreshPolicy.interval == 300)
        #expect(policy.start(reason: "startup", forced: false, now: start) == true)
        #expect(policy.finish() == nil)
        #expect(policy.start(reason: "timer", forced: false, now: start.addingTimeInterval(299)) == false)
        #expect(policy.start(reason: "manual", forced: true, now: start.addingTimeInterval(299)) == true)
        #expect(policy.finish() == nil)
        #expect(policy.start(reason: "timer", forced: false, now: start.addingTimeInterval(300)) == false)
        #expect(policy.start(reason: "timer", forced: false, now: start.addingTimeInterval(599)) == true)
    }

    @Test func oneFollowUpPerBurstWithoutQueuedTimerRequests() {
        var policy = RefreshPolicy()
        #expect(policy.start(reason: "timer", forced: false, now: start) == true)
        #expect(policy.start(reason: "manual", forced: true, now: start) == false)
        #expect(policy.start(reason: "switch", forced: true, now: start) == false)
        #expect(policy.start(reason: "timer", forced: false, now: start) == false)
        #expect(policy.finish() == "switch")
        #expect(!policy.inFlight)
        #expect(policy.start(reason: "switch", forced: true, now: start) == true)
        #expect(policy.start(reason: "timer", forced: false, now: start) == false)
        #expect(policy.finish() == nil)
    }

    @Test func disablingProviderClearsQueuedWork() {
        var policy = RefreshPolicy()
        #expect(policy.start(reason: "timer", forced: false, now: start) == true)
        #expect(policy.start(reason: "manual", forced: true, now: start) == false)
        policy.cancelPending()
        #expect(policy.finish() == nil)
        #expect(policy.start(reason: "startup", forced: false, now: start) == true)
    }

    @Test func movingClockBackwardsDoesNotBlockRefresh() {
        var policy = RefreshPolicy()
        #expect(policy.start(reason: "timer", forced: false, now: start) == true)
        #expect(policy.finish() == nil)
        #expect(policy.start(reason: "timer", forced: false, now: start.addingTimeInterval(-3_600)) == true)
    }

    @Test @MainActor func providerDefaultsAndOrdering() {
        let model = PopoverViewModel()
        model.ensureValidTab()
        #expect(model.enabledProviders == [.codex])
        #expect(model.selectedTab == .provider(.codex))
        #expect(!model.priceUpdatesEnabled && !model.showAccountEmail)
        model.claudeEnabled = true
        model.primaryProvider = .claude
        #expect(model.enabledProviders == [.claude, .codex])
        model.codexEnabled = false
        model.ensureValidTab()
        #expect(model.selectedTab == .provider(.claude))
    }

    @Test func demoHistoryMatchesVisibleTokenTotals() throws {
        let demo = DemoReadings(now: start)
        #expect(demo.codex.sessionWindow?.remainingPercent == 72)
        #expect(demo.codex.weeklyWindow?.remainingPercent == 56)
        #expect(demo.claude.fiveHour?.remainingPercent == 85)
        #expect(demo.billing.formattedBalance == "$42.50")
        let inputs = HistoryInputs(codex: demo.codexReport, claude: demo.claudeReport)
        let content = HistoryContent.make(inputs: inputs, provider: .all, range: .week, now: start, catalog: .builtIn)
        guard case let .ready(summary) = content else {
            Issue.record("Fixture failed to produce a dashboard")
            return
        }
        #expect(summary.days.count == 7)
        #expect(summary.tokens == demo.codexReport.week.totalTokens + demo.claudeReport.week.totalTokens)
        let total = demo.codexReport.week.estimatedCostUSD + demo.claudeReport.week.estimatedCostUSD
        #expect(abs(summary.spend - NSDecimalNumber(decimal: total).doubleValue) < 0.001)
    }
}
