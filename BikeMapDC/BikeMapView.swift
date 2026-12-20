import SwiftUI
import MapKit
import CoreLocation
import Combine

// MARK: - UIViewRepresentable

struct BikeMapView: UIViewRepresentable {
    @ObservedObject var appState: AppState
    /// Perfil → "Mapa escuro à noite" (Achievements.swift).
    @AppStorage(nightMapKey) private var nightMap = true

    /// Dark map from 18:00 to 06:00 when the toggle is on; otherwise follow the phone.
    static func mapStyle(nightMap: Bool, now: Date = Date()) -> UIUserInterfaceStyle {
        guard nightMap else { return .unspecified }
        let h = Calendar.current.component(.hour, from: now)
        return (h >= 18 || h < 6) ? .dark : .unspecified
    }

    func makeCoordinator() -> Coordinator { Coordinator(appState: appState) }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.showsCompass = false

        // Initial region: 200m zoom. If we already have a user location
        // and the user is within Greater São Paulo, center on them.
        // Otherwise center on MASP (Av. Paulista 1578 — central landmark of SP).
        let downtown = DCBounds.center
        var initialCenter = downtown
        if let userCoord = CLLocationManager().location?.coordinate,
           DCBounds.contains(userCoord) {
            initialCenter = userCoord
        }
        mapView.setRegion(
            MKCoordinateRegion(center: initialCenter,
                               latitudinalMeters: 800, longitudinalMeters: 800),
            animated: false)

        // Map tap for picking mode
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.delegate = context.coordinator
        mapView.addGestureRecognizer(tap)

        context.coordinator.setupInfra()
        context.coordinator.mapView = mapView

        // Re-check the night style every minute (18:00 / 06:00 switch).
        mapView.overrideUserInterfaceStyle = Self.mapStyle(nightMap: nightMap)
        context.coordinator.nightTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak mapView] _ in
            let on = UserDefaults.standard.object(forKey: nightMapKey) as? Bool ?? true
            let style = BikeMapView.mapStyle(nightMap: on)
            MainActor.assumeIsolated {
                if mapView?.overrideUserInterfaceStyle != style { mapView?.overrideUserInterfaceStyle = style }
            }
        }

        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        let c = context.coordinator
        let style = Self.mapStyle(nightMap: nightMap)
        if mapView.overrideUserInterfaceStyle != style { mapView.overrideUserInterfaceStyle = style }
        // Reload infra polylines if Supabase data just arrived
        if !appState.infraFeatures.isEmpty && c.infraLoadedFromSupabase == false {
            c.infraLoadedFromSupabase = true
            c.reloadInfra(mapView: mapView)
        }
        c.syncInfra(mapView: mapView, visibility: appState.layerVisibility)
        c.syncPOIs(mapView: mapView, pois: appState.pois, visibility: appState.layerVisibility,
                   onlyIds: appState.onlyFavorites ? appState.favoriteIds : nil)
        c.syncRoadIssues(mapView: mapView, issues: appState.roadIssues,
                         visible: appState.showRoadIssuesLayer)
        c.syncCriticalAreas(mapView: mapView,
                            visible: (appState.layerVisibility[criticalAreasLayerKey] ?? true)
                                && !(appState.layerVisibility[theftRiskLayerKey] ?? false) && appState.riskOnMap == nil)   // would cover it
        let app = appState
        c.riskMaps.sync(mapView) { [weak app] k in app?.layerVisibility[k.layerKey] ?? false }

        c.syncTheftRisk(mapView: mapView, visibility: appState.layerVisibility)

        if appState.shouldCenterOnUser {
            if let userCoord = mapView.userLocation.location?.coordinate {
                // Zooms in when the map is far away; keeps a closer zoom.
                if mapView.region.span.latitudeDelta > 0.02 {
                    mapView.setRegion(MKCoordinateRegion(center: userCoord, latitudinalMeters: 1200,
                                                         longitudinalMeters: 1200), animated: true)
                } else {
                    mapView.setCenter(userCoord, animated: true)
                }
            }
            DispatchQueue.main.async { self.appState.shouldCenterOnUser = false }
        }

        if let target = appState.centerOnCoordinate {
            mapView.setRegion(
                MKCoordinateRegion(center: target,
                                   latitudinalMeters: 300, longitudinalMeters: 300),
                animated: true
            )
            DispatchQueue.main.async { self.appState.centerOnCoordinate = nil }
        }

        if appState.zoomDelta != 0 {
            var region = mapView.region
            let factor = appState.zoomDelta > 0 ? 0.5 : 2.0
            region.span.latitudeDelta  = min(max(region.span.latitudeDelta  * factor, 0.002), 60)
            region.span.longitudeDelta = min(max(region.span.longitudeDelta * factor, 0.002), 60)
            mapView.setRegion(region, animated: true)
            DispatchQueue.main.async { self.appState.zoomDelta = 0 }
        }

        // Sync the current bike route overlay (Phase 2). When the route
        // changes, remove the old polyline and add the new one; when the
        // route is cleared (nil), remove the existing overlay.
        c.syncRoute(mapView: mapView, route: appState.currentRoute)
        c.syncPlan(mapView: mapView, plan: appState.routePlan, selected: appState.selectedRouteIndex)
    }
}

