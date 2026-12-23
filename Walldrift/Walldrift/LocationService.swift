import CoreLocation
import MapKit
import WalldriftCore

enum LocationError: LocalizedError {
    case denied, timedOut, notFound

    var errorDescription: String? {
        switch self {
        case .denied: "Location access is off. Turn it on in System Settings > Privacy & Security > Location Services, or enter a city."
        case .timedOut: "Your location couldn’t be found. Try again, or enter a city."
        case .notFound: "No matching city was found."
        }
    }
}

protocol LocationProviding: AnyObject {
    var isAuthorized: Bool { get }
    var isDenied: Bool { get }
    func currentPlace() async throws -> Place
    func places(matching text: String) async throws -> [Place]
}

final class LocationService: LocationProviding {
    private let manager = CLLocationManager()

    var isAuthorized: Bool {
        manager.authorizationStatus == .authorizedAlways
    }

    var isDenied: Bool { [.denied, .restricted].contains(manager.authorizationStatus) }

    func currentPlace() async throws -> Place {
        manager.requestWhenInUseAuthorization()
        let coordinate = try await withThrowingTaskGroup(of: Coordinate.self) { group in
            group.addTask { try await Self.firstFix() }
            group.addTask {
                try await Task.sleep(for: .seconds(45))
                throw LocationError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LocationError.timedOut }
            return first
        }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let item = try? await MKReverseGeocodingRequest(location: location)?.mapItems.first
        return Place(name: item?.addressRepresentations?.cityWithContext ?? "Current Location",
                     coordinate: coordinate.rounded, isCurrentLocation: true)
    }

    func places(matching text: String) async throws -> [Place] {
        guard let request = MKGeocodingRequest(addressString: text),
              let items = try? await request.mapItems, !items.isEmpty
        else { throw LocationError.notFound }
        return items.map { item in
            let point = item.location.coordinate
            let name = item.addressRepresentations?.cityWithContext(.full) ?? item.name ?? text
            return Place(name: name, coordinate: Coordinate(latitude: point.latitude, longitude: point.longitude),
                         isCurrentLocation: false)
        }
    }

    private nonisolated static func firstFix() async throws -> Coordinate {
        for try await update in CLLocationUpdate.liveUpdates() {
            if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
                throw LocationError.denied
            }
            // A negative accuracy marks a fix that means nothing.
            if let location = update.location, location.horizontalAccuracy >= 0 {
                let point = location.coordinate
                return Coordinate(latitude: point.latitude, longitude: point.longitude)
            }
        }
        throw LocationError.timedOut
    }
}
