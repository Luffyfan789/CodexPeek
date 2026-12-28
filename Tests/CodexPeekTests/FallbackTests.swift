import Foundation
import Testing
@testable import CodexPeek

struct FallbackTests {
    private func read(_ records: String...) throws -> CodexUsageSnapshot? {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for (index, limits) in records.enumerated() {
            let line = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":\#(limits)}}"#
            let file = root.appendingPathComponent("\(index).jsonl")
            try Data(line.utf8).write(to: file)
            let modified = Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
        }
        return try CodexSessionLogUsageSource(sessionsRootURL: root).latestSnapshot()
    }

    @Test func boundsBeforeConvertingUntrustedNumbers() throws {
        let reading = try #require(try read(#"{"primary":{"used_percent":1e30,"resets_at":1e30},"secondary":{"used_percent":-1e30,"resets_at":-1}}"#))
        #expect(reading.primary?.remainingPercent == 0)
        #expect(reading.secondary?.remainingPercent == 100)
        #expect(reading.primary?.resetsAt == nil)
        #expect(reading.secondary?.resetsAt == nil)
        #expect(RateLimitWindowSnapshot.resetDate(Double(Int64.max)) == nil)
        #expect(RateLimitWindowSnapshot.resetDate(.nan) == nil)
        #expect(RateLimitWindowSnapshot.resetDate(1_800_000_000)?.timeIntervalSince1970 == 1_800_000_000)
        let corrupt = Date(timeIntervalSince1970: 1e30)
        #expect(UIFormatters.usageResetCountdownString(from: corrupt) == "Reset time unavailable")
        #expect(UIFormatters.shortResetCountdownString(from: corrupt) == "Reset time unavailable")
    }

    @Test func sparkNeverReplacesGeneralAllowance() throws {
        let spark = #"{"limit_id":"codex_bengalfox","primary":{"used_percent":0},"secondary":{"used_percent":87}}"#
        let reading = try #require(try read(spark))
        #expect(reading.primary == nil)
        #expect(reading.secondary == nil)
        #expect(reading.spark?.primary?.remainingPercent == 100)
        #expect(reading.spark?.secondary?.remainingPercent == 13)
        let older = try #require(try read(#"{"limit_id":"codex","primary":{"used_percent":88}}"#, spark))
        #expect(older.primary?.remainingPercent == 12)
        #expect(try read(#"{"limit_id":"unrelated","primary":{"used_percent":0}}"#) == nil)
    }

    @Test func liveSparkResultsCannotBeUsedAsGeneralQuota() throws {
        let payload = #"{"rateLimits":{"limitId":"codex_bengalfox","primary":{"usedPercent":13}}}"#
        let response = try JSONDecoder().decode(AppServerRateLimitsResponse.self, from: Data(payload.utf8))
        #expect(AppServerRateLimitSelector.selectCodexSnapshot(from: response).primary == nil)
        #expect(AppServerRateLimitSelector.selectSparkSnapshot(from: response)?.primary?.usedPercent == 13)
        let partial = #"{"rateLimits":{"limitId":"codex","primary":{"usedPercent":98}},"rateLimitsByLimitId":{"codex_bengalfox":{"primary":{"usedPercent":13}}}}"#
        let mixed = try JSONDecoder().decode(AppServerRateLimitsResponse.self, from: Data(partial.utf8))
        #expect(AppServerRateLimitSelector.selectCodexSnapshot(from: mixed).primary?.usedPercent == 98)
        #expect(AppServerRateLimitSelector.selectSparkSnapshot(from: mixed)?.primary?.usedPercent == 13)
    }

    @Test func nullableEmailStillIndicatesASignedInAccount() throws {
        let data = Data(#"{"account":{"type":"chatgpt","email":null,"planType":"promax"}}"#.utf8)
        let reply = try JSONDecoder().decode(AppServerAccountReadResponse.self, from: data)
        #expect(reply.account == .chatgpt(email: nil, planType: .promax))
        #expect(CodexPlanType.promax.listPriceUSD == nil)
    }

    @Test func readOnlyLimitsSkipCreditDetailsAndRespectLiveRestrictions() throws {
        let data = try AppServerRequestBuilder.rateLimitsReadData()
        let request = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let params = try #require(request?["params"] as? [String: Bool])
        #expect(request?["method"] as? String == "account/rateLimits/read")
        #expect(params == ["excludeResetCreditDetails": true])
        let payload = #"{"ordinaryUsageAllowed":false,"rateLimits":{"primary":{"usedPercent":30}}}"#
        let response = try JSONDecoder().decode(AppServerRateLimitsResponse.self, from: Data(payload.utf8))
        var reading = DemoReadings().codex
        #expect(!reading.hasLiveRestriction)
        reading.ordinaryUsageAllowed = response.ordinaryUsageAllowed
        #expect(reading.hasLiveRestriction)
        #expect(!reading.withSource(.cache, stale: true).hasLiveRestriction)
        #expect(reading.withSource(.sessionLog, stale: true).ordinaryUsageAllowed == nil)
    }

    @Test func estimatesKeepCentsWhenThereIsRoom() {
        #expect(UIFormatters.costString(Decimal(1360) / 100) == "$13.60")
        #expect(UIFormatters.costString(Decimal(12) / 100) == "$0.12")
        #expect(UIFormatters.costString(Decimal(148)) == "$148")
    }

    @Test func neverDisplaysRawHelperErrors() {
        for error in [CodexUsageError.processFailed("demo@example.com"), .invalidResponse("demo@example.com"),
                      .processFailed("demo@example.com node: not found")] {
            #expect(!CodexUsageError.refreshMessage(for: error).contains("demo@example.com"))
        }
        #expect(CodexUsageError.refreshMessage(for: CodexUsageError.codexExecutableNotFound) ==
                CodexUsageError.codexExecutableNotFound.localizedDescription)
    }
}
