import Darwin
import Foundation

struct ClaudeCodeUsageSnapshot: Codable, Equatable, Sendable {
    var fiveHour: RateLimitWindowSnapshot?
    var sevenDay: RateLimitWindowSnapshot?
    var updatedAt: Date
    var isStale: Bool
}

/// Decode only the display metadata from Claude Code's local profile.
enum ClaudeCodePlan {
    private struct Profile: Decodable {
        struct Account: Decodable {
            let organizationType: String?
            let organizationRateLimitTier: String?
        }
        let oauthAccount: Account?
    }

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let url = environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).appendingPathComponent(".claude.json") }
            ?? homeDirectory.appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: url),
              let account = try? JSONDecoder().decode(Profile.self, from: data).oauthAccount else { return nil }
        return name(organizationType: account.organizationType, rateLimitTier: account.organizationRateLimitTier)
    }

    static func name(organizationType: String?, rateLimitTier: String?) -> String? {
        guard let type = organizationType?.lowercased(), type.hasPrefix("claude_") else { return nil }
        let rawPlan = type.dropFirst("claude_".count)
        guard (1...32).contains(rawPlan.count), rawPlan.allSatisfy({ $0.isLetter || $0 == "_" }) else { return nil }
        let plan = rawPlan.replacingOccurrences(of: "_", with: " ").capitalized
        // A local tier such as "default_claude_max_5x" carries a useful multiplier.
        guard let multiplier = rateLimitTier?.split(separator: "_").last, multiplier.hasSuffix("x"),
              let factor = Int(multiplier.dropLast()), (1...999).contains(factor) else { return plan }
        return "\(plan) \(factor)x"
    }
}

enum ClaudeCodeStatusLine {
    private static let staleAfter: TimeInterval = 5 * 60
    /// 9999-12-31T23:59:59Z so `Int(reset.timeIntervalSince(now))` cannot trap.
    private static let maxEpoch: TimeInterval = 253_402_300_799
    private static let helperName = ".codexpeek-community-statusline"
    private static var defaultConfigDirectory: URL {
        ClaudeCodeTokenUsageSource.defaultProjectsRoot().deletingLastPathComponent()
    }

    static var cacheURL: URL {
        defaultConfigDirectory.appendingPathComponent("codexpeek-community-usage.json")
    }

    static func capture(_ data: Data, at url: URL = cacheURL, now: Date = Date()) throws -> ClaudeCodeUsageSnapshot? {
        guard let incoming = try incomingWindows(data) else { return nil }
        let previous = try? readCache(url)
        // Keep the last dated reset even when that window is omitted. This is
        // replay protection, not a reading, and does not make an omitted window visible.
        let fiveReset = [previous?.fiveHourLastReset, previous?.fiveHour?.resetsAt].compactMap { $0 }.max()
        let weekReset = [previous?.sevenDayLastReset, previous?.sevenDay?.resetsAt].compactMap { $0 }.max()
        func measured(_ offered: Cache.Window?, _ prior: Cache.Window?, knownReset: Date?) -> (Cache.Window?, Bool) {
            guard var selected = newer(offered, prior, knownReset: knownReset, now: now) else { return (nil, false) }
            let accepted = offered == selected && (selected.resetsAt.map { $0 > now } ?? true)
            // A rejected echo must keep its own observation time, even if the other
            // window was updated by the same payload.
            selected.observedAt = accepted ? now : (selected.observedAt ?? previous?.updatedAt)
            return (selected, accepted)
        }
        let (five, fiveAccepted) = measured(incoming.fiveHour, previous?.fiveHour, knownReset: fiveReset)
        let (week, weekAccepted) = measured(incoming.sevenDay, previous?.sevenDay, knownReset: weekReset)
        let stored = Cache(updatedAt: fiveAccepted || weekAccepted ? now : (previous?.updatedAt ?? now),
                           fiveHour: five, sevenDay: week,
                           fiveHourLastReset: [fiveReset, incoming.fiveHour?.resetsAt].compactMap { $0 }.max(),
                           sevenDayLastReset: [weekReset, incoming.sevenDay?.resetsAt].compactMap { $0 }.max())
        try writeCache(stored, to: url)
        return snapshot(stored, now: now)
    }

