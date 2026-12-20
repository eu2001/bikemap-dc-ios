import SwiftUI
import MapKit
import CoreLocation
import Supabase
import Charts
import Combine

// MARK: - Safe route planning (2026-12-17)
//
// The `bike-route` edge function returns up to 3 route options rated by the
// database (bike lanes, prohibited roads, accidents nearby) plus bike parking
// near the destination with thefts reported around each spot.

// MARK: Models

struct RouteAccident: Decodable, Identifiable, Equatable {
    let id: String
    let type: String
    let title: String
    let lat: Double
    let lng: Double
    let date: String?
    let along_m: Double?

    var isFatal: Bool { type == "acidente_morte" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    var emoji: String { isFatal ? "❌" : "⚠️" }
    var dateLabel: String {
        guard let date, date.count >= 10 else { return "" }
        let p = date.prefix(10).split(separator: "-")
        return p.count == 3 ? "\(p[2])/\(p[1])/\(p[0])" : String(date)
    }
    var alongLabel: String {
        guard let along_m else { return "" }
        return along_m < 1000
            ? L("\(Int(along_m)) m from the start", "a \(Int(along_m)) m del inicio")
            :  String(format: "%.1f", along_m / 1000 * milesPerKm) + L(" mi from start", " mi desde el inicio")
    }
}

struct RouteParking: Decodable, Identifiable, Equatable {
    let id: String
    let title: String
    let lat: Double
    let lng: Double
    let distance_m: Double
    let thefts_12m: Int
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
}

struct RouteOption: Identifiable, Equatable {
    let id: Int
    let route: BikeRoute
    let labels: [String]
    let safetyScore: Int?
    let protectedM: Double
    let calmM: Double
    let prohibitedM: Double
    let fatalCount: Int
    let injuredCount: Int
    let accidents: [RouteAccident]
    var ascentM: Double? = nil
    var descentM: Double? = nil
    /// [(distance from start in m, elevation in m)] — up to 100 samples.
    var elevation: [ElevationSample] = []
    /// Accident spots without bike lane on this route (warn only, CriticalPoints.swift).
    var hotspots: Int = 0
    var criticalPoints: [RouteCriticalPoint] = []

    var isSafest: Bool { labels.contains("safest") }
    var isFastest: Bool { labels.contains("fastest") }

    var title: String {
        switch (isSafest, isFastest) {
        case (true, true):  return L("🚲 More bike lanes and faster", "🚲 Más ciclovías y más rápida")
        case (true, false): return L("🚲 More bike lanes", "🚲 Más ciclovías")
        case (false, true): return L("⚡ Faster", "⚡ Más rápida")
        default:            return L("Alternative", "Alternativa")
        }
    }

    var laneShare: Int {
        guard route.distanceMeters > 0 else { return 0 }
        return Int((min(protectedM, route.distanceMeters) / route.distanceMeters * 100).rounded())
    }

    /// Describes the infrastructure on the route, never rates its "safety":
    /// accidents can happen anywhere, so the app only states facts.
    var infraLabel: (text: String, color: Color) {
        if laneShare >= 60 { return (L("Lots of bike infrastructure", "Mucha infraestructura ciclista"), .green) }
        if laneShare >= 20 { return (L("Some bike infrastructure", "Algo de infraestructura ciclista"), .blue) }
        return (L("Little bike infrastructure", "Poca infraestructura ciclista"), .orange)
    }

    var hasProhibited: Bool { prohibitedM > 30 }
}

struct ElevationSample: Identifiable, Equatable {
    let distance: Double
    let elevation: Double
    var id: Double { distance }
}

/// A place the user picked as start or end of a route.
struct RouteEndpoint: Equatable {
    let name: String
    let coordinate: CLLocationCoordinate2D
    static func == (a: RouteEndpoint, b: RouteEndpoint) -> Bool {
        a.name == b.name && a.coordinate.latitude == b.coordinate.latitude
            && a.coordinate.longitude == b.coordinate.longitude
    }
}

struct RoutePlan: Equatable {
    let origin: CLLocationCoordinate2D
    var originName: String = L("My location", "Mi ubicación")
    let destination: CLLocationCoordinate2D
    let destinationName: String
    /// Set when the user switched the destination to a bike rack near it.
    var originalDestination: RouteEndpoint? = nil
    let options: [RouteOption]
    let parking: [RouteParking]
    let theftsNearDestination: Int
    let safetyAvailable: Bool

    static func == (a: RoutePlan, b: RoutePlan) -> Bool {
        a.destinationName == b.destinationName && a.options == b.options && a.parking == b.parking
    }
}

struct PlaceResult: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
    let emoji: String
    static func == (a: PlaceResult, b: PlaceResult) -> Bool { a.id == b.id }
}

// MARK: Wire format

