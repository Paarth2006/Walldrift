import Foundation

public enum ScheduleMode: String, Codable, CaseIterable, Sendable {
    case solar, fixed
}

public struct Place: Codable, Hashable, Sendable {
    public var name: String
    public var coordinate: Coordinate
    public var isCurrentLocation: Bool

    public init(name: String, coordinate: Coordinate, isCurrentLocation: Bool) {
        self.name = name
        self.coordinate = coordinate
        self.isCurrentLocation = isCurrentLocation
    }
}

public struct ScheduleSettings: Codable, Equatable, Sendable {
    public var mode: ScheduleMode = .fixed
    public var place: Place?
    /// Minutes after local midnight.
    public var fixedMinutes: [Phase: Int] = Self.defaultFixedMinutes
    /// Minutes relative to sunrise (morning, day) or sunset (evening, night).
    public var solarOffsets: [Phase: Int] = Self.defaultSolarOffsets

    public static let defaultFixedMinutes: [Phase: Int] =
        [.morning: 360, .day: 600, .evening: 1020, .night: 1200]
    public static let defaultSolarOffsets: [Phase: Int] =
        [.morning: -30, .day: 90, .evening: -45, .night: 30]

    public init() {}
}

public struct PhaseChange: Equatable, Sendable {
    public let phase: Phase
    public let date: Date

    public init(phase: Phase, date: Date) {
        self.phase = phase
        self.date = date
    }
}

public struct Schedule: Sendable {
    public let settings: ScheduleSettings
    public let calendar: Calendar

    public init(settings: ScheduleSettings, calendar: Calendar = .current) {
        self.settings = settings
        self.calendar = calendar
    }

    public func solarDay(for date: Date) -> SolarDay? {
        guard let place = settings.place,
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)
        else { return nil }
        return SolarCalculator.solarDay(near: noon, at: place.coordinate)
    }

    /// True when solar mode has no location, or the sun doesn't rise or set that day.
    public func usesFixedFallback(on date: Date) -> Bool {
        guard settings.mode == .solar else { return false }
        guard let day = solarDay(for: date) else { return true }
        return day.sunrise == nil || day.sunset == nil
    }

    public func transitions(on date: Date) -> [PhaseChange] {
        if settings.mode == .solar,
           let day = solarDay(for: date), let sunrise = day.sunrise, let sunset = day.sunset {
            return Phase.allCases.map { phase in
                let base = phase == .morning || phase == .day ? sunrise : sunset
                let offset = settings.solarOffsets[phase] ?? ScheduleSettings.defaultSolarOffsets[phase]!
                return PhaseChange(phase: phase, date: base.addingTimeInterval(Double(offset) * 60))
            }
        }
        return Phase.allCases.compactMap { phase in
            let minutes = settings.fixedMinutes[phase] ?? ScheduleSettings.defaultFixedMinutes[phase]!
            return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: date)
                .map { PhaseChange(phase: phase, date: $0) }
        }
    }

    /// False when the offsets or times put the phases out of Morning, Day, Evening, Night order.
    public func isInOrder(on date: Date) -> Bool {
        let dates = transitions(on: date).map(\.date)
        return zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 }
    }

    public func current(at now: Date) -> PhaseChange? {
        timeline(around: now).last { $0.date <= now }
    }

    public func next(after now: Date) -> PhaseChange? {
        timeline(around: now).first { $0.date > now }
    }

    private func timeline(around now: Date) -> [PhaseChange] {
        (-2...2)
            .compactMap { calendar.date(byAdding: .day, value: $0, to: now) }
            .flatMap(transitions(on:))
            .sorted { $0.date < $1.date }
    }
}

/// Remembers the last switch so a wallpaper picked by hand survives until the next transition.
public struct SwitchRecord: Codable, Equatable, Sendable {
    public var phase: Phase
    public var date: Date

    public init(phase: Phase, date: Date) {
        self.phase = phase
        self.date = date
    }

    public static func needsSwitch(to current: PhaseChange, last: SwitchRecord?) -> Bool {
        guard let last else { return true }
        return last.phase != current.phase || current.date > last.date
    }
}
