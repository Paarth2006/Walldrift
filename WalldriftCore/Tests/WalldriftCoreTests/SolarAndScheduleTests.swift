import Foundation
import Testing
@testable import WalldriftCore

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

private func isClose(_ a: Date?, _ b: String, minutes: Double = 2) -> Bool {
    guard let a else { return false }
    return abs(a.timeIntervalSince(date(b))) <= minutes * 60
}

@Suite struct SolarTests {
    @Test func londonSummerSolstice() {
        let day = SolarCalculator.solarDay(near: date("2024-06-21T12:00:00Z"),
                                           at: Coordinate(latitude: 51.5074, longitude: -0.1278))
        #expect(isClose(day.sunrise, "2024-06-21T03:43:00Z"))
        #expect(isClose(day.sunset, "2024-06-21T20:21:00Z"))
    }

    @Test func delhiWinterSolstice() {
        let day = SolarCalculator.solarDay(near: date("2026-12-22T06:30:00Z"),
                                           at: Coordinate(latitude: 28.6139, longitude: 77.2090))
        #expect(isClose(day.sunrise, "2026-12-22T01:40:00Z"))
        #expect(isClose(day.sunset, "2026-12-22T11:59:00Z"))
        #expect(day.sunset! < day.civilDusk! && day.civilDusk! < day.nauticalDusk!)
    }

    @Test(arguments: [-179.9, -122.4, 0, 151.2, 179.9])
    func noonStaysNearAnchor(longitude: Double) {
        let anchor = date("2026-03-10T12:00:00Z")
        let day = SolarCalculator.solarDay(near: anchor, at: Coordinate(latitude: 10, longitude: longitude))
        #expect(abs(day.solarNoon.timeIntervalSince(anchor)) <= 43_260)
        #expect(day.sunrise! < day.solarNoon && day.solarNoon < day.sunset!)
    }

    @Test func polarNightHasNoSunrise() {
        let day = SolarCalculator.solarDay(near: date("2026-12-22T11:00:00Z"),
                                           at: Coordinate(latitude: 69.65, longitude: 18.96))
        #expect(day.sunrise == nil && day.sunset == nil)
    }
}

@Suite struct ScheduleTests {
    let india = calendar("Asia/Kolkata")

    @Test func fixedDefaults() {
        let schedule = Schedule(settings: ScheduleSettings(), calendar: india)
        let cases: [(String, Phase, Phase)] = [
            ("2026-12-22T05:59:59+05:30", .night, .morning),
            ("2026-12-22T06:00:00+05:30", .morning, .day),
            ("2026-12-22T15:00:00+05:30", .day, .evening),
            ("2026-12-22T19:59:00+05:30", .evening, .night),
            ("2026-12-22T23:30:00+05:30", .night, .morning),
        ]
        for (time, current, next) in cases {
            #expect(schedule.current(at: date(time))?.phase == current)
            #expect(schedule.next(after: date(time))?.phase == next)
        }
    }

    @Test func solarOffsets() {
        var settings = ScheduleSettings()
        settings.mode = .solar
        settings.place = Place(name: "Delhi", coordinate: Coordinate(latitude: 28.6139, longitude: 77.2090),
                               isCurrentLocation: false)
        let schedule = Schedule(settings: settings, calendar: india)
        let now = date("2026-12-22T15:00:00+05:30")
        #expect(!schedule.usesFixedFallback(on: now))
        #expect(schedule.current(at: now)?.phase == .day)
        #expect(isClose(schedule.next(after: now)?.date, "2026-12-22T16:44:00+05:30"))
        #expect(schedule.isInOrder(on: now))
    }

    @Test func solarFallsBackWithoutLocationOrSunrise() {
        var settings = ScheduleSettings()
        settings.mode = .solar
        let now = date("2026-12-22T11:00:00Z")
        #expect(Schedule(settings: settings, calendar: india).usesFixedFallback(on: now))
        settings.place = Place(name: "Tromsø", coordinate: Coordinate(latitude: 69.65, longitude: 18.96),
                               isCurrentLocation: false)
        let schedule = Schedule(settings: settings, calendar: calendar("Europe/Oslo"))
        #expect(schedule.usesFixedFallback(on: now))
        #expect(schedule.transitions(on: now).count == 4)
    }

    @Test func manualPickSurvivesUntilNextTransition() {
        let day = PhaseChange(phase: .day, date: date("2026-12-22T10:00:00Z"))
        let record = SwitchRecord(phase: .day, date: date("2026-12-22T10:00:01Z"))
        #expect(SwitchRecord.needsSwitch(to: day, last: nil))
        #expect(!SwitchRecord.needsSwitch(to: day, last: record))
        #expect(SwitchRecord.needsSwitch(to: PhaseChange(phase: .evening, date: date("2026-12-22T17:00:00Z")), last: record))
        // Asleep for a whole day: same phase, newer transition.
        #expect(SwitchRecord.needsSwitch(to: PhaseChange(phase: .day, date: date("2026-12-23T10:00:00Z")), last: record))
    }

    @Test func settingsSurviveCoding() throws {
        var settings = ScheduleSettings()
        settings.solarOffsets[.night] = 45
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ScheduleSettings.self, from: data) == settings)
    }
}
