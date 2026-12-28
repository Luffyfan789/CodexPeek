import Foundation
import Testing
@testable import CodexPeek

struct BillingTests {
    @Test func remainingPercentClampsInvalidValues() {
        for (used, left) in [(Int.min, 100), (0, 100), (24, 76), (100, 0), (Int.max, 0)] {
            let window = RateLimitWindowSnapshot(usedPercent: used, windowDurationMins: 300, resetsAt: nil)
            #expect(window.remainingPercent == left)
        }
    }

    @Test func remainingPaceTracksTimeLeftInLongWindows() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var limit = RateLimitWindowSnapshot(usedPercent: 30, windowDurationMins: 10080, resetsAt: now.addingTimeInterval(151_200))
        #expect(limit.remainingPace(now: now) == 0.25)
        limit.windowDurationMins = 1440
        #expect(limit.remainingPace(now: now) == 1)
        limit.resetsAt = now
        #expect(limit.remainingPace(now: now) == nil)
        limit.resetsAt = now.addingTimeInterval(3600)
        limit.windowDurationMins = 300
        #expect(limit.remainingPace(now: now) == nil)
    }

    @Test func acceptsValidUSDAndCalendarDaysOnly() throws {
        #expect(BillingDetails.parseBalance(" 0.00 ") == 0)
        #expect(BillingDetails.parseBalance("42.07") == Decimal(4207) / 100)
        #expect(BillingDetails.parseBalance("42.7") == Decimal(427) / 10)
        for invalid in ["", "-1", "+1", ".01", "1.", "1.234", "1,00", "2abc", "2e5", "NaN", String(repeating: "9", count: 100)] {
            #expect(BillingDetails.parseBalance(invalid) == nil)
        }
        for label in ["", "  ", "two\nlines", String(repeating: "x", count: 121)] {
            #expect(!BillingDetails.isValidOrganization(label))
        }
        let date = try #require(BillingDetails.parseDate("2028-02-29"))
        #expect(BillingDetails.dateText(date) == "2028-02-29")
        #expect(BillingDetails.dateText(nil).isEmpty)
        for invalid in ["2027-02-29", "2026-02-30", "2026-13-01", "2026-1-01", "2026-01-01Z"] {
            #expect(BillingDetails.parseDate(invalid) == nil)
        }
    }

    @Test func monthlyEstimatesStayAnchoredToTheOriginalDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var account = Self.account()
        account.renewsAt = try Self.instant("2028-01-31T12:00:00Z")
        let today = try Self.instant("2028-01-31T23:00:00Z")
        let sameDay = try #require(account.nextRenewal(now: today, calendar: calendar))
        #expect(sameDay.date == account.renewsAt)
        #expect(!sameDay.estimated)

        let february = try Self.instant("2028-02-29T22:30:00Z")
        let projected = try #require(account.nextRenewal(now: february, calendar: calendar))
        let leapDay = try Self.instant("2028-02-29T12:00:00Z")
        #expect(projected.date == leapDay)
        #expect(projected.estimated)

        let march = try Self.instant("2028-03-01T01:00:00Z")
        let marchEnd = try Self.instant("2028-03-31T12:00:00Z")
        #expect(account.nextRenewal(now: march, calendar: calendar)?.date == marchEnd)
        for plan in [CodexPlanType.free, .team, .business, .enterprise, .edu, .unknown] {
            account.planType = plan
            #expect(account.nextRenewal(now: march, calendar: calendar) == nil)
        }
    }

    @Test func manualReadingOnlyOverridesAnOlderCheckForTheSameAccount() throws {
        let details = try Self.details()
        #expect(details.formattedBalance == "$42.07")
        var account = Self.account()
        account.renewsAt = details.checkedAt.addingTimeInterval(-3600)
        account.subscriptionCheckedAt = details.checkedAt.addingTimeInterval(-60)
        let updated = details.applying(to: account)
        #expect(updated.renewsAt == details.renewalDate)
        #expect(updated.subscriptionCheckedAt == details.checkedAt)
        account.subscriptionCheckedAt = details.checkedAt.addingTimeInterval(60)
        #expect(details.applying(to: account) == account)
        account.subscriptionCheckedAt = nil
        account.email = "different@example.com"
        #expect(details.applying(to: account) == account)
    }

    @Test func localFilesArePrivateAndIndependentPerProfileAndAccount() throws {
        let manager = FileManager.default
        let root = Self.temporaryURL()
        defer { try? manager.removeItem(at: root) }
        let store = BillingDetailsStore(rootURL: root)
        let first = try Self.details()
        try store.save(first, profileID: "default")
        let files = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        #expect(files.count == 1)
        #expect(!file.lastPathComponent.contains(first.accountEmail))
        let contents = try String(contentsOf: file, encoding: .utf8)
        #expect(!contents.contains(first.accountEmail))
        #expect(contents.contains("2028-02-29"))
        let directoryMode = try manager.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
        let fileMode = try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(directoryMode == 0o700)
        #expect(fileMode == 0o600)
        #expect(store.load(profileID: "default", accountEmail: first.accountEmail.uppercased()) == first)
        #expect(store.load(profileID: "default", accountEmail: nil) == nil)
        #expect(store.load(profileID: "second", accountEmail: first.accountEmail) == nil)

        var second = first
        second.accountEmail = "second@example.com"
        second.apiCreditBalanceUSD = 0
        second.renewalDate = nil
        #expect(store.load(profileID: "default", accountEmail: second.accountEmail) == nil)
        try store.save(second, profileID: "default")
        try store.save(first, profileID: "second")
        #expect(store.load(profileID: "default", accountEmail: first.accountEmail) == first)
        try store.remove(profileID: "default", accountEmail: first.accountEmail)
        try store.remove(profileID: "default", accountEmail: first.accountEmail)
        #expect(store.load(profileID: "default", accountEmail: first.accountEmail) == nil)
        #expect(store.load(profileID: "default", accountEmail: second.accountEmail) == second)
        #expect(store.load(profileID: "second", accountEmail: first.accountEmail) == first)
    }

    @Test func rejectsPathTraversalLinksAndCorruptRecords() throws {
        let root = Self.temporaryURL()
        let manager = FileManager.default
        defer { try? manager.removeItem(at: root) }
        let store = BillingDetailsStore(rootURL: root.appendingPathComponent("records"))
        let details = try Self.details()
        for invalid in ["", "../other", "/absolute", "a/b", "a\nb"] {
            #expect(throws: (any Error).self) { try store.save(details, profileID: invalid) }
            #expect(throws: (any Error).self) { try store.remove(profileID: invalid, accountEmail: details.accountEmail) }
        }
        try store.save(details, profileID: "default")
        let files = try manager.contentsOfDirectory(at: store.rootURL, includingPropertiesForKeys: nil)
        let file = try #require(files.first)
        let target = root.appendingPathComponent("target.json")
        try manager.moveItem(at: file, to: target)
        try manager.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(store.load(profileID: "default", accountEmail: details.accountEmail) == nil)
        #expect(throws: (any Error).self) { try store.save(details, profileID: "default") }
        #expect(throws: (any Error).self) { try store.remove(profileID: "default", accountEmail: details.accountEmail) }
        #expect(manager.fileExists(atPath: target.path))
        try manager.removeItem(at: file)
        try Data("{}".utf8).write(to: file)
        #expect(store.load(profileID: "default", accountEmail: details.accountEmail) == nil)
    }

    @Test func refreshUsesClaimsWrittenDuringTheFetch() async throws {
        let url = Self.temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let payload = """
        {"email":"billing@example.com","sub":"current","https://api.openai.com/auth":{
          "chatgpt_subscription_active_until":"2028-03-01T00:00:00Z",
          "chatgpt_subscription_last_checked":"2028-02-01T12:00:00Z"}}
        """
        let encoded = Data(payload.utf8).base64EncodedString()
        let auth = Data(#"{"auth_mode":"chatgpt","tokens":{"id_token":"fixture.\#(encoded).fixture"}}"#.utf8)
        var older = Self.account()
        older.subscriptionCheckedAt = try Self.instant("2027-12-01T00:00:00Z")
        older.renewsAt = try Self.instant("2028-01-01T00:00:00Z")
        let fixture = Fixture(live: Self.reading(Self.account()), cache: Self.reading(older), onFetch: {
            try auth.write(to: url)
        })
        let repo = fixture.repository(using: AuthJSONAccountInfoSource(authURL: url))
        let result = try await repo.refresh()
        let newest = try Self.instant("2028-03-01T00:00:00Z")
        #expect(result.account.renewsAt == newest)
        #expect(result.account.accountID == "current")
        let startup = await repo.loadCachedSnapshot()
        #expect(startup?.account.renewsAt == newest)
        #expect(startup?.source == .cache)
        #expect(startup?.isStale == true)
        #expect(startup?.primary == nil)
        #expect(startup?.secondary?.remainingPercent == 85)
    }

    @Test func refusesForeignCacheAndAnonymousSessionAfterAccountSwitch() async throws {
        var previous = Self.account()
        previous.email = "old@example.com"
        let fixture = Fixture(cache: Self.reading(previous), session: Self.reading(.empty), auth: Self.account())
        let repo = fixture.repository()
        let cached = await repo.loadCachedSnapshot()
        #expect(cached == nil)
        await #expect(throws: CodexUsageError.timedOut) { _ = try await repo.refresh() }
    }

    @Test func newerTimestampFromAnotherSubjectCannotReplaceTheCurrentRenewal() async throws {
        var previous = Self.account()
        previous.accountID = "previous"
        previous.subscriptionCheckedAt = .distantFuture
        previous.renewsAt = .distantFuture
        var current = Self.account()
        current.accountID = "current"
        current.renewsAt = try Self.instant("2028-03-01T00:00:00Z")
        let repo = Fixture(live: Self.reading(Self.account()), cache: Self.reading(previous), auth: current).repository()
        let reading = try await repo.refresh()
        #expect(reading.account.accountID == current.accountID)
        #expect(reading.account.renewsAt == current.renewsAt)
    }

    @Test func sparkOnlyLogCannotReplaceANewerOrOlderGeneralCache() async throws {
        var cached = Self.reading(Self.account())
        var spark = Self.reading(.empty)
        spark.spark = SupplementalRateLimitSnapshot(limitID: "spark", title: "Spark",
                                                     primary: spark.secondary, secondary: nil)
        spark.primary = nil
        spark.secondary = nil
        for offset in [60.0, -60.0] {
            cached.lastUpdatedAt = spark.lastUpdatedAt.addingTimeInterval(offset)
            let repository = Fixture(cache: cached, session: spark, auth: Self.account()).repository()
            let result = try await repository.refresh()
            #expect(result.source == .cache)
            #expect(result.weeklyWindow?.remainingPercent == 85)
        }
    }

    private static func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private static func instant(_ string: String) throws -> Date {
        try #require(Formatters.parseISO8601(string))
    }

    private static func details() throws -> BillingDetails {
        let renewal: Date = try #require(BillingDetails.parseDate("2028-02-29"))
        return BillingDetails(
            accountEmail: "billing@example.com", organization: "Example", apiCreditBalanceUSD: Decimal(4207) / 100,
            renewalDate: renewal,
            checkedAt: try instant("2028-02-01T00:00:00Z")
        )
    }

    private static func account() -> CodexAccountSnapshot {
        CodexAccountSnapshot(email: "billing@example.com", authMode: .chatgpt, planType: .plus)
    }

    private static func reading(_ account: CodexAccountSnapshot) -> CodexUsageSnapshot {
        CodexUsageSnapshot(
            account: account,
            primary: RateLimitWindowSnapshot(usedPercent: 100, windowDurationMins: 300, resetsAt: .distantPast),
            secondary: RateLimitWindowSnapshot(usedPercent: 15, windowDurationMins: 10080, resetsAt: .distantFuture),
            source: .live, lastUpdatedAt: Date(), isStale: false
        )
    }
}

private struct Fixture: CodexUsageLiveSource, SessionLogUsageSource, UsageSnapshotStoring, AccountInfoSource {
    var live: CodexUsageSnapshot?
    var cache: CodexUsageSnapshot?
    var session: CodexUsageSnapshot?
    var auth: CodexAccountSnapshot?
    var onFetch: (@Sendable () throws -> Void)?

    func fetchUsageSnapshot() async throws -> CodexUsageSnapshot {
        try onFetch?()
        guard let live else { throw CodexUsageError.timedOut }
        return live
    }

    func latestSnapshot() -> CodexUsageSnapshot? { session }
    func load() -> CodexUsageSnapshot? { cache }
    func save(_ snapshot: CodexUsageSnapshot) {}
    func loadAccountSnapshot() -> CodexAccountSnapshot? { auth }

    func repository(using source: (any AccountInfoSource)? = nil) -> UsageRepository {
        UsageRepository(liveSource: self, sessionLogSource: self, cacheStore: self, accountInfoSource: source ?? self)
    }
}
