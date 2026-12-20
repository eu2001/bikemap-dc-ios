import Foundation
import MapKit
import SwiftUI

// MARK: - Infrastructure Types

enum InfraType: String, CaseIterable, Codable {
    case protected_lane        // double dark-green line
    case bike_lane             // solid dark line
    case contraflow_lane       // dark line with tick marks
    case bus_bike_lane         // dotted/rect pattern
    case shared_lane           // sharrow — medium dashes
    case signed_route          // on-street signed route — small dots
    case off_street_trail      // double light-green line in legend
    case unpaved_trail         // dashed brown
    case mountain_bike_trail   // dashed purple

    var uiColor: UIColor {
        switch self {
        case .off_street_trail:     return .init(red: 0.45, green: 0.78, blue: 0.45, alpha: 1) // light green
        case .protected_lane:       return .init(red: 0.12, green: 0.55, blue: 0.20, alpha: 1) // dark green
        case .contraflow_lane:      return .init(red: 0.20, green: 0.20, blue: 0.20, alpha: 1) // dark gray
        case .bike_lane:            return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1) // near-black
        case .bus_bike_lane:        return .init(red: 0.25, green: 0.25, blue: 0.25, alpha: 1) // dark gray
        case .shared_lane:          return .init(red: 0.20, green: 0.20, blue: 0.20, alpha: 1) // dark
        case .signed_route:         return .init(red: 0.35, green: 0.35, blue: 0.35, alpha: 1) // medium gray
        case .unpaved_trail:        return .init(red: 0.55, green: 0.35, blue: 0.17, alpha: 1) // brown
        case .mountain_bike_trail:  return .init(red: 0.55, green: 0.17, blue: 0.75, alpha: 1) // purple
        }
    }

    var color: Color { Color(uiColor) }

    var lineWidth: CGFloat {
        switch self {
        case .protected_lane, .off_street_trail: return 5
        case .bike_lane, .bus_bike_lane, .contraflow_lane: return 4
        case .shared_lane, .unpaved_trail, .mountain_bike_trail: return 3
        case .signed_route: return 2
        }
    }

    /// Dash patterns approximating the legend's line styles.
    var dashPattern: [NSNumber]? {
        switch self {
        case .off_street_trail:     return nil          // solid (double-line styling not supported natively)
        case .protected_lane:       return nil          // solid
        case .contraflow_lane:      return [2, 3]       // tight ticks
        case .bike_lane:            return nil          // solid
        case .bus_bike_lane:        return [6, 3, 2, 3] // dot-rect
        case .shared_lane:          return [10, 6]      // sharrow dashes
        case .signed_route:         return [2, 4]       // small dots
        case .unpaved_trail:        return [8, 4]       // mid dashes
        case .mountain_bike_trail:  return [6, 4]       // shorter dashes
        }
    }

    var label: String {
        switch self {
        case .off_street_trail:     return L("Off-Street Trail", "Sendero fuera de calle")
        case .protected_lane:       return L("Protected Bike Lane", "Ciclovía protegida")
        case .contraflow_lane:      return L("Contraflow Lane", "Carril a contraflujo")
        case .bike_lane:            return L("Bike Lane", "Ciclovía")
        case .bus_bike_lane:        return L("Bus/Bike Lane", "Carril bus/bici")
        case .shared_lane:          return L("Shared Lane (Sharrow)", "Carril compartido (sharrow)")
        case .signed_route:         return L("On-Street Signed Route", "Ruta señalizada en calle")
        case .unpaved_trail:        return L("Unpaved Trail", "Sendero sin pavimentar")
        case .mountain_bike_trail:  return L("Mountain Bike Trail", "Sendero de MTB")
        }
    }
}

// MARK: - Infrastructure Feature

struct BikeInfraFeature {
    let name: String
    let type: InfraType
    let coordinates: [CLLocationCoordinate2D]
    let extensionKm: String?
    let reason: String?
    let status: String?
    let forecast: String?
}

// MARK: - POI Type

enum POIType: String, CaseIterable, Codable {
    // Featured (top of list)
    case secure_parking        // Secure Bike Parking
    case capital_bikeshare     // Capital Bikeshare station
    case fixit_stand           // self-service repair stand (includes air pump)
    case bike_shop             // Bike Sales & Repairs

