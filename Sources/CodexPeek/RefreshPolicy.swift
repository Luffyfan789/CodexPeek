import Foundation

/// A manual refresh takes effect immediately. While a request is in flight,
/// additional manual requests collapse into one follow-up and timer ticks are discarded.
struct RefreshPolicy {
    static let interval: TimeInterval = 300
    private var lastStart: Date?
    private var pendingReason: String?
    private(set) var inFlight = false

    mutating func start(reason: String, forced: Bool, now: Date) -> Bool {
        if inFlight {
            if forced { pendingReason = reason }
            return false
        }
        if !forced, let lastStart, (0..<Self.interval).contains(now.timeIntervalSince(lastStart)) {
            return false
        }
        lastStart = now
        inFlight = true
        return true
    }

    mutating func finish() -> String? {
        inFlight = false
        defer { pendingReason = nil }
        return pendingReason
    }

    mutating func cancelPending() {
        pendingReason = nil
        lastStart = nil
    }
}
