import Foundation

actor UsageRepository {
    private let liveSource: CodexUsageLiveSource
    private let sessionLogSource: SessionLogUsageSource
    private let cacheStore: UsageSnapshotStoring
    private let accountInfoSource: AccountInfoSource

    init(
        liveSource: CodexUsageLiveSource,
        sessionLogSource: SessionLogUsageSource,
        cacheStore: UsageSnapshotStoring,
        accountInfoSource: AccountInfoSource
    ) {
        self.liveSource = liveSource
        self.sessionLogSource = sessionLogSource
        self.cacheStore = cacheStore
        self.accountInfoSource = accountInfoSource
    }

    func refresh() async throws -> CodexUsageSnapshot {
        let cached = try? cacheStore.load()
        do {
            let live = try await liveSource.fetchUsageSnapshot()
            try Task.checkCancellation()
            // The helper can renew the login while fetching. Read the resulting claims afterwards.
            let auth = try? accountInfoSource.loadAccountSnapshot()
            if let auth, live.account.conflicts(with: auth) {
                throw CodexUsageError.invalidResponse("account changed during refresh")
            }
            let result = enriched(live, auth: auth, previous: cached?.account)
            try? cacheStore.save(result)
            return result
        } catch {
            try Task.checkCancellation()
            let auth = try? accountInfoSource.loadAccountSnapshot()
            let cache = compatibleCache(cached, auth: auth)
            if var session = try? sessionLogSource.latestSnapshot(),
               session.lastUpdatedAt >= (cache?.lastUpdatedAt ?? .distantPast),
               session.primary != nil || session.secondary != nil || (cache?.primary == nil && cache?.secondary == nil) {
                // Session logs often omit identity. A conflicting cache is evidence that the
                // profile was reused, so never attribute anonymous usage to the new account.
                if !session.account.hasIdentity, session.account.authMode != .apikey, let auth, auth.authMode != .apikey,
                   cached == nil || cache != nil {
                    session.account = auth
                }
                if auth.map({ session.account.sameAccount(as: $0) }) ?? true {
                    let result = enriched(session, auth: auth, previous: cache?.account)
                        .withSource(.sessionLog, stale: true)
                    try? cacheStore.save(result)
                    return result
                }
            }
            if let cache { return cache }
            throw error
        }
    }

    func loadCachedSnapshot() -> CodexUsageSnapshot? {
        compatibleCache(try? cacheStore.load(), auth: try? accountInfoSource.loadAccountSnapshot())
    }

    private func compatibleCache(_ snapshot: CodexUsageSnapshot?, auth: CodexAccountSnapshot?) -> CodexUsageSnapshot? {
        guard let snapshot else { return nil }
        if let auth, !snapshot.account.sameAccount(as: auth) { return nil }
        return enriched(snapshot, auth: auth, previous: nil).withSource(.cache, stale: true)
    }

    private func enriched(
        _ reading: CodexUsageSnapshot,
        auth: CodexAccountSnapshot?,
        previous: CodexAccountSnapshot?
    ) -> CodexUsageSnapshot {
        var result = reading
        var account = reading.account
        // The CLI often returns only an email. Add the current subject before matching
        // the cache, so a different subject with the same email cannot contribute data.
        let current = auth.flatMap { account.sameAccount(as: $0) ? $0 : nil }
        account.accountID = account.accountID ?? current?.accountID
        account.email = account.email ?? current?.email
        let prior = previous.flatMap { account.sameAccount(as: $0) ? $0 : nil }
        let claims = [current, account, prior].compactMap { $0 }
        if account.authMode == .unknown {
            account.authMode = claims.first { $0.authMode != .unknown }?.authMode ?? .unknown
        }
        if account.planType == .unknown {
            account.planType = claims.first { $0.planType != .unknown }?.planType ?? .unknown
        }
        // On equal or missing check times prefer auth, then this reading, then the cache.
        let billing = claims.filter { $0.renewsAt != nil || $0.subscriptionCheckedAt != nil }.max {
            ($0.subscriptionCheckedAt ?? .distantPast) < ($1.subscriptionCheckedAt ?? .distantPast)
        }
        account.renewsAt = billing?.renewsAt
        account.subscriptionCheckedAt = billing?.subscriptionCheckedAt
        result.account = account
        return result
    }
}

private extension CodexAccountSnapshot {
    var hasIdentity: Bool {
        email?.isEmpty == false || accountID?.isEmpty == false
    }

    func conflicts(with other: Self) -> Bool {
        if authMode == .apikey || other.authMode == .apikey { return authMode != other.authMode }
        return hasIdentity && other.hasIdentity && !sameAccount(as: other)
    }

    func sameAccount(as other: Self) -> Bool {
        // Neither an auth method nor a shared profile directory identifies an API key.
        guard authMode != .apikey, other.authMode != .apikey else { return false }
        let hasSubjects = accountID?.isEmpty == false && other.accountID?.isEmpty == false
        if hasSubjects && accountID != other.accountID { return false }
        if let email, let otherEmail = other.email, !email.isEmpty, !otherEmail.isEmpty {
            return email.lowercased() == otherEmail.lowercased()
        }
        return hasSubjects
    }
}