private struct RoutePlanWire: Decodable {
    struct Opt: Decodable {
        let coordinates: [[Double]]
        let distance_m: Double
        let duration_s: Double
        let labels: [String]?
        let safety_score: Int?
        let protected_m: Double?
        let calm_m: Double?
        let prohibited_m: Double?
        let fatal_count: Int?
        let injured_count: Int?
        let accidents: [RouteAccident]?
        let ascent_m: Double?
        let descent_m: Double?
        let elevation_profile: [[Double]]?
        let hotspots: Int?
        let critical_points: [RouteCriticalPoint]?
    }
    let routes: [Opt]?
    let parking: [RouteParking]?
    let thefts_12m_near_destination: Int?
    let safety_available: Bool?
    let profile: String?
    // v1 fallback
    let coordinates: [[Double]]?
    let distance_m: Double?
    let duration_s: Double?
}

private struct SearchWire: Decodable {
    struct R: Decodable { let label: String; let name: String; let lat: Double; let lng: Double }
    let results: [R]
}

private struct FunctionErrorBody: Decodable { let error: String? }

// MARK: AppState

extension AppState {

    private static func coords(_ pairs: [[Double]]) -> [CLLocationCoordinate2D] {
        pairs.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
    }

    private static func message(for error: Error) -> String {
        if case let FunctionsError.httpError(_, data) = error,
           let body = try? JSONDecoder().decode(FunctionErrorBody.self, from: data),
           body.error == "ors_api_key_missing" {
            return L("Route planning is unavailable right now. Try again later.", "La planificación de rutas no está disponible ahora. Inténtalo más tarde.")
        }
        return L("Couldn't calculate the route. Try again.", "No se pudo calcular la ruta. Inténtalo de nuevo.")
    }

