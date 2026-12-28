import AppKit

/// Reproducible sample accounts for --demo, README captures, and UI checks.
/// The demo uses the same views and pricing calculations as the live app.
struct DemoReadings {
    let codex: CodexUsageSnapshot
    let claude: ClaudeCodeUsageSnapshot
    let billing: BillingDetails
    let codexReport: TokenUsageReport
    let claudeReport: TokenUsageReport

    init(now: Date = Date()) {
        func quota(_ used: Int, _ minutes: Int, _ secondsUntilReset: TimeInterval) -> RateLimitWindowSnapshot {
            RateLimitWindowSnapshot(usedPercent: used, windowDurationMins: minutes,
                                    resetsAt: now.addingTimeInterval(secondsUntilReset))
        }
        billing = BillingDetails(accountEmail: "demo@example.com", organization: "Sample workspace",
                                 apiCreditBalanceUSD: Decimal(4250) / 100,
                                 renewalDate: Calendar.current.date(byAdding: .day, value: 12, to: now), checkedAt: now)
        let account = CodexAccountSnapshot(email: billing.accountEmail, authMode: .chatgpt, planType: .plus)
        codex = CodexUsageSnapshot(
            account: billing.applying(to: account),
            primary: quota(28, 300, 8_460),
            secondary: quota(44, 10_080, 293_400),
            spark: SupplementalRateLimitSnapshot(limitID: "spark", title: "5.3 Spark",
                primary: quota(12, 300, 13_320), secondary: quota(21, 10_080, 293_400)),
            source: .live, lastUpdatedAt: now, isStale: false)
        claude = ClaudeCodeUsageSnapshot(fiveHour: quota(15, 300, 13_800),
                                         sevenDay: quota(67, 10_080, 247_200),
                                         updatedAt: now, isStale: false)
        codexReport = Self.report(models: ["gpt-5.4", "gpt-5.3-codex", "gpt-5.4-mini"], offset: 0, now: now)
        claudeReport = Self.report(models: ["claude-sonnet-4-6", "claude-opus-4-6"], offset: 4, now: now)
    }

    private static func report(models: [String], offset: Int, now: Date) -> TokenUsageReport {
        let levels = [8, 13, 4, 10, 7, 15, 6, 3, 5, 11, 8, 6, 14, 9, 5, 3]
        var buckets: [TokenUsageBucket] = []
        for daysAgo in (0..<35).reversed() {
            guard let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now) else { continue }
            for (index, model) in models.enumerated() {
                let units = levels[(daysAgo + index * 3 + offset) % levels.count]
                let input = units * (offset == 0 ? 12_000 : 6_000)
                let output = units * 1_100
                let usage = TokenUsagePayload(inputTokens: input, cachedInputTokens: input * 3 / 4,
                    outputTokens: output, reasoningOutputTokens: offset == 0 ? output / 3 : 0,
                    totalTokens: input + output)
                buckets.append(TokenUsageBucket(startedAt: day, model: model, usage: usage))
            }
        }
        func summary(_ days: Int) -> TokenUsageSummary {
            var result = TokenUsageSummary.empty
            for bucket in buckets.suffix(days * models.count) {
                let counts = bucket.usage
                result.sessionCount += 1
                result.inputTokens += counts.inputTokens
                result.outputTokens += counts.outputTokens
                result.reasoningOutputTokens += counts.reasoningOutputTokens
                result.totalTokens += counts.totalTokens
                result.cachedInputTokens += counts.cachedInputTokens
                if let price = TokenPricingCatalog.builtIn.estimateCost(for: bucket) {
                    result.pricedSessionCount += 1
                    result.estimatedCostUSD += price.total
                    result.uncachedInputCostUSD += price.uncachedInput
                    result.cachedInputCostUSD += price.cachedInput
                    result.outputCostUSD += price.output
                }
            }
            return result
        }
        return TokenUsageReport(week: summary(7), month: summary(30), allTime: summary(35),
                                generatedAt: now, history: TokenUsageHistory(buckets: buckets))
    }
}

/// Captures the app's own native views. Never requests screen-recording access or reads the desktop.
@MainActor
enum DemoCapture {
    enum Failure: Error { case missingView, badLayout, noHistory, unavailable, invalidDestination }

    static func save(_ view: NSView?, to url: URL) throws {
        guard let view else { throw Failure.missingView }
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 280, bounds.height > 150 else { throw Failure.badLayout }
        guard let buffer = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw Failure.unavailable }
        view.cacheDisplay(in: bounds, to: buffer)
        // A real popover gets its backdrop from the window compositor. Draw the
        // current system surface behind the view so translucent labels keep their contrast.
        guard let canvas = NSGraphicsContext(bitmapImageRep: buffer)?.cgContext else { throw Failure.unavailable }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            canvas.saveGState()
            canvas.setBlendMode(.destinationOver)
            canvas.setFillColor(NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor)
            canvas.fill(CGRect(x: 0, y: 0, width: buffer.pixelsWide, height: buffer.pixelsHigh))
            canvas.restoreGState()
            canvas.flush()
        }
        guard let data = buffer.representation(using: .png, properties: [:]), data.count > 6_000 else {
            throw Failure.unavailable
        }
        try data.write(to: url, options: .withoutOverwriting)
    }
}
