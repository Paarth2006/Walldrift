import Foundation

public struct Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// False for damaged settings, which would otherwise turn into meaningless times.
    public var isValid: Bool { (-90...90).contains(latitude) && (-180...180).contains(longitude) }

    /// Rounded to about a kilometre: plenty for sun times, and no more precise than needed to keep.
    public var rounded: Coordinate {
        Coordinate(latitude: (latitude * 100).rounded() / 100, longitude: (longitude * 100).rounded() / 100)
    }
}

/// Events are nil when the sun never crosses that altitude (polar day or night).
public struct SolarDay: Equatable, Sendable {
    public let sunrise: Date?
    public let solarNoon: Date
    public let sunset: Date?
    public let civilDusk: Date?
    public let nauticalDusk: Date?
}

/// Offline implementation of the NOAA solar calculator equations.
public enum SolarCalculator {
    /// Computes the solar day whose noon lies closest to `anchor`.
    public static func solarDay(near anchor: Date, at place: Coordinate) -> SolarDay {
        var noon = solarNoon(near: anchor, using: anchor, longitude: place.longitude)
        noon = solarNoon(near: anchor, using: noon, longitude: place.longitude)

        func event(zenith: Double, rising: Bool) -> Date? {
            var result = noon
            for _ in 0..<3 {
                let declination = sun(at: result).declination
                let latitude = radians(place.latitude)
                let cosine = cos(radians(zenith)) / (cos(latitude) * cos(declination))
                    - tan(latitude) * tan(declination)
                guard (-1...1).contains(cosine) else { return nil }
                let minutes = degrees(acos(cosine)) * 4
                let localNoon = solarNoon(near: anchor, using: result, longitude: place.longitude)
                result = localNoon.addingTimeInterval((rising ? -minutes : minutes) * 60)
            }
            return result
        }

        return SolarDay(
            sunrise: event(zenith: 90.833, rising: true),
            solarNoon: noon,
            sunset: event(zenith: 90.833, rising: false),
            civilDusk: event(zenith: 96, rising: false),
            nauticalDusk: event(zenith: 102, rising: false)
        )
    }

    private static func solarNoon(near anchor: Date, using instant: Date, longitude: Double) -> Date {
        let day = 86_400.0
        let midnightUTC = (anchor.timeIntervalSince1970 / day).rounded(.down) * day
        let minutes = 720 - 4 * longitude - sun(at: instant).equationOfTime
        var noon = midnightUTC + minutes * 60
        noon -= ((noon - anchor.timeIntervalSince1970) / day).rounded() * day
        return Date(timeIntervalSince1970: noon)
    }

    /// Declination in radians, equation of time in minutes.
    private static func sun(at date: Date) -> (declination: Double, equationOfTime: Double) {
        let julianDay = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let t = (julianDay - 2_451_545) / 36_525

        let meanLongitude = radians((280.46646 + t * (36_000.76983 + t * 0.0003032))
            .truncatingRemainder(dividingBy: 360))
        let anomaly = radians(357.52911 + t * (35_999.05029 - 0.0001537 * t))
        let eccentricity = 0.016708634 - t * (0.000042037 + 0.0000001267 * t)
        let center = sin(anomaly) * (1.914602 - t * (0.004817 + 0.000014 * t))
            + sin(2 * anomaly) * (0.019993 - 0.000101 * t)
            + sin(3 * anomaly) * 0.000289
        let omega = radians(125.04 - 1934.136 * t)
        let apparentLongitude = meanLongitude + radians(center - 0.00569 - 0.00478 * sin(omega))
        let meanObliquity = 23 + (26 + (21.448 - t * (46.815 + t * (0.00059 - t * 0.001813))) / 60) / 60
        let obliquity = radians(meanObliquity + 0.00256 * cos(omega))

        let declination = asin(sin(obliquity) * sin(apparentLongitude))
        let y = pow(tan(obliquity / 2), 2)
        let equation = y * sin(2 * meanLongitude)
            - 2 * eccentricity * sin(anomaly)
            + 4 * eccentricity * y * sin(anomaly) * cos(2 * meanLongitude)
            - 0.5 * y * y * sin(4 * meanLongitude)
            - 1.25 * eccentricity * eccentricity * sin(2 * anomaly)
        return (declination, 4 * degrees(equation))
    }

    private static func radians(_ value: Double) -> Double { value * .pi / 180 }
    private static func degrees(_ value: Double) -> Double { value * 180 / .pi }
}