    /// Plans safe route options and shows them on the map. Returns true on success.
    @MainActor
    func planRoute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                   destinationName: String, originName: String = L("My location", "Mi ubicación"),
                   originalDestination: RouteEndpoint? = nil) async -> Bool {
        routeError = nil
        // Too far from Greater São Paulo: don't route over highways.
        if DCBounds.kmOutsideCity(from) > DCBounds.maxRouteKmOutside
            || DCBounds.kmOutsideCity(to) > DCBounds.maxRouteKmOutside {
            routeError = DCBounds.routeTooFarMessage
            return false
        }
        routeLoading = true
        defer { routeLoading = false }
        struct Body: Encodable {
            let from_lat: Double, from_lng: Double, to_lat: Double, to_lng: Double
        }
        do {
            var w: RoutePlanWire
            #if DEBUG
            // Simulator testing without an OpenRouteService key: launch with
            // SIMCTL_CHILD_BIKEROUTE_MOCK=1. Fakes 3 lines, scores them for real.
            if ProcessInfo.processInfo.environment["BIKEROUTE_MOCK"] == "1" {
                w = try await mockPlan(from: from, to: to)
            } else {
                w = try await supabase.functions.invoke(
                    "bike-route",
                    options: .init(body: Body(from_lat: from.latitude, from_lng: from.longitude,
                                              to_lat: to.latitude, to_lng: to.longitude)))
            }
            #else
            w = try await supabase.functions.invoke(
                "bike-route",
                options: .init(body: Body(from_lat: from.latitude, from_lng: from.longitude,
                                          to_lat: to.latitude, to_lng: to.longitude)))
            #endif
            let profile = w.profile ?? "cycling-regular"
            var options: [RouteOption] = []
            if let routes = w.routes {
                for (i, o) in routes.enumerated() {
                    let r = BikeRoute(coordinates: Self.coords(o.coordinates),
                                      distanceMeters: o.distance_m,
                                      durationSeconds: o.duration_s, profile: profile)
                    guard r.coordinates.count >= 2 else { continue }
                    options.append(RouteOption(
                        id: i, route: r, labels: o.labels ?? [],
                        safetyScore: o.safety_score,
                        protectedM: o.protected_m ?? 0, calmM: o.calm_m ?? 0,
                        prohibitedM: o.prohibited_m ?? 0,
                        fatalCount: o.fatal_count ?? 0, injuredCount: o.injured_count ?? 0,
                        accidents: o.accidents ?? [],
                        ascentM: o.ascent_m, descentM: o.descent_m,
                        elevation: (o.elevation_profile ?? []).compactMap {
                            $0.count >= 2 ? ElevationSample(distance: $0[0], elevation: $0[1]) : nil
                        },
                        hotspots: o.hotspots ?? 0,
                        criticalPoints: o.critical_points ?? []))
                }
            } else if let c = w.coordinates {
                let r = BikeRoute(coordinates: Self.coords(c), distanceMeters: w.distance_m ?? 0,
                                  durationSeconds: w.duration_s ?? 0, profile: profile)
                options = [RouteOption(id: 0, route: r, labels: [], safetyScore: nil,
                                       protectedM: 0, calmM: 0, prohibitedM: 0,
                                       fatalCount: 0, injuredCount: 0, accidents: [])]
            }
            guard let first = options.first else {
                routeError = L("No routes found for this destination.", "No se encontraron rutas a este destino.")
                return false
            }
            routePlan = RoutePlan(origin: from, originName: originName,
                                  destination: to, destinationName: destinationName,
                                  originalDestination: originalDestination,
                                  options: options, parking: w.parking ?? [],
                                  theftsNearDestination: w.thefts_12m_near_destination ?? 0,
                                  safetyAvailable: w.safety_available ?? false)
            selectedRouteIndex = 0
            currentRoute = first.route
            return true
        } catch {
            print("planRoute error: \(error)")
            routeError = Self.message(for: error)
            return false
        }
    }

    #if DEBUG
    private func mockPlan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async throws -> RoutePlanWire {
        func line(_ pts: [CLLocationCoordinate2D]) -> [[Double]] {
            var out: [[Double]] = []
            for (a, b) in zip(pts, pts.dropFirst()) {
                for k in 0..<20 {
                    let t = Double(k) / 20
                    out.append([a.longitude + (b.longitude - a.longitude) * t, a.latitude + (b.latitude - a.latitude) * t])
                }
            }
            out.append([pts.last!.longitude, pts.last!.latitude])
            return out
        }
        let lines = [
            line([from, .init(latitude: to.latitude, longitude: from.longitude), to]),
            line([from, to]),
            line([from, .init(latitude: from.latitude, longitude: to.longitude), to]),
        ]
        struct SafetyArgs: Encodable { let p_city: String; let p_routes: [[[Double]]] }
        struct ParkArgs: Encodable { let p_city: String; let p_lat: Double; let p_lng: Double }
        struct Rated: Decodable { let routes: [Opt] ; struct Opt: Decodable {
            let safety_score: Int; let protected_m: Double; let calm_m: Double; let prohibited_m: Double
            let fatal_count: Int; let injured_count: Int; let accidents: [RouteAccident]; let length_m: Double } }
        struct Park: Decodable { let parking: [RouteParking]; let thefts_12m_near_destination: Int }
        let rated: Rated = try await supabase.rpc("route_safety", params: SafetyArgs(p_city: appCity, p_routes: lines)).execute().value
        let park: Park = try await supabase.rpc("parking_near", params: ParkArgs(p_city: appCity, p_lat: to.latitude, p_lng: to.longitude)).execute().value
        var opts: [[String: Any]] = zip(lines, rated.routes).map { l, r in
            ["coordinates": l, "distance_m": r.length_m, "duration_s": r.length_m / 4.2, "labels": [String](),
             "safety_score": r.safety_score, "protected_m": r.protected_m, "calm_m": r.calm_m,
             "prohibited_m": r.prohibited_m, "fatal_count": r.fatal_count, "injured_count": r.injured_count,
             "accidents": r.accidents.map { ["id": $0.id, "type": $0.type, "title": $0.title, "lat": $0.lat,
                                              "lng": $0.lng, "date": $0.date ?? "", "along_m": $0.along_m ?? 0] }]
        }
        let fastest = opts.indices.min { (opts[$0]["duration_s"] as! Double) < (opts[$1]["duration_s"] as! Double) }!
        opts[fastest]["labels"] = ["fastest"]
        let safest = opts.indices.max { (opts[$0]["safety_score"] as! Int) < (opts[$1]["safety_score"] as! Int) }!
        opts[safest]["labels"] = (opts[safest]["labels"] as! [String]) + ["safest"]
        let ordered = [opts[safest]] + opts.indices.filter { $0 != safest }.map { opts[$0] }
        let json: [String: Any] = [
            "routes": ordered,
            "parking": park.parking.map { ["id": $0.id, "title": $0.title, "lat": $0.lat, "lng": $0.lng,
                                           "distance_m": $0.distance_m, "thefts_12m": $0.thefts_12m] },
            "thefts_12m_near_destination": park.thefts_12m_near_destination,
            "safety_available": true, "profile": "cycling-regular"]
        return try JSONDecoder().decode(RoutePlanWire.self, from: JSONSerialization.data(withJSONObject: json))
    }
    #endif

    @MainActor
    func selectRouteOption(_ index: Int) {
        guard let plan = routePlan, plan.options.indices.contains(index) else { return }
        selectedRouteIndex = index
        currentRoute = plan.options[index].route
    }

    @MainActor
    func endRoutePlan() {
        routePlan = nil
        selectedRouteIndex = 0
        clearBikeRoute()
    }

    /// Address search through the edge function (OpenRouteService geocoder).
    func searchPlaces(_ text: String, near: CLLocationCoordinate2D?) async throws -> [PlaceResult] {
        struct Body: Encodable {
            let action = "search"
            let text: String
            let focus_lat: Double?
            let focus_lng: Double?
        }
        let w: SearchWire = try await supabase.functions.invoke(
            "bike-route",
            options: .init(body: Body(text: text, focus_lat: near?.latitude, focus_lng: near?.longitude)))
        return w.results.map {
            let sub = $0.label.hasPrefix($0.name)
                ? String($0.label.dropFirst($0.name.count)).trimmingCharacters(in: CharacterSet(charactersIn: ", "))
                : $0.label
            return PlaceResult(name: $0.name, subtitle: sub,
                               coordinate: .init(latitude: $0.lat, longitude: $0.lng), emoji: "📍")
        }
    }
}

