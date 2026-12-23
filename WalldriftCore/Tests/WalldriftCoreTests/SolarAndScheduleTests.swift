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

    @Test func midnightSunHasNoSunset() {
        let day = SolarCalculator.solarDay(near: date("2026-06-21T11:00:00Z"),
                                           at: Coordinate(latitude: 69.65, longitude: 18.96))
        #expect(day.sunrise == nil && day.sunset == nil)
    }

    @Test(arguments: [-90.0, 90])
    func polesHaveNoSunrise(latitude: Double) {
        let day = SolarCalculator.solarDay(near: date("2026-06-21T12:00:00Z"),
                                           at: Coordinate(latitude: latitude, longitude: 0))
        #expect(day.sunrise == nil && day.sunset == nil)
    }

    @Test func southernHemisphereHasLongDecemberDays() {
        let sydney = Coordinate(latitude: -33.87, longitude: 151.21)
        let december = SolarCalculator.solarDay(near: date("2026-12-22T02:00:00Z"), at: sydney)
        let june = SolarCalculator.solarDay(near: date("2026-06-21T02:00:00Z"), at: sydney)
        #expect(isClose(december.sunrise, "2026-12-21T18:41:00Z", minutes: 3))
        #expect(isClose(december.sunset, "2026-12-22T09:05:00Z", minutes: 3))
        #expect(december.sunset!.timeIntervalSince(december.sunrise!) > 14 * 3600)
        #expect(june.sunset!.timeIntervalSince(june.sunrise!) < 10 * 3600)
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

    private func fixed(_ minutes: [Phase: Int], _ zone: String = "Asia/Kolkata") -> Schedule {
        var settings = ScheduleSettings()
        settings.fixedMinutes.merge(minutes) { $1 }
        return Schedule(settings: settings, calendar: calendar(zone))
    }

    private func solar(_ latitude: Double, _ longitude: Double, _ zone: String, offsets: [Phase: Int] = [:]) -> Schedule {
        var settings = ScheduleSettings()
        settings.mode = .solar
        settings.place = Place(name: "Test", coordinate: Coordinate(latitude: latitude, longitude: longitude),
                               isCurrentLocation: false)
        settings.solarOffsets.merge(offsets) { $1 }
        return Schedule(settings: settings, calendar: calendar(zone))
    }

    @Test func everyTransitionStartsOnItsExactSecond() {
        let schedule = fixed([:])
        for change in schedule.transitions(on: date("2026-12-22T12:00:00+05:30")) {
            #expect(schedule.current(at: change.date) == change)
            #expect(schedule.current(at: change.date + 1) == change)
            #expect(schedule.current(at: change.date - 1) != change)
            #expect(schedule.next(after: change.date - 1) == change)
            #expect(schedule.next(after: change.date) != change)
        }
    }

    @Test func outOfOrderTimesRunByTheClock() {
        let schedule = fixed([.evening: 1200, .night: 1080])
        #expect(!schedule.isInOrder(on: date("2026-12-22T12:00:00+05:30")))
        #expect(schedule.current(at: date("2026-12-22T19:00:00+05:30"))?.phase == .night)
        #expect(schedule.current(at: date("2026-12-22T23:00:00+05:30"))?.phase == .evening)
    }

    @Test func identicalTimesUseTheLaterPhase() {
        let schedule = fixed([.evening: 1200])
        let shared = date("2026-12-22T20:00:00+05:30")
        #expect(!schedule.isInOrder(on: shared))
        #expect(schedule.next(after: shared - 1) == PhaseChange(phase: .night, date: shared))
        #expect(schedule.current(at: shared) == PhaseChange(phase: .night, date: shared))
    }

    @Test func nightCanStartAfterMidnight() {
        // Sunset in Reykjavik is about midnight, so Night falls on the next calendar day.
        let schedule = solar(64.15, -21.94, "Atlantic/Reykjavik")
        let night = schedule.transitions(on: date("2026-06-21T12:00:00Z")).last!
        #expect(night.date > date("2026-06-22T00:00:00Z"))
        #expect(schedule.isInOrder(on: date("2026-06-21T12:00:00Z")))
        #expect(schedule.next(after: date("2026-06-21T23:59:00Z")) == schedule.next(after: date("2026-06-22T00:00:01Z")))
        #expect(schedule.current(at: night.date - 1)?.phase == .evening)
        #expect(schedule.current(at: night.date)?.phase == .night)
    }

    @Test func nightPastNextMorningIsOutOfOrder() {
        let schedule = solar(64.15, -21.94, "Atlantic/Reykjavik", offsets: [.morning: -180, .night: 180])
        #expect(!schedule.isInOrder(on: date("2026-06-21T12:00:00Z")))
    }

    @Test func springForwardMovesASkippedTimeLater() {
        let schedule = fixed([.morning: 150], "America/New_York")  // 2:30 AM doesn't exist on March 8.
        let morning = schedule.transitions(on: date("2026-03-08T12:00:00-04:00"))[0]
        #expect(morning.date == date("2026-03-08T03:30:00-04:00"))
    }

    @Test func fallBackUsesTheFirstOfTwoTimes() {
        let schedule = fixed([.morning: 90], "America/New_York")  // 1:30 AM happens twice on November 1.
        let first = date("2026-11-01T01:30:00-04:00")
        #expect(schedule.transitions(on: date("2026-11-01T12:00:00-05:00"))[0].date == first)
        // The repeated 1:30 must not start Morning again.
        #expect(schedule.next(after: first)?.phase == .day)
        #expect(schedule.current(at: date("2026-11-01T01:30:00-05:00"))?.date == first)
    }

    /// Lord Howe shifts by 30 minutes; Havana and Santiago change at midnight.
    @Test(arguments: ["America/New_York", "America/Havana", "America/Santiago", "Africa/Cairo",
                      "Australia/Lord_Howe", "Europe/London", "Asia/Kolkata", "Pacific/Kiritimati"])
    func fixedTimesStayOnTheirOwnDay(zone: String) {
        let calendar = calendar(zone)
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12))!
        for offset in 0..<365 {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            for minutes in [0, 30, 120, 150, 1439] {
                let morning = fixed([.morning: minutes], zone).transitions(on: day)[0].date
                #expect(calendar.isDate(morning, inSameDayAs: day), "\(day) \(minutes)")
            }
        }
    }

    /// Longitudes about 180° from the Mac's time zone used to lose a whole day.
    @Test(arguments: [("Asia/Kolkata", 77.2), ("Asia/Kolkata", -97.5), ("America/New_York", 105), ("Europe/London", 179.5)])
    func solarScheduleNeverSkipsADay(zone: String, longitude: Double) {
        let schedule = solar(20, longitude, zone)
        var change = schedule.current(at: date("2026-01-01T00:00:00Z"))!
        while change.date < date("2027-01-01T00:00:00Z") {
            let next = schedule.next(after: change.date)!
            #expect(schedule.current(at: next.date) == next)
            guard next.date.timeIntervalSince(change.date) < 14 * 3600 else {
                Issue.record("gap after \(change.date)")
                return
            }
            change = next
        }
    }

    @Test func wakingAfterSeveralPhasesAppliesOnlyTheCurrentOne() {
        let schedule = fixed([:])
        let last = SwitchRecord(phase: .night, date: date("2026-12-21T20:00:01+05:30"))
        let decision = schedule.decision(at: date("2026-12-22T17:30:00+05:30"), last: last, isAutomatic: true)
        #expect(decision.due == PhaseChange(phase: .evening, date: date("2026-12-22T17:00:00+05:30")))
    }

    @Test func pausingIgnoresAMissedTransitionAndResumingCatchesUp() {
        let schedule = fixed([:])
        let last = SwitchRecord(phase: .day, date: date("2026-12-22T10:00:01+05:30"))
        let now = date("2026-12-22T17:30:00+05:30")
        #expect(schedule.decision(at: now, last: last, isAutomatic: false) == SwitchDecision(due: nil, nextCheck: nil))
        #expect(schedule.decision(at: now, last: last, isAutomatic: true).due?.phase == .evening)
    }

    @Test func decisionWaitsForTheNextTransition() {
        let schedule = fixed([:])
        let now = date("2026-12-22T17:30:00+05:30")
        let done = schedule.decision(at: now, last: SwitchRecord(phase: .evening, date: now), isAutomatic: true)
        #expect(done == SwitchDecision(due: nil, nextCheck: date("2026-12-22T20:00:00+05:30")))
    }

    @Test func switchThatCouldNotHappenIsRetried() {
        let schedule = fixed([:])
        let last = SwitchRecord(phase: .day, date: date("2026-12-22T10:00:01+05:30"))
        let now = date("2026-12-22T17:30:00+05:30")
        #expect(schedule.decision(at: now, last: last, isAutomatic: true).nextCheck == now + 600)
        let late = date("2026-12-22T19:55:00+05:30")
        #expect(schedule.decision(at: late, last: last, isAutomatic: true).nextCheck == date("2026-12-22T20:00:00+05:30"))
    }

    /// Sunrise and sunset stay in order, within a day of noon, all year, everywhere below the polar circles.
    @Test(arguments: [("Pacific/Kiritimati", 1.87, -157.4), ("Pacific/Pago_Pago", -14.27, -170.7), ("Asia/Kathmandu", 27.72, 85.32),
                      ("America/St_Johns", 47.56, -52.71), ("Pacific/Auckland", -36.85, 174.76), ("UTC", 0, 0)])
    func sunTimesMatchTheLocalDayAtAnyOffset(zone: String, latitude: Double, longitude: Double) {
        let calendar = calendar(zone)
        let schedule = solar(latitude, longitude, zone)
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12))!
        for offset in 0..<365 {
            let day = calendar.date(byAdding: .day, value: offset, to: start)!
            let sun = schedule.solarDay(for: day)!
            guard let sunrise = sun.sunrise, let sunset = sun.sunset else { Issue.record("no sun on \(day)"); return }
            #expect(sunrise < sun.solarNoon && sun.solarNoon < sunset)
            #expect(calendar.isDate(sunrise, inSameDayAs: day) && calendar.isDate(sunset, inSameDayAs: day), "\(day)")
        }
    }

    /// A clock change moves the wall time of sunrise by an hour, but not the moment itself.
    @Test(arguments: ["2026-03-08", "2026-11-01"])
    func clockChangesDoNotMoveTheSun(day: String) {
        let newYork = solar(40.71, -74.01, "America/New_York")
        let noon = date("\(day)T17:00:00Z")
        let before = newYork.solarDay(for: noon - 86_400)!.sunrise!
        let after = newYork.solarDay(for: noon)!.sunrise!
        #expect(abs(after.timeIntervalSince(before) - 86_400) < 180)
    }

    @Test func polarSeasonsFallBackToFixedTimesAndComeBack() {
        let schedule = solar(69.65, 18.96, "Europe/Oslo")
        #expect(schedule.usesFixedFallback(on: date("2026-12-22T11:00:00Z")))
        #expect(schedule.usesFixedFallback(on: date("2026-06-21T11:00:00Z")))
        #expect(!schedule.usesFixedFallback(on: date("2026-03-20T11:00:00Z")))
        // Through the whole year, including the days the sun returns, there is always a next switch.
        var now = date("2026-01-01T00:00:00Z")
        while now < date("2027-01-01T00:00:00Z") {
            guard let next = schedule.next(after: now), next.date > now, next.date.timeIntervalSince(now) < 36 * 3600 else {
                Issue.record("no next switch after \(now)")
                return
            }
            now = next.date
        }
    }

    @Test(arguments: [Double.nan, .infinity, 91, -200])
    func damagedCoordinatesFallBackToFixedTimes(latitude: Double) {
        let schedule = solar(latitude, 10, "UTC")
        #expect(schedule.usesFixedFallback(on: date("2026-06-21T12:00:00Z")))
        #expect(schedule.next(after: date("2026-06-21T12:00:00Z"))?.phase == .evening)
    }

    @Test func currentLocationIsKeptOnlyToAboutAKilometre() {
        #expect(Coordinate(latitude: 30.316495, longitude: 78.032188).rounded == Coordinate(latitude: 30.32, longitude: 78.03))
    }
}