// MARK: - Coordinator

final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate,
                         CLLocationManagerDelegate {
    weak var mapView: MKMapView?
    var appState: AppState
    var nightTimer: Timer?
    deinit { nightTimer?.invalidate() }

    // Infra overlays, keyed by InfraType.rawValue
    private var infraPolylines: [String: [BikePolyline]] = [:]
    private var infraOnMap: Set<String> = []
    var infraLoadedFromSupabase = false

    // POI annotations, keyed by poi.id
    private var poiAnnotations: [String: POIAnnotation] = [:]

    // Road problem markers (buraco, obra…), keyed by issue id
    private var roadIssueAnnotations: [UUID: RoadIssueAnnotation] = [:]

    // Current route overlay (Phase 2). Kept as a strong reference so we can
    // remove it deterministically when the route changes or is cleared.
    private var routePolyline: RoutePolyline?

    // Safe-route plan: the other options (grey) and accident/parking markers.
    private var planOverlays: [AltRoutePolyline] = []
    private var planMarkers: [RouteMarkerAnnotation] = []
    private var criticalCircles: [CriticalPointCircle] = []
    private var planKey: String?

    // Initial centering on user
    private var didCenterOnUser = false
    private let locationManager = CLLocationManager()

    init(appState: AppState) {
        self.appState = appState
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.requestWhenInUseAuthorization()
    }

    // Called when permission is granted (or already granted) — start getting location
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse ||
           manager.authorizationStatus == .authorizedAlways {
            manager.requestLocation()
        }
    }

    // Called with a single location fix — center the map once, then stop.
    // Apenas centraliza no usuário se ele estiver dentro da Grande SP; caso
    // contrário, mantém o centro padrão da cidade (já setado no makeUIView).
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let c = locations.last?.coordinate { LastKnownLocation.coordinate = c }
        guard !didCenterOnUser, let loc = locations.last else { return }
        didCenterOnUser = true
        manager.stopUpdatingLocation()
        guard DCBounds.contains(loc.coordinate) else {
            // Fora da Grande SP — não recentraliza. Mantém a visão da cidade.
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let mv = self?.mapView else { return }
            // ~100 m de raio ao redor do usuário (região de 200 m × 200 m)
            let region = MKCoordinateRegion(center: loc.coordinate,
                                            latitudinalMeters: 200,
                                            longitudinalMeters: 200)
            mv.setRegion(region, animated: true)
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Silently fall back to the default SP view
    }

    // MKMapView also calls this delegate — keep as a safety net
    func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
        if let c = userLocation.location?.coordinate { LastKnownLocation.coordinate = c; SuggestionAPI.reportArea(c) }
        guard !didCenterOnUser, let loc = userLocation.location else { return }
        didCenterOnUser = true
        guard DCBounds.contains(loc.coordinate) else {
            // Fora da Grande SP — não recentraliza. Mantém a visão da cidade.
            return
        }
        // ~100 m de raio ao redor do usuário (região de 200 m × 200 m)
        let region = MKCoordinateRegion(center: loc.coordinate,
                                        latitudinalMeters: 200,
                                        longitudinalMeters: 200)
        mapView.setRegion(region, animated: true)
    }

    // MARK: Setup

    func reloadInfra(mapView: MKMapView) {
        // Remove all existing infra overlays from the map
        let toRemove = infraPolylines.values.flatMap { $0 }
        mapView.removeOverlays(toRemove)
        infraPolylines = [:]
        infraOnMap = []
        // Rebuild from Supabase data
        setupInfra()
    }

    func setupInfra() {
        let features = appState.infraFeatures.isEmpty ? MapData.infraFeatures : appState.infraFeatures
        for feature in features {
            let pl = BikePolyline(coordinates: feature.coordinates, count: feature.coordinates.count)
            pl.infraType = feature.type
            pl.featureName = feature.name
            pl.extensionKm = feature.extensionKm
            pl.reason = feature.reason
            pl.status = feature.status
            pl.forecast = feature.forecast
            infraPolylines[feature.type.rawValue, default: []].append(pl)
        }
    }

    // MARK: Sync methods

    func syncInfra(mapView: MKMapView, visibility: [String: Bool]) {
        for type in InfraType.allCases {
            let key = type.rawValue
            let shouldShow = visibility[key] ?? false
            let onMap = infraOnMap.contains(key)
            let polylines = infraPolylines[key] ?? []

            if shouldShow && !onMap {
                polylines.forEach { mapView.addOverlay($0, level: .aboveRoads) }
                infraOnMap.insert(key)
            } else if !shouldShow && onMap {
                polylines.forEach { mapView.removeOverlay($0) }
                infraOnMap.remove(key)
            }
        }
    }

    /// onlyIds: when set (favorites filter), only these points are shown.
    // Last inputs, so the points can be re-synced when the map moves.
    private var lastPOIs: [POI] = []
    private var lastVisibility: [String: Bool] = [:]
    private var lastOnlyIds: Set<String>?
    private var lastPOICount = -1
    /// Most points drawn at once; when there are more in the area, the ones
    /// closest to the center of the screen win.
    private let maxPOIsOnMap = 400

    /// Map moved/zoomed: draw the points of the new area.
    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        guard lastPOICount >= 0 else { return }
        syncPOIs(mapView: mapView, pois: lastPOIs, visibility: lastVisibility, onlyIds: lastOnlyIds)
    }

    func syncPOIs(mapView: MKMapView, pois: [POI], visibility: [String: Bool], onlyIds: Set<String>? = nil) {
        lastPOIs = pois; lastVisibility = visibility; lastOnlyIds = onlyIds; lastPOICount = pois.count
        let validIds = Set(pois.map(\.id))

        // Drop annotations for POIs that no longer exist (e.g. admin deleted them).
        // Without this, deleted points stay cached and keep being re-added to the map.
        for (poiId, ann) in poiAnnotations where !validIds.contains(poiId) {
            mapView.removeAnnotation(ann)
            poiAnnotations.removeValue(forKey: poiId)
        }

        // Add fresh annotations for any new POIs.
        for poi in pois where poiAnnotations[poi.id] == nil {
            poiAnnotations[poi.id] = POIAnnotation(poi: poi)
        }

        let onMapIds = Set(mapView.annotations.compactMap { ($0 as? POIAnnotation)?.poi.id })

        // Only the area on screen, plus a margin of half a screen on each side
        // so panning doesn't show empty spots.
        let vis = mapView.visibleMapRect
        let area = vis.insetBy(dx: -vis.width / 2, dy: -vis.height / 2)
        let center = MKMapPoint(x: vis.midX, y: vis.midY)
        let side = pow(2, ceil(log2(34 * vis.width / max(Double(mapView.bounds.width), 1))))
        var racks: [String: (id: String, d: Double)] = [:]   // one per square when zoomed out
        var inArea: [(id: String, d: Double)] = []
        for (poiId, ann) in poiAnnotations {
            // Stolen bikes from Bike Index: one summary per ZIP code (TheftRisk.swift).
            if poiId.hasPrefix("bikeindex:") { continue }
            guard (visibility[ann.poi.type] ?? false),
                  onlyIds == nil || onlyIds!.contains(poiId) else { continue }
            let p = MKMapPoint(ann.coordinate)
            guard area.contains(p) else { continue }
            if side > 256, ann.poi.poiType == .secure_parking {   // 256 = about 100 ft
                let key = "\(Int(p.x / side))/\(Int(p.y / side))"
                if let k = racks[key], k.id < poiId { continue }
                racks[key] = (poiId, p.distance(to: center))
                continue
            }
            inArea.append((poiId, p.distance(to: center)))
        }
        inArea += racks.values
        if inArea.count > maxPOIsOnMap {
            inArea.sort { $0.d < $1.d }
            inArea = Array(inArea.prefix(maxPOIsOnMap))
        }
        var wanted = Set(inArea.map(\.id))
        // Keep a selected point on the map.
        for a in mapView.selectedAnnotations { if let pa = a as? POIAnnotation { wanted.insert(pa.poi.id) } }

        var toAdd: [MKAnnotation] = []
        var toRemove: [MKAnnotation] = []
        for (poiId, ann) in poiAnnotations {
            let shouldShow = wanted.contains(poiId)
            let onMap = onMapIds.contains(poiId)
            if shouldShow && !onMap { toAdd.append(ann) }
            else if !shouldShow && onMap { toRemove.append(ann) }
        }
        if !toRemove.isEmpty { mapView.removeAnnotations(toRemove) }
        if !toAdd.isEmpty { mapView.addAnnotations(toAdd) }
    }

    // Crash areas (RiskMaps.swift).
    let riskMaps = RiskMapSync()

    // Theft risk areas and stolen bikes by ZIP code (TheftRisk.swift).
    private var riskOverlay: TheftRiskOverlay?
    private var theftMarkers: [TheftAreaAnnotation] = []
    private var riskPeriod: String?
    private var riskWatch: AnyCancellable?

    func syncTheftRisk(mapView: MKMapView, visibility: [String: Bool]) {
        let store = TheftRiskStore.shared
        if riskWatch == nil {
            riskWatch = store.$map.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak mapView] _ in
                guard let self, let mapView else { return }
                self.syncTheftRisk(mapView: mapView, visibility: self.appState.layerVisibility)
            }
            Task { await store.loadIfNeeded() }
        }
        let stamp = store.map.map { $0.from + $0.to + "\($0.zips.reduce(0) { $0 + $1.n })" }
        if stamp != riskPeriod {    // new data: draw again
            if let o = riskOverlay { mapView.removeOverlay(o); riskOverlay = nil }
            mapView.removeAnnotations(theftMarkers); theftMarkers = []
            riskPeriod = stamp
        }
        guard let m = store.map else { return }
        let showRisk = visibility[theftRiskLayerKey] ?? false
        if showRisk, riskOverlay == nil {
            let o = TheftRiskOverlay(m)
            mapView.insertOverlay(o, at: 0, level: .aboveRoads)
            riskOverlay = o
            // MapKit often doesn't draw an area layer added while the map is still: ask for it.
            for s in [0.1, 0.6, 1.5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak mapView, weak o] in
                    if let mapView, let o { mapView.renderer(for: o)?.setNeedsDisplay() }
                }
            }
        } else if !showRisk, let o = riskOverlay { mapView.removeOverlay(o); riskOverlay = nil }
        let showThefts = visibility[POIType.furto.rawValue] ?? false
        if showThefts, theftMarkers.isEmpty {
            theftMarkers = m.zips.filter { $0.n > 0 }.map(TheftAreaAnnotation.init)
            mapView.addAnnotations(theftMarkers)
        } else if !showThefts, !theftMarkers.isEmpty { mapView.removeAnnotations(theftMarkers); theftMarkers = [] }
    }

    // "Áreas críticas" layer.
    private var criticalAreaOverlays: [CriticalAreaCircle] = []
    private var criticalAreaMarkers: [CriticalAreaAnnotation] = []
    private var criticalAreasShown: [CityCriticalPoint] = []
    private var criticalAreasWatch: AnyCancellable?

    func syncCriticalAreas(mapView: MKMapView, visible: Bool) {
        let all = CriticalPointAlerts.shared
        if criticalAreasWatch == nil {
            // Redraw when the points arrive from the server.
            criticalAreasWatch = all.$points.dropFirst().receive(on: DispatchQueue.main)
                .sink { [weak self, weak mapView] _ in
                    guard let self, let mapView else { return }
                    self.syncCriticalAreas(mapView: mapView,
                        visible: (self.appState.layerVisibility[criticalAreasLayerKey] ?? true)
                            && !(self.appState.layerVisibility[theftRiskLayerKey] ?? false) && self.appState.riskOnMap == nil)
                }
            Task { await all.loadIfNeeded() }
        }
        let wanted = visible ? all.points : []
        guard wanted != criticalAreasShown else { return }
        mapView.removeOverlays(criticalAreaOverlays)
        mapView.removeAnnotations(criticalAreaMarkers)
        criticalAreaOverlays = wanted.map(CriticalAreaCircle.make)
        criticalAreaMarkers = wanted.map(CriticalAreaAnnotation.init)
        mapView.addOverlays(criticalAreaOverlays, level: .aboveRoads)
        mapView.addAnnotations(criticalAreaMarkers)
        criticalAreasShown = wanted
    }

    /// Road problems: small emoji markers with an orange ring.
    func syncRoadIssues(mapView: MKMapView, issues: [RoadIssue], visible: Bool) {
        let wanted = visible ? Dictionary(issues.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) : [:]
        for (id, ann) in roadIssueAnnotations where wanted[id] == nil || wanted[id]!.kind != ann.issue.kind {
            mapView.removeAnnotation(ann)
            roadIssueAnnotations.removeValue(forKey: id)
        }
        var added: [RoadIssueAnnotation] = []
        for (id, issue) in wanted where roadIssueAnnotations[id] == nil {
            let ann = RoadIssueAnnotation(issue: issue)
            roadIssueAnnotations[id] = ann
            added.append(ann)
        }
        if !added.isEmpty { mapView.addAnnotations(added) }
    }

    // MARK: Map tap

    @objc func handleTap(_ gesture: UITapGestureRecognizer) {
        guard let mapView else { return }
        let point = gesture.location(in: mapView)
        let coord = mapView.convert(point, toCoordinateFrom: mapView)

        switch appState.mapPickingMode {
        case .addPoint:
            DispatchQueue.main.async {
                self.appState.pendingAddCoordinate = coord
                self.appState.mapPickingMode = nil
                self.appState.showAddPoint = true
            }
        case .none:
            // Risk map on: the grade of the place that was tapped.
            guard appState.riskOnMap != nil || appState.layerVisibility[theftRiskLayerKey] ?? false else { break }
            var v = mapView.hitTest(point, with: nil)
            while let x = v { if x is MKAnnotationView { return }; v = x.superview }
            if let kind = appState.riskOnMap {
                guard RiskStore.of(kind).risk(at: coord) != nil else { break }
                DispatchQueue.main.async { self.appState.riskSpot = RiskSpot(kind: kind, coordinate: coord) }
                return
            }
            guard TheftRiskStore.shared.risk(at: coord) != nil else { break }
            DispatchQueue.main.async { self.appState.theftSpot = TheftSpot(coordinate: coord) }
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        appState.mapPickingMode != nil || appState.riskOnMap != nil || appState.layerVisibility[theftRiskLayerKey] ?? false
    }

    // MARK: MKMapViewDelegate – overlay renderer

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        if overlay is AreaRiskOverlay { return AreaRiskRenderer(overlay: overlay) }
        if overlay is TheftRiskOverlay { return TheftRiskRenderer(overlay: overlay) }
        if let area = overlay as? CriticalAreaCircle { return CriticalAreaCircle.renderer(area) }
        if let bike = overlay as? BikePolyline {
            let r = MKPolylineRenderer(polyline: bike)
            r.strokeColor = bike.infraType.uiColor
            r.lineWidth   = bike.infraType.lineWidth
            r.alpha       = 0.88
            r.lineDashPattern = bike.infraType.dashPattern
            if r.lineDashPattern != nil { r.lineCap = .butt }   // round ends turn the dashes into blobs
            return r
        }
        if let circle = overlay as? CriticalPointCircle {
            return CriticalPointCircle.renderer(circle)
        }
        if let alt = overlay as? AltRoutePolyline {
            let r = MKPolylineRenderer(polyline: alt)
            r.strokeColor = UIColor.systemGray
            r.lineWidth   = 5
            r.alpha       = 0.75
            r.lineCap     = .round
            r.lineJoin    = .round
            return r
        }
        if let route = overlay as? RoutePolyline {
            let r = MKPolylineRenderer(polyline: route)
            r.strokeColor = UIColor.systemBlue
            r.lineWidth   = 6
            r.alpha       = 0.9
            r.lineCap     = .round
            r.lineJoin    = .round
            return r
        }
        return MKOverlayRenderer(overlay: overlay)
    }

    // MARK: - Route overlay sync (Phase 2)

    /// Adds/removes the route polyline overlay so the map matches
    /// `appState.currentRoute`. Also fits the camera to the route the
    /// first time it appears.
    func syncRoute(mapView: MKMapView, route: BikeRoute?) {
        // Nothing to draw → remove any existing overlay.
        guard let route, route.coordinates.count >= 2 else {
            if let existing = routePolyline {
                mapView.removeOverlay(existing)
                routePolyline = nil
            }
            return
        }
        // Same route already on the map — nothing to do.
        if let existing = routePolyline, existing.route == route { return }
        // Replace the overlay.
        if let existing = routePolyline { mapView.removeOverlay(existing) }
        var coords = route.coordinates
        let poly = RoutePolyline(coordinates: &coords, count: coords.count)
        poly.route = route
        mapView.addOverlay(poly, level: .aboveRoads)
        routePolyline = poly
        // Fit camera to the route with a bit of padding so the endpoints
        // aren't glued to the screen edge.
        let rect = poly.boundingMapRect
        let padded = mapView.mapRectThatFits(
            rect,
            edgePadding: UIEdgeInsets(top: 120, left: 60, bottom: 220, right: 60)
        )
        mapView.setVisibleMapRect(padded, animated: true)
    }

    /// Draws the non-selected route options in grey under the selected one,
    /// plus ❌/⚠️ markers for accidents on the selected route and 🅿️ markers
    /// for bike parking near the destination.
    func syncPlan(mapView: MKMapView, plan: RoutePlan?, selected: Int) {
        let key = plan.map { p in
            "\(p.destinationName)|\(p.options.map { $0.route.coordinates.count })|\(selected)|\(routePolyline.map { ObjectIdentifier($0).hashValue } ?? 0)"
        }
        if key == planKey { return }
        planKey = key
        mapView.removeOverlays(planOverlays)
        mapView.removeAnnotations(planMarkers)
        mapView.removeOverlays(criticalCircles)
        planOverlays = []
        planMarkers = []
        criticalCircles = []
        guard let plan else { return }

        // Pontos críticos of the selected route: orange 150 m circles + ⚠️ (CriticalPoints.swift).
        if plan.options.indices.contains(selected) {
            for p in plan.options[selected].criticalPoints {
                criticalCircles.append(CriticalPointCircle.make(p.coordinate))
                planMarkers.append(RouteMarkerAnnotation(
                    coordinate: p.coordinate, emoji: "⚠️", color: .systemOrange, title: p.name))
            }
            mapView.addOverlays(criticalCircles, level: .aboveRoads)
        }

        for (i, o) in plan.options.enumerated() where i != selected {
            var coords = o.route.coordinates
            let alt = AltRoutePolyline(coordinates: &coords, count: coords.count)
            if let main = routePolyline {
                mapView.insertOverlay(alt, below: main)
            } else {
                mapView.addOverlay(alt, level: .aboveRoads)
            }
            planOverlays.append(alt)
        }
        if plan.options.indices.contains(selected) {
            for a in plan.options[selected].accidents {
                planMarkers.append(RouteMarkerAnnotation(
                    coordinate: a.coordinate, emoji: a.emoji,
                    color: a.isFatal ? .systemRed : .systemOrange,
                    title: a.isFatal ? L("Fatal crash", "Accidente fatal") : L("Crash with injuries", "Accidente con heridos")))
            }
        }
        for p in plan.parking {
            planMarkers.append(RouteMarkerAnnotation(
                coordinate: p.coordinate, emoji: "🅿️",
                color: p.thefts_12m > 0 || (TheftRiskStore.shared.risk(at: p.coordinate)?.score ?? 0) >= 8 ? .systemRed : .systemGreen, title: p.title))
        }
        planMarkers.append(RouteMarkerAnnotation(
            coordinate: plan.destination, emoji: "🏁", color: .systemBlue, title: plan.destinationName))
        mapView.addAnnotations(planMarkers)
    }

    // MARK: MKMapViewDelegate – annotation views

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        if annotation is MKUserLocation { return nil }

        if let area = annotation as? CriticalAreaAnnotation {
            let reuseId = "critical_area"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            view.annotation = annotation
            let fatal = (area.point.fatal ?? 0) > 0
            view.image = makeEmojiImage("⚠️", borderColor: fatal ? .systemRed : .systemOrange,
                                        size: 30, borderWidth: 2.5)
            view.canShowCallout = false; view.centerOffset = .zero
            view.displayPriority = .required
            view.layer.zPosition = 6
            return view
        }

        if let area = annotation as? TheftAreaAnnotation {
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: "theft_area")
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: "theft_area")
            view.annotation = annotation
            view.image = area.image
            view.canShowCallout = false
            // Zoomed out, the areas with more thefts stay on top.
            view.displayPriority = MKFeatureDisplayPriority(rawValue: 800 + Float(min(area.zip.n, 190)))
            view.collisionMode = .rectangle
            view.layer.zPosition = 7
            return view
        }

        if let marker = annotation as? RouteMarkerAnnotation {
            let reuseId = "route_marker"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            view.annotation = annotation
            view.image = makeEmojiImage(marker.emoji, borderColor: marker.color)
            view.canShowCallout = false; view.centerOffset = .zero
            view.displayPriority = .required
            view.layer.zPosition = 10
            return view
        }

        if let issueAnn = annotation as? RoadIssueAnnotation {
            let reuseId = "road_issue_\(issueAnn.issue.kind)"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            view.annotation = annotation
            view.image = makeEmojiImage(issueAnn.issue.kindValue.emoji, borderColor: .systemOrange,
                                        size: 26, borderWidth: 2.5)
            view.canShowCallout = false; view.centerOffset = .zero
            view.layer.zPosition = 5
            return view
        }

        if let poiAnn = annotation as? POIAnnotation {
            let reuseId = "poi_\(poiAnn.poi.type)"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: reuseId)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: reuseId)
            view.annotation = annotation
            view.image = makeEmojiImage(poiAnn.poi.poiType.emoji, borderColor: poiAnn.poi.poiType.uiColor)
            view.canShowCallout = false; view.centerOffset = .zero
            // With every layer on, overlapping markers hide each other when
            // zoomed out; bike racks/bike share win over the rest.
            view.collisionMode = .circle
            switch poiAnn.poi.poiType {
            case .secure_parking, .capital_bikeshare:
                view.displayPriority = .defaultHigh
            case .acidente_ferido, .acidente_morte:
                view.displayPriority = .defaultLow
            default:
                view.displayPriority = MKFeatureDisplayPriority(rawValue: 500)
            }
            return view
        }

        return nil
    }

    func mapView(_ mapView: MKMapView, didSelect annotation: MKAnnotation) {
        mapView.deselectAnnotation(annotation, animated: false)
        guard appState.mapPickingMode == nil else { return }
        if let poiAnn = annotation as? POIAnnotation {
            DispatchQueue.main.async { self.appState.selectedPOI = poiAnn.poi }
        } else if let issueAnn = annotation as? RoadIssueAnnotation {
            DispatchQueue.main.async { self.appState.selectedRoadIssue = issueAnn.issue }
        } else if let area = annotation as? TheftAreaAnnotation {
            DispatchQueue.main.async { self.appState.theftSpot = TheftSpot(coordinate: area.coordinate, zip: area.zip) }
        } else if let area = annotation as? CriticalAreaAnnotation {
            let p = area.point
            DispatchQueue.main.async {
                self.appState.showToast(L("⚠️ Danger area: \(p.name)\n\(criticalAccidentsText(p.accidents, p.fatal ?? 0)). Stay extra alert.", "⚠️ Zona peligrosa: \(p.name)\n\(criticalAccidentsText(p.accidents, p.fatal ?? 0)). Extrema la precaución."))
            }
        }
    }

    // MARK: Emoji image helper

    /// Marker images are drawn once per emoji/color/size and reused.
    private var emojiImageCache: [String: UIImage] = [:]

    private func makeEmojiImage(_ emoji: String, borderColor: UIColor = .systemRed,
                                size: CGFloat = 30, borderWidth: CGFloat = 2.0) -> UIImage {
        let key = "\(emoji)|\(borderColor.description)|\(size)|\(borderWidth)"
        if let img = emojiImageCache[key] { return img }
        let img = drawEmojiImage(emoji, borderColor: borderColor, size: size, borderWidth: borderWidth)
        emojiImageCache[key] = img
        return img
    }

    private func drawEmojiImage(_ emoji: String, borderColor: UIColor,
                                size: CGFloat, borderWidth: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: .init(width: size, height: size))
        return renderer.image { _ in
            let circle = UIBezierPath(ovalIn: .init(x: 0, y: 0, width: size, height: size))

            // White fill
            UIColor.white.setFill()
            circle.fill()

            // Coloured border
            borderColor.setStroke()
            circle.lineWidth = borderWidth
            circle.stroke()

            // Emoji
            let font = UIFont.systemFont(ofSize: size * 0.50)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let textSize = (emoji as NSString).size(withAttributes: attrs)
            let origin = CGPoint(x: (size - textSize.width) / 2, y: (size - textSize.height) / 2)
            (emoji as NSString).draw(at: origin, withAttributes: attrs)
        }
    }
}