/// Latest position the map has seen (the map keeps tracking the user).
enum LastKnownLocation {
    nonisolated(unsafe) static var coordinate: CLLocationCoordinate2D?
}

/// Best-known current location (nil if location is off).
@MainActor
func currentDeviceLocation() -> CLLocationCoordinate2D? {
    if let c = LastKnownLocation.coordinate { return c }
    let m = CLLocationManager()
    if m.authorizationStatus == .notDetermined { m.requestWhenInUseAuthorization() }
    return m.location?.coordinate
}

// MARK: - Apple Maps place search (addresses and establishments)

@MainActor
/// Apple Maps autocomplete limited to Greater São Paulo (RMSP).
/// Suggestions from other cities (or same-name streets elsewhere in Brazil)
/// are dropped, and a picked place is checked against the official boundary.
final class PlaceCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    @Published var failed = false
    @Published var nothingFound = false
    private var checked: [String: Bool] = [:]
    private var lookup: Task<Void, Never>?
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
        // A box around Greater São Paulo; places in the box but in other
        // cities (Santos, Jundiaí…) are filtered out below.
        completer.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 38.905, longitude: -77.035),
            latitudinalMeters: 32_000, longitudinalMeters: 41_000)
        if #available(iOS 18.0, *) { completer.regionPriority = .required }
    }

    func update(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        lookup?.cancel()
        nothingFound = false
        if q.count < 3 { results = []; completer.cancel(); return }
        completer.queryFragment = q
    }

    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale.app)
    }

    /// true when the text says it is in DC ("..., Washington, DC"), nil when
    /// the place itself has to be looked up (Virginia, Maryland, shops...).
    private static func insideByText(_ c: MKLocalSearchCompletion) -> Bool? {
        c.subtitle.range(of: #"Washington, (DC|D\.C\.)"#, options: .regularExpression) != nil ? true : nil
    }

    private static func key(_ c: MKLocalSearchCompletion) -> String { c.title + "|" + c.subtitle }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated {
            self.failed = false
            self.lookup?.cancel()
            // Never suggest the state/city "São Paulo" itself.
            let all = completer.results.filter { !["washington", "washington dc", "washington, dc"].contains(Self.fold($0.title)) }
            self.show(all)
            let unknown = all.filter { self.isInside($0) == nil }.prefix(6)
            self.nothingFound = self.results.isEmpty && unknown.isEmpty
            guard !unknown.isEmpty else { return }
            // The text doesn't say which city: check where the place really is
            // before suggesting it. Waits for a pause in typing.
            self.lookup = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                for c in unknown {
                    guard !Task.isCancelled, let self else { return }
                    let found = try? await MKLocalSearch(request: .init(completion: c)).start()
                    guard !Task.isCancelled else { return }
                    if let at = found?.mapItems.first?.placemark.coordinate {
                        self.checked[Self.key(c)] = DCBounds.insideCity(at)
                        self.show(all)
                    }
                }
                self?.nothingFound = self?.results.isEmpty ?? false
            }
        }
    }

    private func isInside(_ c: MKLocalSearchCompletion) -> Bool? {
        Self.insideByText(c) ?? checked[Self.key(c)]
    }

    /// Only places known to be inside Greater São Paulo.
    private func show(_ all: [MKLocalSearchCompletion]) {
        results = Array(all.filter { isInside($0) == true }.prefix(8))
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated { self.failed = true }
    }

    /// Turns a suggestion into a coordinate; nil if it is outside the city.
    func resolve(_ c: MKLocalSearchCompletion) async -> RouteEndpoint? {
        let request = MKLocalSearch.Request(completion: c)
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first,
              DCBounds.insideCity(item.placemark.coordinate) else { return nil }
        return RouteEndpoint(name: c.title, coordinate: item.placemark.coordinate)
    }
}

// MARK: - "De onde / Para onde" search (like Google Maps)

