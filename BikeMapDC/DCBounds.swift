import CoreLocation

/// Area of BikeMap DC: Washington, DC and the close-in suburbs of the official
/// DC Bike Map (Bethesda and Silver Spring, New Carrollton, Alexandria, Tysons).
enum DCBounds {
    private static let minLat = 38.76, maxLat = 39.05
    private static let minLng = -77.27, maxLng = -76.80

    static func contains(_ c: CLLocationCoordinate2D) -> Bool {
        c.latitude >= minLat && c.latitude <= maxLat && c.longitude >= minLng && c.longitude <= maxLng
    }
    static func insideCity(_ c: CLLocationCoordinate2D) -> Bool { contains(c) }

    /// Distance in km from `c` to the DC area; 0 inside.
    static func kmOutsideCity(_ c: CLLocationCoordinate2D) -> Double {
        let dy = max(minLat - c.latitude, 0, c.latitude - maxLat) * 110.57
        let dx = max(minLng - c.longitude, 0, c.longitude - maxLng) * 111.32 * cos(c.latitude * .pi / 180)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Routes and contributions: at most 5 miles outside the area.
    static let maxRouteKmOutside = 8.05

    static var routeTooFarMessage: String {
        L("You're more than 5 miles from the DC area. BikeMap DC only plans routes in and around DC, so it doesn't send you onto dangerous highways.",
          "Estás a más de 5 millas del área de DC. BikeMap DC solo crea rutas en DC y sus alrededores, para no enviarte por carreteras peligrosas.")
    }
    static var contributeTooFarMessage: String {
        L("To keep the map accurate, you can only add places or reports while you're within 5 miles of the DC area.",
          "Para mantener el mapa confiable, solo puedes agregar lugares o reportes si estás a menos de 5 millas del área de DC.")
    }
    static var outOfBoundsMessage: String {
        L("This spot is outside the DC area. Choose a place in DC or the close-in suburbs.",
          "Este punto está fuera del área de DC. Elige un lugar en DC o sus alrededores.")
    }

    static let center = CLLocationCoordinate2D(latitude: 38.9072, longitude: -77.0369)
}