    /// Usage only grows within one reset window, so a lower reading is stale; an earlier reset means a window that already rolled over.
    private static func newer(_ incoming: Cache.Window?, _ previous: Cache.Window?, knownReset: Date?, now: Date) -> Cache.Window? {
        // An omitted window is unavailable. An expired echo does not replace a
        // valid reading, and a resetless echo cannot replace an already dated window.
        guard let incoming else { return nil }
        if let reset = incoming.resetsAt, reset <= now { return previous }
        guard let known = knownReset else { return incoming }
        guard let reset = incoming.resetsAt else { return previous }
        if reset > known.addingTimeInterval(30) { return incoming }
        if reset < known.addingTimeInterval(-30) { return previous }
        // Once the known window ends, only a later, in-date reset can start it again.
        if known <= now { return nil }
        guard let previous else { return incoming }
        return incoming.usedPercent >= previous.usedPercent ? incoming : previous
    }

    static func load(from url: URL = cacheURL, now: Date = Date()) throws -> ClaudeCodeUsageSnapshot? {
        guard let stored = try readCache(url) else { return nil }
        return snapshot(stored, now: now)
    }

    /// Only the explicit setup action calls this. Relaunches never replace a helper or rewrite settings.
    static func install(executableURL: URL, configDirectory: URL = defaultConfigDirectory) throws {
        let files = FileManager.default
        if !files.fileExists(atPath: configDirectory.path) {
            try files.createDirectory(at: configDirectory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        }
        let settingsURL = try settingsTarget(in: configDirectory)
        let helperURL = configDirectory.appendingPathComponent(helperName)
        let current = try readSettings(settingsURL)
        let command = statusCommand(helperURL: helperURL, previous: current.command)
        let helper = try Data(contentsOf: executableURL)
        guard !helper.isEmpty else { throw Failure.installFailed }
        // A different file at our reserved name must not be silently replaced.
        if try regularFileExists(helperURL), command != current.command,
           try Data(contentsOf: helperURL) != helper {
            throw Failure.installFailed
        }
        if command == current.command {
            try writePrivate(helper, to: helperURL, mode: 0o700)
            return
        }

        var root = current.root
        var status = root["statusLine"] as? [String: Any] ?? [:]
        status["type"] = "command"
        status["command"] = command
        root["statusLine"] = status
        let updated = try JSONSerialization.data(withJSONObject: root,
                                                 options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // For dotfiles symlinks the backup lives beside the real settings file, leaving the link intact.
        if let original = current.original {
            let backup = settingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.codexpeek-community-backup")
            if try !regularFileExists(backup) {
                try writePrivate(original, to: backup, replace: false)
            }
        }
        try writePrivate(helper, to: helperURL, mode: 0o700)
        guard try readSettings(settingsURL).original == current.original else { throw Failure.settingsChanged }
        try writePrivate(updated, to: settingsURL, replace: current.original != nil)
    }

    static func isInstalled(configDirectory: URL = defaultConfigDirectory) throws -> Bool {
        let helperURL = configDirectory.appendingPathComponent(helperName)
        guard try regularFileExists(helperURL),
              let command = try readSettings(settingsTarget(in: configDirectory)).command,
              isBridgeCommand(command, helperURL: helperURL) else { return false }
        return FileManager.default.isExecutableFile(atPath: helperURL.path)
    }

    private struct Cache: Codable {
        var updatedAt: Date
        var fiveHour: Window?
        var sevenDay: Window?
        var fiveHourLastReset: Date? = nil
        var sevenDayLastReset: Date? = nil
        struct Window: Codable, Equatable {
            var usedPercent: Int
            var windowDurationMins: Int
            var resetsAt: Date?
            var observedAt: Date? = nil
        }
    }

    private struct Incoming {
        var fiveHour: Cache.Window?
        var sevenDay: Cache.Window?
    }

    private struct SettingsFile {
        var root: [String: Any] = [:]
        var command: String?
        var original: Data?
    }

    private enum Failure: LocalizedError, Equatable {
        case rejected, installFailed, settingsChanged, unsafeFile
        var errorDescription: String? {
            switch self {
            case .rejected: "Claude usage data was rejected."
            case .installFailed: "Check your Claude settings and the existing status line before trying again."
            case .settingsChanged: "Claude settings changed during setup. Review your settings and try again."
            case .unsafeFile: "Setup stopped because a file is missing, linked, or not a regular file."
            }
        }
    }

    private static func incomingWindows(_ data: Data) throws -> Incoming? {
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch { throw Failure.rejected }
        guard let root = json as? [String: Any] else { throw Failure.rejected }
        guard let rawLimits = root["rate_limits"], !(rawLimits is NSNull) else { return nil }
        guard let limits = rawLimits as? [String: Any] else { throw Failure.rejected }
        let incoming = try Incoming(fiveHour: window(limits["five_hour"], minutes: 300),
                                    sevenDay: window(limits["seven_day"], minutes: 10080))
        return (incoming.fiveHour == nil && incoming.sevenDay == nil) ? nil : incoming
    }

    private static func window(_ raw: Any?, minutes: Int) throws -> Cache.Window? {
        guard let raw, !(raw is NSNull) else { return nil }
        guard let object = raw as? [String: Any] else { throw Failure.rejected }
        let resetValue = object["resets_at"]
        guard let percentValue = object["used_percentage"], !(percentValue is NSNull) else {
            if let resetValue, !(resetValue is NSNull) { _ = try epoch(resetValue) }
            return nil
        }
        return Cache.Window(
            usedPercent: try percent(percentValue),
            windowDurationMins: minutes,
            resetsAt: try epoch(resetValue)
        )
    }

    private static func percent(_ value: Any) throws -> Int {
        guard let number = finiteNumber(value), number >= 0 else { throw Failure.rejected }
        return Int(min(number, 100).rounded())
    }

    /// Missing or null is unknown. Present values must be a finite epoch through year 9999.
    private static func epoch(_ value: Any?) throws -> Date? {
        guard let value, !(value is NSNull) else { return nil }
        guard let seconds = finiteNumber(value), seconds >= 0, seconds <= maxEpoch else { throw Failure.rejected }
        return Date(timeIntervalSince1970: seconds)
    }

    private static func finiteNumber(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue.isFinite ? number.doubleValue : nil
    }

    private static func readCache(_ url: URL) throws -> Cache? {
        guard try regularFileExists(url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let cache: Cache
        do { cache = try decoder.decode(Cache.self, from: Data(contentsOf: url)) } catch { throw Failure.rejected }
        _ = try epoch(cache.updatedAt.timeIntervalSince1970)
        _ = try epoch(cache.fiveHourLastReset?.timeIntervalSince1970)
        _ = try epoch(cache.sevenDayLastReset?.timeIntervalSince1970)
        for (window, minutes) in [(cache.fiveHour, 300), (cache.sevenDay, 10080)] {
            guard let window else { continue }
            guard (0...100).contains(window.usedPercent), window.windowDurationMins == minutes else { throw Failure.rejected }
            _ = try epoch(window.resetsAt?.timeIntervalSince1970)
            _ = try epoch(window.observedAt?.timeIntervalSince1970)
        }
        return cache
    }

    private static func writeCache(_ cache: Cache, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try writePrivate(encoder.encode(cache), to: url)
    }

    private static func snapshot(_ cache: Cache, now: Date) -> ClaudeCodeUsageSnapshot? {
        func live(_ window: Cache.Window?) -> RateLimitWindowSnapshot? {
            guard let window, window.resetsAt.map({ $0 > now }) ?? true else { return nil }
            return RateLimitWindowSnapshot(usedPercent: window.usedPercent, windowDurationMins: window.windowDurationMins, resetsAt: window.resetsAt)
        }
        let five = live(cache.fiveHour)
        let seven = live(cache.sevenDay)
        guard five != nil || seven != nil else { return nil }
        // The single summary timestamp is the oldest displayed window's reading.
        // Legacy caches without per-window observations retain their prior timestamp.
        let measuredAt = [
            five == nil ? nil : (cache.fiveHour?.observedAt ?? cache.updatedAt),
            seven == nil ? nil : (cache.sevenDay?.observedAt ?? cache.updatedAt)
        ].compactMap { $0 }.min() ?? cache.updatedAt
        return ClaudeCodeUsageSnapshot(
            fiveHour: five,
            sevenDay: seven,
            updatedAt: measuredAt,
            isStale: !(0..<staleAfter).contains(now.timeIntervalSince(measuredAt))
        )
    }

    private static func settingsTarget(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("settings.json")
        // Only settings.json may be an intentional dotfiles symlink. A broken link must not be replaced.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            let target = url.resolvingSymlinksInPath()
            guard try regularFileExists(target) else { throw Failure.unsafeFile }
            return target
        }
        return url
    }

    private static func readSettings(_ url: URL) throws -> SettingsFile {
        guard try regularFileExists(url) else { return SettingsFile() }
        let data = try Data(contentsOf: url)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.installFailed
        }
        guard let rawStatus = root["statusLine"], !(rawStatus is NSNull) else {
            return SettingsFile(root: root, command: nil, original: data)
        }
        guard let status = rawStatus as? [String: Any] else { throw Failure.installFailed }
        if let type = status["type"], !(type is NSNull), (type as? String) != "command" { throw Failure.installFailed }
        guard let rawCommand = status["command"], !(rawCommand is NSNull) else {
            return SettingsFile(root: root, command: nil, original: data)
        }
        guard let command = rawCommand as? String, !command.utf8.contains(0) else { throw Failure.installFailed }
        return SettingsFile(root: root, command: command, original: data)
    }

    /// lstat also sees dangling symlinks. Never follow one for the helper, cache, or backup.
    private static func regularFileExists(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw Failure.unsafeFile
        }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), info.st_uid == geteuid(),
              info.st_nlink == 1 else { throw Failure.unsafeFile }
        return true
    }

    /// Create with owner-only permissions, then publish the complete file in one operation.
    private static func writePrivate(_ data: Data, to url: URL, mode: mode_t = 0o600, replace: Bool = true) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".codexpeek-\(UUID().uuidString)")
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw Failure.installFailed }
        defer { _ = unlink(temporary.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        if replace {
            _ = try regularFileExists(url)
            guard rename(temporary.path, url.path) == 0 else { throw Failure.installFailed }
        } else {
            // link never overwrites an existing backup or settings file on a concurrent first install.
            guard link(temporary.path, url.path) == 0 else { throw Failure.settingsChanged }
        }
    }

    // The sentinel preserves every trailing newline in the previous command's stdin.
    // A failed helper must never suppress the user's status line.
    private static func bridgePrefix(_ helper: String) -> String {
        "codexpeek_community_input=$(/bin/cat; printf x); codexpeek_community_input=${codexpeek_community_input%x}; " +
        "printf '%s' \"$codexpeek_community_input\" | \(helper) --quiet || :; " +
        "printf '%s' \"$codexpeek_community_input\" | (\n"
    }

    private static func statusCommand(helperURL: URL, previous: String?) -> String {
        let helper = shellQuote(helperURL.path) + " --claude-statusline"
        guard let previous, !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return helper }
        if isBridgeCommand(previous, helperURL: helperURL) { return previous }
        return bridgePrefix(helper) + previous + "\n)"
    }

    private static func isBridgeCommand(_ command: String, helperURL: URL) -> Bool {
        let helper = shellQuote(helperURL.path) + " --claude-statusline"
        return command == helper || (command.hasPrefix(bridgePrefix(helper)) && command.hasSuffix("\n)"))
    }

    private static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
