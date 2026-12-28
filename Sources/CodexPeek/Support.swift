import Foundation

protocol CodexUsageLiveSource: Sendable {
    func fetchUsageSnapshot() async throws -> CodexUsageSnapshot
}

protocol SessionLogUsageSource: Sendable {
    func latestSnapshot() throws -> CodexUsageSnapshot?
}

protocol UsageSnapshotStoring: Sendable {
    func load() throws -> CodexUsageSnapshot?
    func save(_ snapshot: CodexUsageSnapshot) throws
}

protocol CodexExecutableLocating: Sendable {
    func findExecutableURL() throws -> URL
}

enum CodexUsageError: LocalizedError, Equatable {
    case codexExecutableNotFound
    case timedOut
    case invalidResponse(String)
    case processFailed(String)
    case cacheUnavailable

    /// Child diagnostics may contain paths, account identifiers or tokens.
    /// Generate the menu text from known conditions rather than echoing stderr.
    static func refreshMessage(for error: Error) -> String {
        switch error as? CodexUsageError {
        case .codexExecutableNotFound: return CodexUsageError.codexExecutableNotFound.localizedDescription
        case .timedOut: return "Codex took too long to respond. Check your connection and retry."
        case .processFailed(let message) where message.lowercased().contains("node: not found"):
            return "The Codex CLI needs Node.js. Check your installation and retry."
        case .invalidResponse: return "Codex returned unexpected data. Check for CLI updates and retry."
        default: return "Check your connection and run codex login status in Terminal."
        }
    }

    var errorDescription: String? {
        switch self {
        case .codexExecutableNotFound:
            return "Codex CLI was not found."
        case .timedOut:
            return "Codex refresh timed out."
        case .invalidResponse(let message):
            return "Codex returned an invalid response: \(message)"
        case .processFailed(let message):
            return "Codex refresh failed: \(message)"
        case .cacheUnavailable:
            return "No cached snapshot is available."
        }
    }
}

enum Formatters {
    // Reused styles: building a date formatter per call dominated log scans.
    private static let fractionalISO8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeISO8601 = Date.ISO8601FormatStyle()

    static func parseISO8601(_ value: String) -> Date? {
        (try? fractionalISO8601.parse(value)) ?? (try? wholeISO8601.parse(value))
    }
}

@MainActor
enum UIFormatters {
    private static let usageUpdated: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()

    private static let accountRenewal: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    nonisolated static func usageResetCountdownString(from date: Date, now: Date = Date()) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite, abs(interval) <= 253_402_300_799 else { return "Reset time unavailable" }
        let secondsRemaining = Int(max(0, interval))
        let minutesRemaining = max(0, secondsRemaining / 60)
        let days = minutesRemaining / (24 * 60)
        let hours = (minutesRemaining % (24 * 60)) / 60
        let minutes = minutesRemaining % 60

        if days > 0 {
            return "resets in \(days) \(days == 1 ? "day" : "days") \(hours) \(hours == 1 ? "hr" : "hrs")"
        }

        if hours > 0 {
            return "resets in \(hours) \(hours == 1 ? "hr" : "hrs") \(minutes) \(minutes == 1 ? "min" : "mins")"
        }

        if minutes > 0 {
            return "resets in \(minutes) \(minutes == 1 ? "min" : "mins")"
        }

        return "resets soon"
    }

    private static let usageUpdatedShort: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    nonisolated static func shortResetCountdownString(from date: Date, now: Date = Date()) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite, abs(interval) <= 253_402_300_799 else { return "Reset time unavailable" }
        let secondsRemaining = Int(max(0, interval))
        let minutesRemaining = max(0, secondsRemaining / 60)
        let days = minutesRemaining / (24 * 60)
        let hours = (minutesRemaining % (24 * 60)) / 60
        let minutes = minutesRemaining % 60

        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m left" }
        return "soon"
    }

    static func usageUpdatedShortString(from date: Date) -> String {
        usageUpdatedShort.string(from: date)
    }

    static func usageUpdatedString(from date: Date) -> String {
        usageUpdated.string(from: date)
    }

    static func accountRenewalString(from date: Date) -> String {
        accountRenewal.string(from: date)
    }

    nonisolated static func rateLimitWindowTitle(for window: RateLimitWindowSnapshot?, fallback: String = "Usage") -> String {
        guard let mins = window?.windowDurationMins else { return fallback }
        if mins >= 10080 {
            return "Weekly window"
        }
        if mins % 1440 == 0 {
            let days = mins / 1440
            return "\(days)-day window"
        }
        if mins % 60 == 0 {
            let hours = mins / 60
            return "\(hours)-hour window"
        }
        return "\(mins)-minute window"
    }

    nonisolated static func compactTokenString(_ value: Int) -> String {
        let absolute = Double(value)
        if absolute >= 1_000_000_000 {
            return String(format: "%.1fB", absolute / 1_000_000_000)
        }

        if absolute >= 1_000_000 {
            return String(format: "%.1fM", absolute / 1_000_000)
        }

        if absolute >= 1_000 {
            return String(format: "%.1fk", absolute / 1_000)
        }

        return "\(value)"
    }

    nonisolated static func costString(_ value: Decimal) -> String {
        let number = NSDecimalNumber(decimal: value)
        if number.doubleValue >= 100 {
            return String(format: "$%.0f", number.doubleValue)
        }

        return String(format: "$%.2f", number.doubleValue)
    }
}
