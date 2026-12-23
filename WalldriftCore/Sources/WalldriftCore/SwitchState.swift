import Foundation

/// What the engine is doing. It's always in exactly one of these.
public enum SwitchState: Equatable, Sendable {
    /// Just launched, or nothing is scheduled.
    case idle
    /// Automatic switching is off.
    case paused
    /// Waiting for the next check.
    case scheduled(Date)
    /// Writing the new settings and restarting the wallpaper process.
    case switching
    /// Checking that macOS kept the change.
    case verifying
    /// Putting the previous settings back.
    case rollingBack
    /// Something is wrong. The date is the next retry, or nil when it needs the person.
    case degraded(WallpaperError, retry: Date?)

    public var isActive: Bool {
        switch self {
        case .switching, .verifying, .rollingBack: true
        case .idle, .paused, .scheduled, .degraded: false
        }
    }

    public var name: String {
        switch self {
        case .idle: "idle"
        case .paused: "paused"
        case .scheduled: "scheduled"
        case .switching: "switching"
        case .verifying: "verifying"
        case .rollingBack: "rolling back"
        case .degraded(let error, _): "degraded (\(error.code))"
        }
    }

    func canMove(to next: SwitchState) -> Bool {
        switch next {
        case .switching: !isActive
        case .verifying: self == .switching
        case .rollingBack: self == .switching || self == .verifying
        case .idle, .paused, .scheduled, .degraded: true
        }
    }
}
