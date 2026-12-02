import Foundation
import CoreLocation

struct Destination: Identifiable, Codable {
    let id: UUID
    let name: String
    let country: String
    let region: String
    let tagline: String
    let latitude: Double
    let longitude: Double
    var places: [Place]

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
    var fullName: String { "\(name), \(country)" }
}

extension Destination {
    static let villaRica = Destination(
        id: UUID(),
        name: "Villa Rica",
        country: "Perú",
        region: "Pasco",
        tagline: "en la nube.",
        latitude: -10.600,
        longitude: -75.348,
        places: Place.villaRicaSamples
    )
}
