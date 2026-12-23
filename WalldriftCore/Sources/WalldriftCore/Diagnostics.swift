import Foundation

/// Plain text to paste into a bug report. Leaves out coordinates, the city and the home folder's
/// name. Events have no times, because a switch at sunset gives away roughly where the Mac is.
public struct Diagnostics: Sendable {
    public var appVersion: String
    public var systemVersion: String
    public var facts: [(name: String, value: String)] = []

    public init(appVersion: String, systemVersion: String) {
        self.appVersion = appVersion
        self.systemVersion = systemVersion
    }

    @MainActor public func report(for engine: SwitchEngine) -> String {
        let status = engine.status
        let place = switch engine.schedule.place {
        case nil: "not set"
        case let place?: place.isCurrentLocation ? "current location (hidden)" : "chosen city (hidden)"
        }
        let backup = switch status.backup {
        case .none: "none yet"
        case .intact: "intact"
        case .damaged: "damaged"
        case .missing: "missing"
        }
        var lines = [
            "Walldrift \(appVersion)",
            systemVersion,
            "",
            "State: \(engine.state.name)",
            "Automatic: \(engine.isAutomatic ? "on" : "off")",
            "Failed switches in a row: \(engine.breaker.failures)\(engine.breaker.isOpen ? " (stopped retrying)" : "")",
            "Problem with files: \(status.problem?.code ?? "none")",
            "Backup: \(backup)",
            "Schedule: \(engine.schedule.mode.rawValue), location \(place)",
            "Showing: \(status.active?.name ?? "something else")",
        ]
        for phase in Phase.allCases {
            let wallpaper = engine.wallpaper(for: phase)
            lines.append("\(phase.name): \(wallpaper.name), \(status.downloaded.contains(wallpaper) ? "downloaded" : "not downloaded")")
        }
        lines += facts.map { "\($0.name): \($0.value)" }
        lines += ["", "Recent events, oldest first:"]
        lines += engine.history.map { "- \($0)" }
        return Self.redact(lines.joined(separator: "\n"))
    }

    static func redact(_ text: String, home: String = NSHomeDirectory()) -> String {
        text.replacing(home, with: "~")
    }
}