struct RouteSearchView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var completer = PlaceCompleter()

    enum Field: Hashable { case from, to }
    /// nil = "Minha localização"
    @State private var from: RouteEndpoint?
    @State private var to: RouteEndpoint?
    @State private var fromText = ""
    @State private var toText = ""
    @State private var active: Field = .to
    @State private var planningName: String?
    @State private var resolving = false
    @FocusState private var focus: Field?
    @ObservedObject private var savedStore = SavedRoutesStore.shared

    private var query: String { active == .from ? fromText : toText }

    private var poiMatches: [POI] {
        let q = query.trimmingCharacters(in: .whitespaces)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard q.count >= 2 else { return [] }
        let matches = appState.pois
            // Only places a cyclist would ride to.
            .filter { $0.poiType.canBeFavorite && DCBounds.insideCity($0.coordinate) }
            .filter { $0.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).contains(q) }
        // Favorites first.
        let favs = matches.filter { appState.favoriteIds.contains($0.id) }
        let rest = matches.filter { !appState.favoriteIds.contains($0.id) }
        return Array((favs + rest).prefix(6))
    }

    /// Shown before the person types anything: their favorite places.
    private var favoritePOIs: [POI] {
        appState.pois
            .filter { appState.favoriteIds.contains($0.id) }
            .sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        VStack(spacing: 4) {
                            Circle().stroke(Color.blue, lineWidth: 3).frame(width: 12, height: 12)
                            ForEach(0..<3, id: \.self) { _ in
                                Circle().fill(Color.secondary.opacity(0.5)).frame(width: 3, height: 3)
                            }
                            Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
                        }
                        VStack(spacing: 0) {
                            field(.from, text: $fromText,
                                  placeholder: L("My location", "Mi ubicación"),
                                  placeholderColor: .blue)
                            Divider()
                            field(.to, text: $toText,
                                  placeholder: L("Where to? Address or place", "¿A dónde? Dirección o lugar"),
                                  placeholderColor: Color(.placeholderText))
                        }
                        Button(action: swap) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.body.weight(.semibold))
                                .frame(width: 36, height: 36)
                                .background(Color(.secondarySystemBackground), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Swap start and destination", "Invertir origen y destino"))
                    }
                } footer: {
                    Text(L("The route favors bike lanes and warns you about crash spots.", "La ruta prioriza ciclovías y avisa sobre lugares con accidentes."))
                }

                if let err = appState.routeError {
                    Section { Label(err, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }

                if active == .from {
                    Section {
                        Button {
                            from = nil; fromText = ""
                            next()
                        } label: {
                            Label(L("My location", "Mi ubicación"), systemImage: "location.fill")
                                .foregroundStyle(.blue)
                        }
                    }
                }

                if query.trimmingCharacters(in: .whitespaces).count < 2
                    && appState.currentUserId != nil && !savedStore.routes.isEmpty {
                    Section {
                        ForEach(savedStore.routes) { r in
                            resultRow(emoji: "🔖", name: r.name, subtitle: r.subtitle) {
                                Task { await planSaved(r) }
                            }
                            .contextMenu {
                                Button(L("Delete", "Eliminar"), systemImage: "trash", role: .destructive) {
                                    Task { await savedStore.delete(r) }
                                }
                            }
                            .swipeActions {
                                Button(L("Delete", "Eliminar"), role: .destructive) {
                                    Task { await savedStore.delete(r) }
                                }
                            }
                        }
                    } header: {
                        Label(L("Saved routes", "Rutas guardadas"), systemImage: "bookmark.fill")
                    }
                }

                if query.trimmingCharacters(in: .whitespaces).count < 2 && !favoritePOIs.isEmpty {
                    Section {
                        ForEach(favoritePOIs) { poi in
                            resultRow(emoji: poi.poiType.emoji, name: poi.title,
                                      subtitle: "♥︎ " + poi.poiType.label) {
                                choose(RouteEndpoint(name: poi.title, coordinate: poi.coordinate))
                            }
                        }
                    } header: {
                        Label(L("My favorites", "Mis favoritos"), systemImage: "heart.fill")
                    }
                }
                if !poiMatches.isEmpty {
                    Section(L("Map places", "Lugares del mapa")) {
                        ForEach(poiMatches) { poi in
                            let fav = appState.favoriteIds.contains(poi.id)
                            resultRow(emoji: poi.poiType.emoji, name: poi.title,
                                      subtitle: (fav ? L("♥︎ Favorite · ", "♥︎ Favorito · ") : "") + poi.poiType.label) {
                                choose(RouteEndpoint(name: poi.title, coordinate: poi.coordinate))
                            }
                        }
                    }
                }
                if !completer.results.isEmpty {
                    Section(L("Addresses and places", "Direcciones y lugares")) {
                        ForEach(Array(completer.results.enumerated()), id: \.offset) { _, c in
                            resultRow(emoji: "📍", name: c.title, subtitle: c.subtitle) {
                                Task {
                                    resolving = true
                                    if let e = await completer.resolve(c) { choose(e) }
                                    else { appState.routeError = L("This place is outside the DC area.", "Este lugar está fuera del área de Washington, DC.") }
                                    resolving = false
                                }
                            }
                        }
                    }
                } else if (completer.failed || completer.nothingFound) && query.count >= 3 && poiMatches.isEmpty {
                    Section { Text(L("Nothing found in the DC area. Try another name or address.", "No se encontró nada en el área de Washington, DC. Prueba con otro nombre o dirección.")).foregroundStyle(.secondary) }
                }
            }
            .disabled(planningName != nil || resolving)
            .overlay {
                if let name = planningName {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text(L("Calculating routes to\n\(name)…", "Calculando rutas a\n\(name)…"))
                            .multilineTextAlignment(.center).font(.subheadline)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .navigationTitle(L("Plan route", "Planear ruta"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Close", "Cerrar")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if to != nil { Button(L("Route", "Ruta")) { Task { await plan() } }.fontWeight(.semibold) }
                }
            }
            .onAppear {
                appState.routeError = nil
                focus = .to
            }
            .task { await savedStore.load() }
            .onChange(of: focus) { if let f = focus { active = f; completer.update(query) } }
            .onChange(of: fromText) {
                if fromText != from?.name { from = nil }
                if active == .from { completer.update(fromText) }
            }
            .onChange(of: toText) {
                if toText != to?.name { to = nil }
                if active == .to { completer.update(toText) }
            }
        }
    }

    private func field(_ f: Field, text: Binding<String>, placeholder: String, placeholderColor: Color) -> some View {
        TextField("", text: text, prompt: Text(placeholder).foregroundStyle(placeholderColor))
            .focused($focus, equals: f)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(f == .from ? .next : .route)
            .padding(.vertical, 10)
            .fontWeight(active == f ? .semibold : .regular)
    }

    private func choose(_ e: RouteEndpoint) {
        appState.routeError = nil
        if active == .from {
            from = e; fromText = e.name
        } else {
            to = e; toText = e.name
        }
        next()
    }

    /// After a choice: go fill the other field, or plan when both are set.
    private func next() {
        if active == .from && to == nil {
            focus = .to
        } else if to != nil {
            Task { await plan() }
        } else {
            focus = .to
        }
    }

    private func swap() {
        let mine = currentDeviceLocation().map { RouteEndpoint(name: L("My location", "Mi ubicación"), coordinate: $0) }
        let oldFrom = from ?? mine
        let oldTo = to
        from = oldTo; fromText = oldTo?.name ?? ""
        if let f = oldFrom, f.name == L("My location", "Mi ubicación") { to = f; toText = f.name }
        else { to = oldFrom; toText = oldFrom?.name ?? "" }
        if from?.name == L("My location", "Mi ubicación") { from = nil; fromText = "" }
    }

    private func resultRow(emoji: String, name: String, subtitle: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(emoji).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(.primary).lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: active == .from ? "circle.circle" : "arrow.triangle.turn.up.right.circle.fill")
                    .foregroundStyle(.blue).font(.title3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Saved route: plan it right away (no start saved = current location).
    private func planSaved(_ r: SavedRoute) async {
        appState.routeError = nil
        let start: CLLocationCoordinate2D
        if let f = r.fromCoordinate { start = f }
        else if let here = currentDeviceLocation() { start = here }
        else {
            appState.routeError = L("Turn on location or choose a starting point.", "Activa la ubicación o elige un punto de partida.")
            return
        }
        planningName = r.to_name
        let ok = await appState.planRoute(from: start, to: r.toCoordinate, destinationName: r.to_name,
                                          originName: r.fromCoordinate == nil ? L("My location", "Mi ubicación") : r.fromLabel)
        planningName = nil
        if ok { dismiss() }
    }

    private func plan() async {
        guard let to else { focus = .to; return }
        let start: CLLocationCoordinate2D
        if let from { start = from.coordinate }
        else if let here = currentDeviceLocation() { start = here }
        else {
            appState.routeError = L("Turn on location or choose a starting point.", "Activa la ubicación o elige un punto de partida.")
            focus = .from
            return
        }
        planningName = to.name
        let ok = await appState.planRoute(from: start, to: to.coordinate, destinationName: to.name,
                                          originName: from?.name ?? L("My location", "Mi ubicación"))
        planningName = nil
        if ok { dismiss() }
    }
}

// MARK: - Route panel (bottom card)

struct RoutePlanPanel: View {
    @ObservedObject var appState: AppState
    let plan: RoutePlan
    @State private var showAccidents = false
    @State private var replanning = false

    private var selected: RouteOption? {
        plan.options.indices.contains(appState.selectedRouteIndex)
            ? plan.options[appState.selectedRouteIndex] : plan.options.first
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.secondary.opacity(0.4)).frame(width: 36, height: 5).padding(.top, 8)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("From: \(plan.originName)", "Desde: \(plan.originName)")).font(.caption).foregroundStyle(Color(.secondaryLabel)).lineLimit(1)
                    Text(plan.destinationName).font(.headline).lineLimit(2)
                }
                Spacer()
                if replanning || appState.routeLoading { ProgressView().padding(.trailing, 6) }
                SaveRouteButton(appState: appState, plan: plan)
                Button { appState.endRoutePlan() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.bordered).tint(.secondary)
                    .accessibilityLabel(L("End route", "Terminar ruta"))
            }
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)

            // Strava-style: ride it, recording, with the route as a guide.
            if appState.currentUserId != nil {
                Button {
                    RideRecorder.shared.guide = selected?.route.coordinates ?? []
                    if !RideRecorder.shared.isActive { RideRecorder.shared.start() }
                    if RideRecorder.shared.permissionDenied {
                        RideRecorder.shared.permissionDenied = false
                        appState.showToast(L("Turn on location in Settings to record the ride.", "Activa la ubicación en Ajustes para grabar el paseo."))
                        return
                    }
                    appState.showRideRecorder = true
                } label: {
                    Label(RideRecorder.shared.isActive ? L("Back to ride", "Volver al paseo") : L("Start ride on this route", "Iniciar paseo en esta ruta"),
                          systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(.green)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let err = appState.routeError {
                        Label(err, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                    }
                    options
                    if let s = selected, !s.criticalPoints.isEmpty {
                        CriticalPointsRouteSection(appState: appState, points: s.criticalPoints)
                            .id(s.id)
                    }
                    if let s = selected, s.elevation.count >= 2 { elevationChart(s) }
                    parking
                    if plan.safetyAvailable, let s = selected { warnings(for: s) }
                }
                .padding(16)
            }
        }
        .frame(maxHeight: 460)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.2), radius: 10, y: -2)
        .padding(.horizontal, 8)
    }

    /// Titles only state facts: the most bike lanes and/or the quickest.
    private func title(of o: RouteOption) -> String {
        guard plan.options.count > 1 else { return L("🚲 Suggested route", "🚲 Ruta sugerida") }
        let maxLanes = plan.options.map(\.laneShare).max() ?? 0
        let minTime = plan.options.map(\.route.durationSeconds).min() ?? 0
        let lanes = maxLanes > 0 && o.laneShare == maxLanes
        let fastest = o.route.durationSeconds == minTime
        switch (lanes, fastest) {
        case (true, true):  return L("🚲 More bike lanes and faster", "🚲 Más ciclovías y más rápida")
        case (true, false): return L("🚲 More bike lanes", "🚲 Más ciclovías")
        case (false, true): return L("⚡ Faster", "⚡ Más rápida")
        default:
            // Strictly fewer critical areas than every other option.
            let least = plan.options.map(\.hotspots).min() ?? 0
            let single = plan.options.filter { $0.hotspots == least }.count == 1
            return single && o.hotspots == least ? L("⚠️ Fewer danger areas", "⚠️ Menos zonas peligrosas") : L("Alternative", "Alternativa")
        }
    }

    // Route option cards
    private var options: some View {
        VStack(spacing: 8) {
            ForEach(plan.options) { o in
                let isSel = o.id == selected?.id
                Button { appState.selectRouteOption(plan.options.firstIndex(of: o) ?? 0) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(title(of: o)).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(o.route.durationLabel) · \(o.route.distanceLabel)")
                                .font(.subheadline.weight(.semibold))
                        }
                        if plan.safetyAvailable {
                            HStack(spacing: 8) {
                                Text(o.infraLabel.text).font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(o.infraLabel.color.opacity(0.18), in: Capsule())
                                    .foregroundStyle(o.infraLabel.color)
                                Text(L("\(o.laneShare)% on bike lanes", "\(o.laneShare)% en ciclovía"))
                                    .font(.caption).foregroundStyle(Color(.secondaryLabel))
                                Spacer()
                            }
                        }
                        if let up = o.ascentM {
                            Text(L("↗ \(Int(up * 3.28084)) ft climb · ↘ \(Int((o.descentM ?? 0) * 3.28084)) ft descent", "↗ \(Int(up * 3.28084)) ft de subida · ↘ \(Int((o.descentM ?? 0) * 3.28084)) ft de bajada"))
                                .font(.caption).foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(10)
                    .background(isSel ? Color.blue.opacity(0.12) : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .stroke(isSel ? Color.blue : .clear, lineWidth: 2))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func warnings(for o: RouteOption) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("About the route", "Sobre el recorrido")).font(.subheadline.weight(.semibold))
            if o.hasProhibited {
                warningRow("🚫", L("Stretch on a road closed to bikes", "Tramo en vía prohibida para bicis"), .red)
            }
            if o.laneShare >= 60 {
                warningRow("🚲", L("Stretches with lots of bike infrastructure", "Tramos con mucha infraestructura ciclista"), .green)
            } else if o.laneShare < 20 {
                warningRow("🛣️", L("Stretches with no bike infrastructure on your route", "Tramos sin infraestructura ciclista en tu recorrido"), .orange)
            }
            if o.accidents.count >= 3 {
                warningRow("⚠️", L("Stretches with a high crash rate on your route", "Tramos con alto índice de accidentes en tu recorrido"), .orange)
            } else if !o.accidents.isEmpty {
                warningRow("⚠️", L("Stretches with reported crashes on your route", "Tramos con accidentes registrados en tu recorrido"), .orange)
            } else {
                warningRow("📉", L("Stretches with a low rate of reported crashes", "Tramos con bajo índice de accidentes registrados"), .green)
            }
            if !o.accidents.isEmpty {
                DisclosureGroup(isExpanded: $showAccidents) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(o.accidents) { a in
                            Button { appState.centerOnCoordinate = a.coordinate } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text(a.emoji)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(a.isFatal ? L("Fatal crash", "Accidente fatal") : L("Crash with injuries", "Accidente con heridos"))
                                            .font(.footnote.weight(.semibold))
                                        Text([a.dateLabel, a.alongLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(Color(.secondaryLabel))
                                    }
                                    Spacer()
                                    Image(systemName: "scope").foregroundStyle(.blue)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(L("See crashes along the way (\(o.accidents.count))", "Ver accidentes en el camino (\(o.accidents.count))")).font(.footnote)
                }
            }
            Text(L("Crashes can happen anywhere. Ride carefully.", "Los accidentes pueden ocurrir en cualquier tramo. Pedalea con atención."))
                .font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
    }

    private func warningRow(_ emoji: String, _ text: String, _ color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(emoji)
            Text(text).font(.footnote).foregroundStyle(color)
        }
    }

    // Elevation profile (like Strava)
    private func elevationChart(_ o: RouteOption) -> some View {
        let minE = o.elevation.map { $0.elevation * 3.28084 }.min() ?? 0
        let maxE = o.elevation.map { $0.elevation * 3.28084 }.max() ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L("Elevation", "Altimetría")).font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(minE))–\(Int(maxE)) ft").font(.caption).foregroundStyle(Color(.secondaryLabel))
            }
            Chart(o.elevation) { p in
                AreaMark(x: .value("km", p.distance / 1000 * milesPerKm),
                         yStart: .value("base", minE - 5),
                         yEnd: .value("ft", p.elevation * 3.28084))
                    .foregroundStyle(LinearGradient(colors: [.orange.opacity(0.6), .orange.opacity(0.1)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("km", p.distance / 1000 * milesPerKm), y: .value("ft", p.elevation * 3.28084))
                    .foregroundStyle(.orange)
            }
            .chartYScale(domain: (minE - 5)...(maxE + 5))
            .chartXScale(domain: 0...max(0.1, (o.elevation.last?.distance ?? 0) / 1000 * milesPerKm))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(); AxisValueLabel { if let d = v.as(Double.self) {
                    let total = (o.elevation.last?.distance ?? 0) / 1000 * milesPerKm
                    Text(total < 3 ? String(format: "%.1f mi", d)
                                   : String(format: "%.0f mi", d))
                } } } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .frame(height: 80)
        }
    }

    // Bike racks near the destination: ride to one of them instead.
    private var parking: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let orig = plan.originalDestination {
                HStack(spacing: 8) {
                    Text("🚲").font(.title3)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("Heading to the bike rack", "Rumbo al biciestacionamiento")).font(.footnote.weight(.semibold))
                        Text(L("near \(orig.name)", "cerca de \(orig.name)")).font(.caption).foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer()
                    Button(L("Go to destination", "Ir al destino")) {
                        Task {
                            replanning = true
                            _ = await appState.planRoute(from: plan.origin, to: orig.coordinate,
                                                         destinationName: orig.name, originName: plan.originName)
                            replanning = false
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .disabled(replanning)
                }
                .padding(10)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Text(plan.parking.isEmpty ? L("Where to park", "Dónde estacionar") : L("🚲 Bike racks near the destination", "🚲 Biciestacionamientos cerca del destino"))
                    .font(.subheadline.weight(.semibold))
                TheftRiskCard(coordinate: plan.destination, style: .line)
                if plan.theftsNearDestination > 0 {
                    warningRow("🔒", L("\(plan.theftsNearDestination) bike \(plan.theftsNearDestination == 1 ? "theft reported" : "thefts reported") near the destination in the last 12 months", "\(plan.theftsNearDestination) \(plan.theftsNearDestination == 1 ? "robo de bici registrado" : "robos de bici registrados") cerca del destino en los últimos 12 meses"), .red)
                }
                if plan.parking.isEmpty {
                    Text(L("No bike racks listed within a quarter mile of the destination.", "No hay biciestacionamientos registrados a menos de un cuarto de milla del destino."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(plan.parking.prefix(3)) { p in
                    HStack(alignment: .center, spacing: 10) {
                        Text("🚲").font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.title).font(.footnote.weight(.semibold)).lineLimit(2)
                            HStack(spacing: 6) {
                                Text(L("\(Int(p.distance_m * 3.28084)) ft from destination", "a \(Int(p.distance_m * 3.28084)) pies del destino"))
                                if let risk = TheftRiskStore.shared.risk(at: p.coordinate) {
                                    Text(L("· theft risk \(risk.text)/10", "· riesgo de robo \(risk.text)/10")).foregroundStyle(risk.color)
                                }
                            }
                            .font(.caption).foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        Button(L("Go here", "Ir aquí")) {
                            Task {
                                replanning = true
                                _ = await appState.planRoute(
                                    from: plan.origin, to: p.coordinate, destinationName: p.title,
                                    originName: plan.originName,
                                    originalDestination: RouteEndpoint(name: plan.destinationName,
                                                                       coordinate: plan.destination))
                                replanning = false
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small).tint(.green)
                        .disabled(replanning)
                    }
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}

// MARK: - Map overlays for the plan

final class AltRoutePolyline: MKPolyline {}

final class RouteMarkerAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let emoji: String
    let color: UIColor
    let title: String?
    init(coordinate: CLLocationCoordinate2D, emoji: String, color: UIColor, title: String?) {
        self.coordinate = coordinate; self.emoji = emoji; self.color = color; self.title = title
    }
}