    // User reports
    case furto                 // Bike Theft
    case acidente_ferido       // Cyclist Injury
    case acidente_morte        // Cyclist Fatality

    // Remaining amenities
    case trail_access          // Trail Access Point
    case water_fill            // Water Fill Stations
    case restroom              // Public Restrooms
    case metrorail             // Metrorail Station
    case commuter_rail         // MARC / VRE / Amtrak
    case rec_center            // DC Recreation Center
    case landmark              // Landmark

    var emoji: String {
        switch self {
        case .trail_access:        return "🟢"
        case .capital_bikeshare:   return "🚴"
        case .fixit_stand:         return "🔧"
        case .bike_shop:           return "🏪"
        case .secure_parking:      return "🚲"
        case .water_fill:          return "💧"
        case .restroom:            return "🚻"
        case .metrorail:           return "Ⓜ️"
        case .commuter_rail:       return "🚆"
        case .rec_center:          return "🏀"
        case .landmark:            return "🏛"
        case .furto:               return "🔓"
        case .acidente_ferido:     return "⚠️"
        case .acidente_morte:      return "❌"
        }
    }

    var label: String {
        switch self {
        case .trail_access:        return L("Trail Access Point", "Punto de acceso al sendero")
        case .capital_bikeshare:   return L("Capital Bikeshare", "Capital Bikeshare")
        case .fixit_stand:         return L("Fix-it Stand", "Estación de reparación")
        case .bike_shop:           return L("Bike Sales & Repairs", "Venta y reparación de bicis")
        case .secure_parking:      return L("Bike Parking", "Estacionamiento de bicis")
        case .water_fill:          return L("Water Fill Stations", "Estaciones de agua")
        case .restroom:            return L("Public Restrooms", "Baños públicos")
        case .metrorail:           return L("Metro", "Metro")
        case .commuter_rail:       return L("Commuter Rail Station", "Estación de tren regional")
        case .rec_center:          return L("DC Recreation Center", "Centro recreativo de DC")
        case .landmark:            return L("Landmark", "Punto de interés")
        case .furto:               return L("Bike Thefts", "Robos de bicis")
        case .acidente_ferido:     return L("Cyclist Accidents", "Accidentes de ciclistas")
        case .acidente_morte:      return L("Fatal Accidents", "Accidentes fatales")
        }
    }

    var uiColor: UIColor {
        switch self {
        case .trail_access:        return .init(red: 0.12, green: 0.55, blue: 0.20, alpha: 1) // dark green
        case .capital_bikeshare:   return .init(red: 0.86, green: 0.15, blue: 0.15, alpha: 1) // red (Capital Bikeshare brand)
        case .fixit_stand:         return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1) // black
        case .bike_shop:           return .init(red: 0.85, green: 0.47, blue: 0.04, alpha: 1) // orange
        case .secure_parking:      return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1) // black (lock)
        case .water_fill:          return .init(red: 0.03, green: 0.57, blue: 0.70, alpha: 1) // teal
        case .restroom:            return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1) // black
        case .metrorail:           return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1) // black (Metro 'M')
        case .commuter_rail:       return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1)
        case .rec_center:          return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1)
        case .landmark:            return .init(red: 0.10, green: 0.10, blue: 0.10, alpha: 1)
        case .furto:               return .init(red: 0.29, green: 0.34, blue: 0.41, alpha: 1)
        case .acidente_ferido:     return .init(red: 0.92, green: 0.70, blue: 0.00, alpha: 1)
        case .acidente_morte:      return .init(red: 0.86, green: 0.15, blue: 0.15, alpha: 1)
        }
    }

    var color: Color { Color(uiColor) }

    /// Whether end users can add a POI of this type.
    /// Admin-only types (transit, rec center, landmark) come from imports.
    var canContribute: Bool {
        switch self {
        case .capital_bikeshare, .fixit_stand, .bike_shop,
             .secure_parking, .water_fill, .restroom, .trail_access,
             .furto:
            return true
        case .metrorail, .commuter_rail, .rec_center, .landmark,
             .acidente_ferido, .acidente_morte:
            return false
        }
    }
}

// MARK: - POI

