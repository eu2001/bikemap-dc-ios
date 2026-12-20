import SwiftUI
import MapKit
import CoreLocation
import Combine
import UserNotifications
import Supabase

// MARK: - Pontos críticos — aviso (2026-12-17)
//
// Critical points are bike-accident spots without a bike lane (≥3 accidents
// within 200 m, Infosiga 2015–2026). The route planner does NOT avoid them
// (only roads where bikes are banned are avoided, server side): the app only warns.
//
// - `bike-route` returns `hotspots` and `critical_points` per route option.
// - RPC `critical_points(p_city)` returns every point of the city, used for
//   proximity alerts while a planned route is shown or a ride is recorded.

// MARK: Models

/// A critical point on a planned route (from `bike-route`).
struct RouteCriticalPoint: Decodable, Identifiable, Equatable {
    let name: String
    let lat: Double
    let lng: Double
    let accidents: Int
    let fatal: Int?
    let years: String?
    let along_m: Double?

    var id: String { "\(lat),\(lng),\(name)" }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }

    /// "<name> · <accidents> acidentes com ciclistas<, F com morte> · a X,X km do início"
    var listLabel: String {
        var s = "\(name) · \(criticalAccidentsText(accidents, fatal ?? 0))"
        if let along_m {
            s += " · " + String(format: "%.1f", along_m / 1000 * milesPerKm)
                + L(" mi from start", " mi desde el inicio")
        }
        return s
    }
}

/// A critical point of the city (RPC `critical_points`).
struct CityCriticalPoint: Decodable, Equatable {
    let name: String
    let lat: Double
    let lng: Double
    let radius_m: Double?
    let accidents: Int
    let fatal: Int?
    let years: String?

    var key: String { "\(lat),\(lng)" }
}

/// "<accidents> acidentes com ciclistas<, F com morte>"
func criticalAccidentsText(_ accidents: Int, _ fatal: Int) -> String {
    var s = L("\(accidents) bike crashes", "\(accidents) accidentes con ciclistas")
    if fatal > 0 { s += L(", \(fatal) fatal", ", \(fatal) con muerte") }
    return s
}

let criticalPointAlertsKey = "criticalPointAlertsEnabled"

// MARK: - Route panel section

/// Yellow/orange warning row in the planned route card; tap expands the list.
struct CriticalPointsRouteSection: View {
    @ObservedObject var appState: AppState
    let points: [RouteCriticalPoint]
    @State private var expanded = false

    var body: some View {
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation { expanded.toggle() } } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(points.count == 1
                             ? L("⚠️ Your route passes 1 danger spot", "⚠️ Tu ruta pasa por 1 zona peligrosa")
                             : L("⚠️ Your route passes \(points.count) danger spots", "⚠️ Tu ruta pasa por \(points.count) zonas peligrosas"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if expanded {
                    ForEach(points) { p in
                        Button { appState.centerOnCoordinate = p.coordinate } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Text(p.listLabel)
                                    .font(.caption)
                                    .foregroundStyle(Color(.label))
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "scope").foregroundStyle(.orange)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    Text(L("Places without a bike lane and with many crashes (DC Open Data, Vision Zero). Stay alert.", "Lugares sin ciclovía y con muchos accidentes (DC Open Data, Vision Zero). Mucha atención."))
                        .font(.caption2)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
            .padding(10)
            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.6), lineWidth: 1))
        }
    }
}

// MARK: - Map overlay

/// "Áreas críticas" layer: every critical area of the city, on the main map.
let criticalAreasLayerKey = "critical_areas"

/// Circle of a critical area (orange; red if someone died there).
final class CriticalAreaCircle: MKCircle {
    var fatal = false
    static func make(_ p: CityCriticalPoint) -> CriticalAreaCircle {
        let c = CriticalAreaCircle(center: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng),
                                   radius: p.radius_m ?? 150)
        c.fatal = (p.fatal ?? 0) > 0
        return c
    }
    static func renderer(_ circle: CriticalAreaCircle) -> MKOverlayRenderer {
        let r = MKCircleRenderer(circle: circle)
        let color: UIColor = circle.fatal ? .systemRed : .systemOrange
        r.fillColor = color.withAlphaComponent(0.25)
        r.strokeColor = color.withAlphaComponent(0.9)
        r.lineWidth = 2
        return r
    }
}

/// Tappable ⚠️ marker in the middle of a critical area.
final class CriticalAreaAnnotation: NSObject, MKAnnotation {
    let point: CityCriticalPoint
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: point.lat, longitude: point.lng) }
    var title: String? { point.name }
    init(_ p: CityCriticalPoint) { point = p }
}

