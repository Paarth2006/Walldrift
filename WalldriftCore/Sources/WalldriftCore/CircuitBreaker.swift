import Foundation

/// Limits retries after macOS rejects a switch, because every attempt makes the desktop flicker.
/// Saved between launches, so relaunching can't start the count again.
public struct CircuitBreaker: Codable, Equatable, Sendable {
    /// Waits after the first and second failure. The third stops retrying until the person steps in.
    static let delays: [TimeInterval] = [15 * 60, 60 * 60]

    public private(set) var failures = 0
    private var lastFailure: Date?

    public init() {}

    public var isOpen: Bool { failures > Self.delays.count }

    mutating func recordFailure(at now: Date, stops: Bool) {
        failures = stops ? Self.delays.count + 1 : failures + 1
        lastFailure = now
    }

    /// When a switch may be tried again. Nil when retrying has stopped.
    func nextAttempt(after now: Date) -> Date? {
        guard failures > 0, let lastFailure else { return now }
        guard !isOpen else { return nil }
        let delay = Self.delays[failures - 1]
        // If the clock was set back, never wait longer than one full delay.
        return max(now, min(lastFailure, now).addingTimeInterval(delay))
    }
}
