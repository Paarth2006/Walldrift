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
        guard let place = settings.place, place.coordinate.isValid,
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
        transitions(on: date, sun: settings.mode == .solar ? solarDay(for: date) : nil)
    }

    private func transitions(on date: Date, sun: SolarDay?) -> [PhaseChange] {
        if let day = sun, let sunrise = day.sunrise, let sunset = day.sunset {
            return Phase.allCases.map { phase in
                let base = phase == .morning || phase == .day ? sunrise : sunset
                let offset = settings.solarOffsets[phase] ?? ScheduleSettings.defaultSolarOffsets[phase]!
                return PhaseChange(phase: phase, date: base.addingTimeInterval(Double(offset) * 60))
            }
        }
        // Built from components because `date(bySettingHour:)` can jump to the next day
        // when daylight saving time skips the requested time.
        var parts = calendar.dateComponents([.era, .year, .month, .day], from: date)
        return Phase.allCases.compactMap { phase in
            let minutes = settings.fixedMinutes[phase] ?? ScheduleSettings.defaultFixedMinutes[phase]!
            parts.hour = minutes / 60
            parts.minute = minutes % 60
            return calendar.date(from: parts).map { PhaseChange(phase: phase, date: $0) }
        }
    }

    /// False when the offsets or times put the phases out of Morning, Day, Evening, Night order,
    /// or push Night past the next Morning.
    public func isInOrder(on date: Date) -> Bool {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) else { return true }
        let dates = (transitions(on: date) + transitions(on: tomorrow).prefix(1)).map(\.date)
        return zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 }
    }

    public func current(at now: Date) -> PhaseChange? {
        timeline(around: now).last { $0.date <= now }
    }

    public func next(after now: Date) -> PhaseChange? {
        timeline(around: now).first { $0.date > now }
    }

    private func timeline(around now: Date) -> [PhaseChange] {
        // Counting days from one solar noon keeps them consecutive, even for a city so far away
        // that its noon falls near midnight here.
        let noon = settings.mode == .solar ? solarDay(for: now)?.solarNoon : nil
        let changes = (-2...2).flatMap { offset -> [PhaseChange] in
            guard let date = calendar.date(byAdding: .day, value: offset, to: now) else { return [] }
            guard let noon, let place = settings.place else { return transitions(on: date, sun: nil) }
            let anchor = noon.addingTimeInterval(Double(offset) * 86_400)
            return transitions(on: date, sun: SolarCalculator.solarDay(near: anchor, at: place.coordinate))
        }
        let order = Phase.allCases
        let sorted = changes.sorted {
            ($0.date, order.firstIndex(of: $0.phase)!) < ($1.date, order.firstIndex(of: $1.phase)!)
        }
        // When phases share a time only the last one ever shows.
        return sorted.enumerated()
            .filter { $0.offset == sorted.count - 1 || sorted[$0.offset + 1].date != $0.element.date }
            .map(\.element)
    }

    /// What automatic switching should do at `now`. Paused means do nothing at all.
    public func decision(at now: Date, last: SwitchRecord?, isAutomatic: Bool) -> SwitchDecision {
        guard isAutomatic else { return SwitchDecision(due: nil, nextCheck: nil) }
        let due = current(at: now).flatMap { SwitchRecord.needsSwitch(to: $0, last: last) ? $0 : nil }
        var check = next(after: now)?.date
        // Still due means it couldn't be applied, for example because it isn't downloaded yet.
        if due != nil { check = min(check ?? .distantFuture, now.addingTimeInterval(SwitchDecision.retryInterval)) }
        return SwitchDecision(due: due, nextCheck: check)
    }
}

public struct SwitchDecision: Equatable, Sendable {
    public static let retryInterval: TimeInterval = 600

    /// The transition that should be applied now, if any.
    public let due: PhaseChange?
    /// When to look again. Nil when paused.
    public let nextCheck: Date?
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
