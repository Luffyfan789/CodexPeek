import Darwin
import Foundation

enum AccountProfileKind: String, Codable, Equatable {
    case systemDefault
    case managed
}

struct AccountProfile: Codable, Equatable {
    var id: String
    var name: String?
    var homePath: String
    var kind: AccountProfileKind

    /// Keep each managed CLI session in its own CODEX_HOME, including login.
    var codexConfigurationArguments: [String] {
        kind == .managed ? ["-c", #"cli_auth_credentials_store="file""#] : []
    }

    var homeURL: URL {
        URL(fileURLWithPath: homePath)
    }

    var authURL: URL {
        homeURL.appendingPathComponent("auth.json")
    }

    var sessionsURL: URL {
        homeURL.appendingPathComponent("sessions", isDirectory: true)
    }

    var displayName: String {
        if let name, !name.isEmpty {
            return name
        }

        switch kind {
        case .systemDefault:
            return "Default Account"
        case .managed:
            return "Account \(shortIdentifier)"
        }
    }

    private var shortIdentifier: String {
        String(id.prefix(6)).uppercased()
    }
}

struct AccountProfilesState: Codable, Equatable {
    var profiles: [AccountProfile]
    var activeProfileID: String

    func activeProfile() -> AccountProfile? {
        profiles.first { $0.id == activeProfileID }
    }
}

enum DuplicateProfileRecovery {
    static func keeper(
        for profile: AccountProfile,
        snapshot: CodexAccountSnapshot,
        in state: AccountProfilesState,
        snapshotsByProfileID: [String: CodexAccountSnapshot],
        pendingCreatedProfileIDs: Set<String> = []
    ) -> AccountProfile? {
        state.profiles
            .filter { $0.id != profile.id }
            .filter { otherProfile in
                guard let otherSnapshot = snapshotsByProfileID[otherProfile.id] else {
                    return false
                }
                return otherSnapshot.matchesIdentity(of: snapshot)
            }
            .sorted { lhs, rhs in
                if lhs.kind != rhs.kind {
                    return lhs.kind == .systemDefault
                }
                let lhsWasNew = pendingCreatedProfileIDs.contains(lhs.id)
                let rhsWasNew = pendingCreatedProfileIDs.contains(rhs.id)
                if lhsWasNew != rhsWasNew {
                    return !lhsWasNew
                }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
            .first
    }

    static func candidateProfiles(
        from state: AccountProfilesState,
        activeProfile: AccountProfile,
        snapshotsByProfileID: [String: CodexAccountSnapshot]
    ) -> [AccountProfile] {
        guard activeProfile.kind == .managed,
              let activeSnapshot = snapshotsByProfileID[activeProfile.id],
              activeSnapshot.isSignedIn else {
            return []
        }

        return state.profiles
            .filter { $0.id != activeProfile.id }
            .filter { profile in
                guard let snapshot = snapshotsByProfileID[profile.id] else {
                    return false
                }
                return snapshot.matchesIdentity(of: activeSnapshot)
            }
            .sorted { lhs, rhs in
                if lhs.kind != rhs.kind {
                    return lhs.kind == .systemDefault
                }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
    }
}

final class AccountProfileStore: @unchecked Sendable {
    static let defaultProfileID = "default"

    private let stateURL: URL
    private let managedProfilesRootURL: URL
    private let fileManager: FileManager

    init(
        stateURL: URL = AccountProfileStore.defaultStateURL(),
        managedProfilesRootURL: URL = AccountProfileStore.defaultManagedProfilesRootURL(),
        fileManager: FileManager = .default
    ) {
        self.stateURL = stateURL
        self.managedProfilesRootURL = managedProfilesRootURL
        self.fileManager = fileManager
    }

    func loadState() throws -> AccountProfilesState {
        try PrivateStorage.directory(stateURL.deletingLastPathComponent())
        try PrivateStorage.directory(managedProfilesRootURL)
        let state: AccountProfilesState
        if try PrivateStorage.protectFileIfPresent(stateURL) {
            let data = try Data(contentsOf: stateURL)
            do {
                state = try JSONDecoder().decode(AccountProfilesState.self, from: data)
            } catch is DecodingError {
                // Preserve malformed input. Permission and I/O failures must not reset the store.
                let quarantine = stateURL.deletingLastPathComponent()
                    .appendingPathComponent("\(stateURL.lastPathComponent).bad-\(UUID().uuidString)")
                try fileManager.moveItem(at: stateURL, to: quarantine)
                let clean = bootstrapState()
                try saveState(clean)
                return clean
            }
        } else {
            let clean = bootstrapState()
            try saveState(clean)
            return clean
        }
        let normalizedState = try normalized(state)
        if normalizedState != state { try saveState(normalizedState) }
        return normalizedState
    }

    func setActiveProfileID(_ profileID: String) throws -> AccountProfilesState {
        var state = try loadState()
        guard state.profiles.contains(where: { $0.id == profileID }) else {
            throw CodexUsageError.invalidResponse("unknown account profile")
        }

        state.activeProfileID = profileID
        try saveState(state)
        return state
    }

    func createManagedProfile(name: String? = nil, activate: Bool) throws -> AccountProfilesState {
        var state = try loadState()
        let profileID = UUID().uuidString.lowercased()
        let profileRootURL = managedProfileHomeURL(profileID: profileID)

        try fileManager.createDirectory(at: profileRootURL, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])

        let profile = AccountProfile(
            id: profileID,
            name: name,
            homePath: profileRootURL.path,
            kind: .managed
        )

        state.profiles.append(profile)
        if activate {
            state.activeProfileID = profileID
        }

        try saveState(state)
        return state
    }

    func renameProfile(id profileID: String, name: String?) throws -> AccountProfilesState {
        var state = try loadState()
        guard let index = state.profiles.firstIndex(where: { $0.id == profileID }) else {
            throw CodexUsageError.invalidResponse("unknown account profile")
        }

        guard state.profiles[index].kind == .managed else {
            return state
        }

        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.profiles[index].name = trimmedName?.isEmpty == false ? trimmedName : nil
        try saveState(state)
        return state
    }

    func deleteManagedProfile(id profileID: String) throws -> AccountProfilesState {
        var state = try loadState()
        guard let index = state.profiles.firstIndex(where: { $0.id == profileID }) else {
            throw CodexUsageError.invalidResponse("unknown account profile")
        }

        let profile = state.profiles[index]
        guard profile.kind == .managed else {
            throw CodexUsageError.invalidResponse("default account cannot be removed")
        }

        // Only operate on the direct UUID child derived from this store's root.
        let profileHomeURL = managedProfileHomeURL(profileID: profile.id)
        try PrivateStorage.checkDirectoryPath(profileHomeURL)
        let tombstoneURL = managedProfilesRootURL
            .appendingPathComponent(".deleted-\(UUID().uuidString)", isDirectory: true)
        var movedProfileURL: URL?
        if fileManager.fileExists(atPath: profileHomeURL.path) {
            try fileManager.moveItem(at: profileHomeURL, to: tombstoneURL)
            movedProfileURL = tombstoneURL
        }

        state.profiles.remove(at: index)
        if state.activeProfileID == profileID {
            state.activeProfileID = Self.defaultProfileID
        }

        do {
            try saveState(state)
        } catch {
            if let movedProfileURL {
                try? fileManager.moveItem(at: movedProfileURL, to: profileHomeURL)
            }
            throw error
        }

        if let movedProfileURL, fileManager.fileExists(atPath: movedProfileURL.path) {
            try fileManager.removeItem(at: movedProfileURL)
        }
        return try loadState()
    }

    private func saveState(_ state: AccountProfilesState) throws {
        try PrivateStorage.directory(stateURL.deletingLastPathComponent())
        _ = try PrivateStorage.protectFileIfPresent(stateURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: stateURL, options: .atomic)
        guard try PrivateStorage.protectFileIfPresent(stateURL) else {
            throw CodexUsageError.cacheUnavailable
        }
    }

    private func bootstrapState() -> AccountProfilesState {
        AccountProfilesState(profiles: [Self.defaultProfile()], activeProfileID: Self.defaultProfileID)
    }

    private func normalized(_ state: AccountProfilesState) throws -> AccountProfilesState {
        var seen = Set<String>()
        var managed = [AccountProfile]()
        for profile in state.profiles where profile.kind == .managed {
            guard let uuid = UUID(uuidString: profile.id) else { continue }
            let id = uuid.uuidString.lowercased()
            guard id == profile.id.lowercased(), seen.insert(id).inserted else { continue }
            // Never trust persisted home paths, including the default profile's.
            let home = managedProfileHomeURL(profileID: id)
            try PrivateStorage.validateManagedDirectory(home, mustExist: false)
            managed.append(AccountProfile(id: id, name: profile.name, homePath: home.path, kind: .managed))
        }
        managed.sort {
            let order = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let active = state.activeProfileID.lowercased()
        return AccountProfilesState(
            profiles: [Self.defaultProfile()] + managed,
            activeProfileID: seen.contains(active) ? active : Self.defaultProfileID
        )
    }

    private func managedProfileHomeURL(profileID: String) -> URL {
        managedProfilesRootURL.appendingPathComponent(profileID, isDirectory: true)
    }

    static func validateLoginHome(_ profile: AccountProfile) throws {
        guard profile.kind == .managed,
              UUID(uuidString: profile.id)?.uuidString.lowercased() == profile.id,
              defaultManagedProfilesRootURL().appendingPathComponent(profile.id).path == profile.homeURL.path else {
            throw CodexUsageError.invalidResponse("Invalid managed profile location.")
        }
        try PrivateStorage.validateManagedDirectory(profile.homeURL, mustExist: true)
    }

    static func defaultProfile() -> AccountProfile {
        let home: URL
        if let fixtureRoot {
            home = fixtureRoot.appendingPathComponent(".codex", isDirectory: true)
        } else {
            home = codexHome(environment: ProcessInfo.processInfo.environment,
                             homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        }
        return AccountProfile(id: defaultProfileID, name: nil, homePath: home.path, kind: .systemDefault)
    }

    static func codexHome(environment: [String: String], homeDirectory: URL) -> URL {
        if let path = environment["CODEX_HOME"], DefaultCodexExecutableLocator.safeAbsolutePath(path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return homeDirectory.appendingPathComponent(".codex", isDirectory: true)
    }

    static func defaultStateURL() -> URL {
        baseSupportURL().appendingPathComponent("accounts.json")
    }

    static func defaultManagedProfilesRootURL() -> URL {
        baseSupportURL().appendingPathComponent("Profiles", isDirectory: true)
    }

    static func prepareSupportDirectory() throws {
        if let override = ProcessInfo.processInfo.environment["CODEXPEEK_TEST_ROOT"],
           !DefaultCodexExecutableLocator.safeAbsolutePath(override) {
            throw CodexUsageError.invalidResponse("Use an absolute test directory.")
        }
        try PrivateStorage.directory(baseSupportURL())
    }

    static func baseSupportURL() -> URL {
        let base = fixtureRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CodexPeek Community", isDirectory: true)
    }

    // One root per process keeps related fixtures together without consulting live accounts.
    private static let fixtureRoot: URL? = {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["CODEXPEEK_TEST_ROOT"],
           DefaultCodexExecutableLocator.safeAbsolutePath(override) {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let testing = CommandLine.arguments.contains("--self-test")
            || CommandLine.arguments.contains("--testing-library")
            || CommandLine.arguments.contains { $0.hasSuffix(".xctest") || $0.contains(".xctest/") }
            || ProcessInfo.processInfo.processName == "xctest"
            || environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
        guard testing else { return nil }
        return FileManager.default.temporaryDirectory.appendingPathComponent("CodexPeek-\(UUID())", isDirectory: true)
    }()
}

/// Protect the community app's storage only. Never change the default Codex home's permissions.
private enum PrivateStorage {
    static let unsafePath = CodexUsageError.invalidResponse("Unsafe account storage. Check file ownership and symbolic links.")

    private static func info(_ url: URL) throws -> stat? {
        var attributes = stat()
        if lstat(url.path, &attributes) == 0 { return attributes }
        if errno == ENOENT { return nil }
        throw unsafePath
    }

    /// Verify every component before recursive creation, including dangling symlinks.
    static func checkDirectoryPath(_ directory: URL) throws {
        guard directory.isFileURL, DefaultCodexExecutableLocator.safeAbsolutePath(directory.path) else {
            throw unsafePath
        }
        var path = URL(fileURLWithPath: "/", isDirectory: true)
        for component in directory.pathComponents.dropFirst() {
            path.appendPathComponent(component, isDirectory: true)
            // Built-in macOS aliases point into /private and are owned by the system.
            if path.path == "/var" || path.path == "/tmp" { continue }
            guard let attributes = try info(path) else { break }
            guard attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw unsafePath }
        }
    }

    static func directory(_ url: URL) throws {
        try checkDirectoryPath(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try protect(url, isDirectory: true)
    }

    static func validateManagedDirectory(_ url: URL, mustExist: Bool) throws {
        try checkDirectoryPath(url)
        guard try info(url) != nil else {
            if mustExist { throw unsafePath }
            return
        }
        try protect(url, isDirectory: true)
        _ = try protectFileIfPresent(url.appendingPathComponent("auth.json"))
        if let config = try info(url.appendingPathComponent("config.toml")),
           config.st_mode & mode_t(S_IFMT) != mode_t(S_IFREG) { throw unsafePath }
        for name in ["sessions", "archived_sessions"] {
            if let child = try info(url.appendingPathComponent(name)),
               child.st_mode & mode_t(S_IFMT) != mode_t(S_IFDIR) { throw unsafePath }
        }
    }

    static func protectFileIfPresent(_ url: URL) throws -> Bool {
        guard let file = try info(url) else { return false }
        guard file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw unsafePath }
        try protect(url, isDirectory: false)
        return true
    }

    private static func protect(_ url: URL, isDirectory: Bool) throws {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (isDirectory ? O_DIRECTORY : 0))
        guard descriptor >= 0 else { throw unsafePath }
        defer { close(descriptor) }
        var file = stat()
        guard fstat(descriptor, &file) == 0, file.st_uid == geteuid(),
              file.st_mode & mode_t(S_IFMT) == (isDirectory ? mode_t(S_IFDIR) : mode_t(S_IFREG)),
              isDirectory || file.st_nlink == 1 else { throw unsafePath }
        let mode: mode_t = isDirectory ? 0o700 : 0o600
        if file.st_mode & 0o7777 != mode, fchmod(descriptor, mode) != 0 { throw unsafePath }
    }
}