struct POI: Identifiable, Codable, Equatable {
    var id: String
    var type: String
    var lat: Double
    var lng: Double
    var title: String
    var description: String
    var author: String
    var createdAt: Date?
    /// Who added the point (for "Denunciar" / "Bloquear"); nil for old caches.
    var authorId: UUID? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    var poiType: POIType { POIType(rawValue: type) ?? .secure_parking }

    /// Some imported texts have a literal "\\n" instead of a line break.
    private var textLines: [String] {
        description.replacingOccurrences(of: "\\n", with: "\n").components(separatedBy: "\n")
    }

    private static func isSource(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("Source:")
    }

    /// Description without the "Fonte: …" line, for the card.
    var cardDescription: String {
        textLines.filter { !Self.isSource($0) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the data came from (the "Fonte: …" line), for the ⓘ button.
    var source: String? {
        guard let line = textLines.first(where: Self.isSource) else { return nil }
        let text = line.trimmingCharacters(in: .whitespaces).dropFirst("Source:".count)
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// Our own data imports have no user account behind them.
    var authorDisplayName: String {
        ["admin", "osm", "curated"].contains(author) ? L("BikeMap team", "Equipo BikeMap") : author
    }
}


enum MapPickingMode {
    case addPoint
}

// MARK: - Custom MKPolyline

final class BikePolyline: MKPolyline {
    var infraType: InfraType = .bike_lane
    var featureName: String = ""
    var extensionKm: String?
    var reason: String?
    var status: String?
    var forecast: String?
}

// MARK: - POI Annotation

final class POIAnnotation: MKPointAnnotation {
    let poi: POI
    init(poi: POI) {
        self.poi = poi
        super.init()
        coordinate = poi.coordinate
        title = poi.title
    }
}

// MARK: - Avatar mapping

// MARK: - Avatar View

struct AvatarView: View {
    let id: String
    var size: CGFloat = 40

    var body: some View {
        Image(id)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().stroke(Color(.systemGray4), lineWidth: 1))
    }
}

let avatarList: [(id: String, name: String)] = [
    ("bobcat",   "Bobcat"),
    ("cardinal", "Cardinal"),
    ("crow",     "Crow"),
    ("eagle",    "Eagle"),
    ("fox",      "Fox"),
    ("otter",    "Otter"),
    ("owl",      "Owl"),
    ("raccoon",  "Raccoon"),
    ("skunk",    "Skunk"),
    ("squirrel", "Squirrel")
]

// MARK: - Bike Route (Phase 2)

/// A bike-optimized route returned by the `bike-route` edge function.
/// Coordinates are in device order (lat/lng) ready for MKPolyline.
struct BikeRoute: Equatable {
    let coordinates: [CLLocationCoordinate2D]
    let distanceMeters: Double
    let durationSeconds: Double
    let profile: String

    static func == (lhs: BikeRoute, rhs: BikeRoute) -> Bool {
        lhs.distanceMeters == rhs.distanceMeters &&
        lhs.durationSeconds == rhs.durationSeconds &&
        lhs.profile == rhs.profile &&
        lhs.coordinates.count == rhs.coordinates.count &&
        zip(lhs.coordinates, rhs.coordinates).allSatisfy {
            $0.latitude == $1.latitude && $0.longitude == $1.longitude
        }
    }

    /// Formatted "X km" or "X m" for the banner.
    var distanceLabel: String {
        RideFormat.km(distanceMeters, digits: 1)
    }

    /// Formatted "X min" (rounded up), or "Xh Ymin" if long.
    var durationLabel: String {
        let mins = Int((durationSeconds / 60).rounded(.up))
        if mins < 60 { return "\(mins) min" }
        let h = mins / 60, m = mins % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)min"
    }
}

/// Wire-format response from `bike-route` — decoded straight from the JSON
/// the edge function returns.
struct BikeRouteResponse: Decodable {
    let coordinates: [[Double]]   // GeoJSON: [lng, lat]
    let distance_m: Double
    let duration_s: Double
    let profile: String
    let bbox: [Double]?           // [minLng, minLat, maxLng, maxLat]
}

/// Overlay for the currently-planned bike route. The `route` backreference
/// lets us detect "is this the same route already drawn".
final class RoutePolyline: MKPolyline {
    var route: BikeRoute?
}