/// Orange semi-transparent circle (150 m) around a critical point of the shown route.
final class CriticalPointCircle: MKCircle {
    static func make(_ c: CLLocationCoordinate2D) -> CriticalPointCircle {
        CriticalPointCircle(center: c, radius: 150)
    }

    static func renderer(_ circle: CriticalPointCircle) -> MKOverlayRenderer {
        let r = MKCircleRenderer(circle: circle)
        r.fillColor = UIColor.systemOrange.withAlphaComponent(0.22)
        r.strokeColor = UIColor.systemOrange.withAlphaComponent(0.8)
        r.lineWidth = 1.5
        return r
    }
}

// MARK: - Settings toggle (Perfil → Mapa / alertas)

struct CriticalPointsToggle: View {
    @AppStorage(criticalPointAlertsKey) private var enabled = true
    var body: some View {
        Toggle(isOn: $enabled) {
            Label(L("Alert near danger spots", "Avisar cerca de zonas peligrosas"), systemImage: "exclamationmark.triangle.fill")
        }
    }
}

// MARK: - Proximity alerts

/// Warns when the user comes within 200 m of a critical point, while a planned
/// route is shown or a ride is recorded. Once per point per 30 min.
@MainActor
final class CriticalPointAlerts: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = CriticalPointAlerts()

    /// Also drawn on the map by the "Áreas críticas" layer (BikeMapView).
    @Published private(set) var points: [CityCriticalPoint] = []
    private var loaded = false
    private var loading = false
    private var lastAlert: [String: Date] = [:]
    private let cooldown: TimeInterval = 30 * 60

    private let manager = CLLocationManager()
    private var watching = false
    private var cancellable: AnyCancellable?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 15
    }

    private var enabled: Bool {
        UserDefaults.standard.object(forKey: criticalPointAlertsKey) as? Bool ?? true
    }

    /// Follows the planned route: watches the location while a route is shown.
    func attach(_ appState: AppState) {
        cancellable = appState.$routePlan
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] active in
                Task { @MainActor in self?.setWatching(active) }
            }
    }

    private func setWatching(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        if on {
            Task { await loadIfNeeded() }
            let s = manager.authorizationStatus
            if s == .authorizedWhenInUse || s == .authorizedAlways { manager.startUpdatingLocation() }
        } else {
            manager.stopUpdatingLocation()
        }
    }

    /// Loads the city's points once per session.
    func loadIfNeeded() async {
        guard !loaded, !loading else { return }
        loading = true
        defer { loading = false }
        struct Args: Encodable { let p_city: String }
        do {
            let pts: [CityCriticalPoint] = try await supabase
                .rpc("critical_points", params: Args(p_city: appCity))
                .execute().value
            points = pts
            loaded = true
        } catch {
            print("critical_points error: \(error)")
        }
    }

    /// Called for each location fix (RideAlertMonitor while recording, or this
    /// class's own location updates while a planned route is shown).
    func check(_ c: CLLocationCoordinate2D) {
        guard enabled else { return }
        guard loaded else { Task { await loadIfNeeded() }; return }
        let here = CLLocation(latitude: c.latitude, longitude: c.longitude)
        let now = Date()
        for p in points {
            let d = here.distance(from: CLLocation(latitude: p.lat, longitude: p.lng))
            guard d <= (p.radius_m ?? 150) + 50 else { continue }
            if let last = lastAlert[p.key], now.timeIntervalSince(last) < cooldown { continue }
            lastAlert[p.key] = now
            fire(p)
            return
        }
    }

    private func fire(_ p: CityCriticalPoint) {
        let title = L("⚠️ Danger spot ahead", "⚠️ Zona peligrosa adelante")
        let body = L("\(p.name): \(criticalAccidentsText(p.accidents, p.fatal ?? 0)). Stay alert.", "\(p.name): \(criticalAccidentsText(p.accidents, p.fatal ?? 0)). Mucha atención.")
        RideAlertMonitor.shared.showCritical(title + "\n" + body)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        VoiceAlerts.shared.say(L("Heads up: entering a danger area, \(p.name). Stay alert.", "Atención: entrando a una zona peligrosa, \(p.name). Mucha atención."))
        if UIApplication.shared.applicationState != .active {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let req = UNNotificationRequest(identifier: "critical_point_\(p.key)", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        guard let last = locs.last else { return }
        let c = last.coordinate
        Task { @MainActor in
            // While recording, RideRecorder already feeds the alerts.
            guard !RideRecorder.shared.isActive else { return }
            self.check(c)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            if self.watching, s == .authorizedWhenInUse || s == .authorizedAlways {
                self.manager.startUpdatingLocation()
            }
        }
    }
}
