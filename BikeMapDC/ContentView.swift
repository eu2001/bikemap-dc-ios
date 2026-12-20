import SwiftUI
import MapKit
import CoreLocation
import Combine

struct ContentView: View {
    @ObservedObject var appState: AppState
    @StateObject private var locationManager = LocationManager()
    @StateObject private var network = NetworkMonitor()
    @State private var showContact = false

    var body: some View {
        ZStack(alignment: .top) {

            // MARK: Map (full screen)
            BikeMapView(appState: appState)
                .ignoresSafeArea()
                .task {
                    await appState.fetchInfraFeatures()
                }

            // MARK: Picking mode banner
            if appState.mapPickingMode != nil {
                pickingBanner
            }

            // MARK: Route summary pill — only for routes without a plan
            if appState.currentRoute != nil && appState.routePlan == nil {
                routeSummaryPill
            }

            // MARK: Header
            header
                .padding(.top, topSafeArea)

            // MARK: Weather chip (under the menu button) — Weather.swift
            if appState.mapPickingMode == nil {
                HStack {
                    WeatherChip()
                    Spacer()
                }
                .padding(.leading, 12)
                .padding(.top, topSafeArea + 8 + 38 + 8)
            }

            // MARK: Unread community-alert banner
            if !appState.unreadAlerts.isEmpty {
                VStack {
                    Spacer().frame(height: topSafeArea + 56)
                    unreadAlertBanner
                    Spacer()
                }
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.spring(response: 0.35), value: appState.unreadAlerts.count)
                .zIndex(3)
            }

            // MARK: Offline banner
            if !network.isConnected {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.slash")
                            .font(.subheadline.weight(.semibold))
                        Text(L("No connection — the map may be out of date", "Sin conexión: el mapa puede estar desactualizado"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color.orange, ignoresSafeAreaEdges: [])
                    Spacer()
                }
                .padding(.top, topSafeArea + 56)
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.spring(response: 0.35), value: network.isConnected)
                .zIndex(2)
            }

            // MARK: Floating controls (right side) + "Para onde?" (bottom)
            if appState.routePlan == nil {
                VStack(alignment: .trailing, spacing: 12) {
                    Spacer()
                    floatingControls
                    if let kind = appState.riskOnMap { RiskLegend(kind: kind, appState: appState) }
                    if appState.layerVisibility[theftRiskLayerKey] ?? false { TheftRiskLegend(appState: appState) }
                    if appState.mapPickingMode == nil {
                        whereToButton
                    }
                }
                .padding(.bottom, 16)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            // MARK: Safe route plan panel (bottom) — RoutePlanner.swift
            if let plan = appState.routePlan {
                VStack {
                    Spacer()
                    RoutePlanPanel(appState: appState, plan: plan)
                        .padding(.bottom, 8)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(1)
            }

            // MARK: Toast
            if let msg = appState.toastMessage {
                VStack {
                    Spacer()
                    toastView(msg)
                        .padding(.bottom, 120)
                }
                .transition(.opacity)
                .animation(.easeInOut, value: appState.toastMessage)
            }

            // MARK: Sidebar dim overlay
            if appState.showSidebar {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                            appState.showSidebar = false
                        }
                    }
            }

            // MARK: Sidebar drawer (slides in from left)
            HStack(spacing: 0) {
                LayersPanelView(appState: appState)
                    .frame(width: 300)
                    .padding(.vertical, 60)
                    .contentShape(Rectangle())
                Spacer()
                    .allowsHitTesting(false)
            }
            .ignoresSafeArea()
            .offset(x: appState.showSidebar ? 0 : -300)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.showSidebar)
            .allowsHitTesting(appState.showSidebar)

            // MARK: Left-edge tap zone (opens sidebar)
            if !appState.showSidebar {
                HStack {
                    Color.clear
                        .frame(width: 28)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                appState.showSidebar = true
                            }
                        }
                    Spacer()
                }
                .ignoresSafeArea()
            }

            // MARK: Legend overlay
            if appState.showLegend {
                VStack {
                    Spacer()
                    LegendView(appState: appState)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.bottom, 24)
                }
                .animation(.spring(response: 0.3), value: appState.showLegend)
            }
        }
        .ignoresSafeArea(edges: .top)
        .sheet(isPresented: $appState.showRanking)      { RankingView(appState: appState) }
        .sheet(isPresented: $appState.showAuth)         { AuthView(appState: appState) }
        .sheet(isPresented: $appState.showAddPoint) {
            if appState.pendingRoadIssue {
                RoadIssueFormView(appState: appState)
            } else if appState.pendingPOIType == .furto {
                ReportFurtoView(appState: appState)
            } else {
                AddPointView(appState: appState)
            }
        }
        .sheet(item: $appState.selectedPOI)             { poi in POIDetailView(poi: poi, appState: appState) }
        .sheet(item: $appState.theftSpot)               { s in TheftAreaSheet(spot: s, appState: appState) }
        .sheet(item: $appState.riskSpot)                { RiskSpotSheet(spot: $0) }
        .sheet(isPresented: $showContact)               { ContactView() }
        // Google/Apple accounts choose their username once.
        .sheet(isPresented: Binding(
            get: { appState.currentProfile?.needsSetup == true },
            set: { _ in }
        )) {
            ProfileSetupView(appState: appState)
                .interactiveDismissDisabled()
        }
        .sheet(item: $appState.selectedRoadIssue)       { issue in RoadIssueDetailView(issue: issue, appState: appState) }
        .sheet(isPresented: $appState.showRouteSearch)  { RouteSearchView(appState: appState) }
        .animation(.spring(response: 0.3), value: appState.routePlan)
        .onReceive(locationManager.$authorizationStatus) { _ in }
        // Open POI detail when user taps a push notification / activity row.
        // Also pan + zoom the map to the incident so the user lands on it.
        .onChange(of: appState.notificationTargetPOI) { _, poi in
            guard let poi else { return }
            appState.shouldCenterOnUser = false
            appState.centerOnCoordinate = poi.coordinate
            appState.selectedPOI = poi
            appState.notificationTargetPOI = nil
        }
    }

    // MARK: - Unread alert banner

    /// Small floating card listing recent unread community-alert
    /// notifications. Tapping a row opens that POI's detail sheet (and marks
    /// the notification as read). Replaces the old auto-open behavior.
    @ViewBuilder
    private var unreadAlertBanner: some View {
        VStack(spacing: 6) {
            ForEach(appState.unreadAlerts.prefix(3)) { alert in
                Button {
                    Task { await appState.openAlert(alert) }
                } label: {
                    HStack(spacing: 12) {
                        // Bike photo thumbnail (extracted from "🖼️ <url>" in
                        // the alert body) — falls back to a red 🚨 tile.
                        let photoURL = extractPhotoURL(alert.body)
                        ZStack {
                            Color(red: 1.0, green: 0.886, blue: 0.886)
                            if let photoURL {
                                AsyncImage(url: photoURL) { phase in
                                    switch phase {
                                    case .success(let img):
                                        img.resizable().scaledToFill()
                                    default:
                                        Text("🚨").font(.title2)
                                    }
                                }
                            } else {
                                Text("🚨").font(.title2)
                            }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(alert.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.red)
                                .lineLimit(1)
                            if let coord = formatCoord(alert) {
                                HStack(spacing: 4) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(coord)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Text(L("Tap to see on the map", "Toca para ver en el mapa"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.15), radius: 6, x: 0, y: 2)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Extracts the "🖼️ <url>" photo line from an alert body, if any.
    private func extractPhotoURL(_ body: String) -> URL? {
        let pattern = "🖼️\\s*(https?://\\S+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(body.startIndex..., in: body)
        guard let match = regex.firstMatch(in: body, range: range),
              let urlRange = Range(match.range(at: 1), in: body) else { return nil }
        return URL(string: String(body[urlRange]))
    }

    /// "lat, lng" formatted for the alert banner.
    private func formatCoord(_ alert: AppState.UnreadAlert) -> String? {
        if let lat = alert.lat, let lng = alert.lng {
            return String(format: "%.5f, %.5f", lat, lng)
        }
        return nil
    }

    // MARK: - Header bar

    private var header: some View {
        VStack(alignment: .trailing, spacing: 10) {
        HStack(spacing: 8) {
            Button { withAnimation { appState.showSidebar.toggle() } } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.title2)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
            }

            Spacer()

            // My location — blue, next to the profile picture.
            Button {
                if [.denied, .restricted].contains(locationManager.authorizationStatus) {
                    appState.showToast(L("Turn on location in Settings to see where you are.", "Activa la ubicación en Ajustes para ver dónde estás."))
                    return
                }
                locationManager.requestLocation()
                appState.shouldCenterOnUser = true
            } label: {
                Image(systemName: "location.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.blue.gradient, in: Circle())
                    .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
            }
            .accessibilityLabel(L("My location", "Mi ubicación"))

            if let name = appState.currentUserName {
                Button {
                    if appState.unreadNotifications > 0 { appState.profileShowsNotifications = true }
                    appState.selectedTab = .profile
                } label: {
                    ProfileAvatarView(avatarUrl: appState.currentUser?.avatarUrl,
                                      assetId: appState.currentUser?.avatar ?? "bobcat",
                                      size: 38)
                }
                .overlay(alignment: .topTrailing) {
                    if appState.currentUser?.isPremium == true {
                        Text("⭐").font(.system(size: 10)).offset(x: 4, y: -4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if appState.unreadNotifications > 0 {
                        Text(appState.unreadNotifications > 9 ? "9+" : "\(appState.unreadNotifications)")
                            .font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                            .background(.red, in: Capsule())
                            .offset(x: 5, y: -5)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(appState.unreadNotifications > 0
                                    ? L("My profile, \(appState.unreadNotifications) new notifications", "Mi perfil, \(appState.unreadNotifications) notificaciones nuevas") : L("My profile", "Mi perfil"))
                let _ = name  // suppress warning
            } else {
                Button {
                    // Visitante tocando "Entrar" volta pra tela de boas-vindas
                    // (com entrar / criar conta / continuar como visitante).
                    withAnimation(.easeInOut(duration: 0.3)) {
                        appState.guestAccess = false
                    }
                } label: {
                    Text(L("Sign in", "Iniciar sesión"))
                        .font(.subheadline)
                        .fontWeight(.medium)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(.blue, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(.white)
                }
            }
        }

        // Quick-add bicicletário (under the location button and avatar):
        // skips the type picker and puts the map in "pick a location" mode
        // with paraciclo pre-selected.
        if appState.currentUserId != nil && appState.mapPickingMode == nil && appState.routePlan == nil {
            Button {
                appState.pendingRoadIssue = false
                guard appState.canContributeHere() else { return }
                appState.pendingPOIType = .secure_parking
                appState.mapPickingMode = .addPoint
            } label: {
                Text(L("Add bike rack", "Agregar biciestacionamiento"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 40)
                .background(Color.green.gradient, in: Capsule())
                .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
            }
        }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Floating controls

    private var floatingControls: some View { EmptyView() }

    private func mapButton(icon: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.15), radius: 3, x: 0, y: 2)
        }
    }

    /// Big "Para onde?" field — plans a safe route (RoutePlanner.swift).
    private var whereToButton: some View {
        Button { appState.showRouteSearch = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)
                Text(L("Where to?", "¿A dónde?"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(.label).opacity(0.75))
                Spacer(minLength: 0)
                Image(systemName: "bicycle")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
        .accessibilityLabel(L("Where to? Plan route", "¿A dónde? Planear ruta"))
    }

    // MARK: - Route summary pill (Phase 2)

    /// Small floating card that shows distance + estimated time for the
    /// currently-displayed route and a close button to dismiss it.
    private var routeSummaryPill: some View {
        VStack {
            Spacer().frame(height: topSafeArea + 64)
            if let route = appState.currentRoute {
                HStack(spacing: 10) {
                    Image(systemName: "location.north.line.fill")
                        .foregroundStyle(.white)
                    Text("\(route.distanceLabel) · \(route.durationLabel)")
                        .foregroundStyle(.white)
                        .font(.subheadline).fontWeight(.semibold)
                    Spacer()
                    Button {
                        Task { await MainActor.run { appState.clearBikeRoute() } }
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.white.opacity(0.9))
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .animation(.spring(response: 0.3), value: appState.currentRoute)
    }

    // MARK: - Picking banner

    private var pickingBanner: some View {
        VStack {
            Spacer().frame(height: topSafeArea + 64)
            HStack(spacing: 10) {
                Image(systemName: "hand.tap.fill").foregroundStyle(.white)
                Text(pickingModeLabel).foregroundStyle(.white).font(.subheadline).fontWeight(.medium)
                Spacer()
                Button(L("Cancel", "Cancelar")) {
                    appState.mapPickingMode = nil
                }
                .foregroundStyle(.white.opacity(0.85))
                .font(.subheadline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)
            Spacer()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
        .animation(.spring(response: 0.3), value: appState.mapPickingMode != nil)
    }

    private var pickingModeLabel: String {
        switch appState.mapPickingMode {
        case .addPoint: return appState.pendingRoadIssue
            ? L("Tap the map where the problem is", "Toca el mapa donde está el problema")
            : L("Tap the map to add a place", "Toca el mapa para agregar un lugar")
        case .none:     return ""
        }
    }

    // MARK: - Toast

    private func toastView(_ message: String) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 20)
    }

    // MARK: - Safe area helper

    private var topSafeArea: CGFloat {
        (UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets.top) ?? 44
    }
}

// MARK: - Legend View

struct LegendView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Legend", "Leyenda")).font(.headline)
                Spacer()
                Button { withAnimation { appState.showLegend = false } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)

            Text(L("Infrastructure", "Infraestructura")).font(.caption).foregroundStyle(.secondary).fontWeight(.semibold)
            ForEach(InfraType.allCases, id: \.rawValue) { type in
                HStack(spacing: 8) {
                    legendLine(color: type.color, dashed: type.dashPattern != nil)
                    Text(type.label).font(.caption)
                }
            }

            Divider().padding(.vertical, 4)

            Text(L("Points of interest", "Puntos de interés")).font(.caption).foregroundStyle(.secondary).fontWeight(.semibold)
            let poiRows = POIType.allCases.chunked(into: 2)
            ForEach(0..<poiRows.count, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(poiRows[row], id: \.rawValue) { type in
                        HStack(spacing: 4) {
                            Text(type.emoji).font(.caption)
                            Text(type.label).font(.caption2).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 12)
        .shadow(color: .black.opacity(0.15), radius: 8)
    }

    private func legendLine(color: Color, dashed: Bool) -> some View {
        Canvas { ctx, size in
            var path = Path()
            path.move(to: .init(x: 0, y: size.height / 2))
            path.addLine(to: .init(x: size.width, y: size.height / 2))
            ctx.stroke(path, with: .color(color), style: .init(lineWidth: 3,
                dash: dashed ? [6, 4] : []))
        }
        .frame(width: 28, height: 14)
    }
}

// MARK: - POI Detail Sheet

/// Identifiable wrapper so a photo link inside a description can drive a sheet.
private struct LegacyPhotoRef: Identifiable { let url: String; var id: String { url } }

struct POIDetailView: View {
    let poi: POI
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showEdit = false
    @State private var showDeleteAlert = false
    @State private var deleting = false
    @State private var showReport = false
    @State private var reportingLegacyPhoto: String?
    @StateObject private var photosModel = POIPhotosModel()

    private var currentPOI: POI {
        appState.pois.first(where: { $0.id == poi.id }) ?? poi
    }

    /// Limpa do texto qualquer ocorrência de "Lat: x.xxx Lng: y.yyy" que possa
    /// ter sido salva acidentalmente pelo importador ou em pontos antigos —
    /// regra do produto: nunca expor coordenadas brutas pro usuário final.
    private func cleanDescription(_ text: String) -> String {
        let pattern = "(?i)\\s*\\b(lat(itude)?|lng|long|longitude)\\s*[:=]?\\s*-?\\d+\\.\\d+\\b[,\\s]*"
        let cleaned = text.replacingOccurrences(of: pattern, with: " ",
                                                options: .regularExpression)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits the description into (text-without-photo-line, photoURL?).
    /// Furto reports embed the photo as a "🖼️ <url>" line in the description;
    /// here we extract it so the URL can be rendered as an image instead of
    /// shown as a raw link.
    private func extractPhoto(_ text: String) -> (String, URL?) {
        let pattern = "🖼️\\s*(https?://\\S+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (text, nil)
        }
        let range = NSRange(text.startIndex..., in: text)
        var photoURL: URL? = nil
        if let match = regex.firstMatch(in: text, range: range),
           let urlRange = Range(match.range(at: 1), in: text) {
            photoURL = URL(string: String(text[urlRange]))
        }
        let stripped = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stripped, photoURL)
    }

    @State private var showInfo = false

    var body: some View {
        NavigationStack {
            let (descNoPhoto, legacyPhoto) = extractPhoto(currentPOI.cardDescription)
            let cleaned = cleanDescription(descNoPhoto)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Photo(s) on top — or an "add a photo" box.
                    photoArea(legacyPhoto: legacyPhoto)

                    // 2. Title with the route button on its side.
                    HStack(alignment: .center, spacing: 12) {
                        Text(currentPOI.title)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if currentPOI.poiType.canBeFavorite {
                            FavoriteButton(poi: currentPOI, appState: appState)
                        }
                        Button {
                            Task { await fetchRouteAndDismiss() }
                        } label: {
                            ZStack {
                                Circle().fill(Color.blue.gradient)
                                if appState.routeLoading {
                                    ProgressView().tint(.white)
                                } else {
                                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                        .font(.title2)
                                        .foregroundStyle(.white)
                                }
                            }
                            .frame(width: 52, height: 52)
                            .shadow(color: .blue.opacity(0.3), radius: 4, y: 2)
                        }
                        .disabled(appState.routeLoading)
                        .accessibilityLabel(L("Directions", "Cómo llegar"))
                    }

                    if let err = appState.routeError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    }

                    // 3. Description.
                    if !cleaned.isEmpty {
                        Text(cleaned)
                            .font(.body)
                            .foregroundStyle(Color(.secondaryLabel))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 3b. "Como está este bicicletário?" — bicicletários only
                    // (bike-share stations can't be rated).
                    if currentPOI.poiType == .secure_parking {
                        TheftRiskCard(coordinate: currentPOI.coordinate, style: .line)
                        PoiCheckSection(poi: currentPOI, appState: appState)
                    }

                    // 4. Three small buttons: share, report, info.
                    HStack(spacing: 18) {
                        ShareLink(item: currentPOI.shareText) {
                            smallIcon("square.and.arrow.up")
                        }
                        .accessibilityLabel(L("Share place", "Compartir lugar"))

                        Button {
                            if appState.currentUserId == nil {
                                photosModel.errorMessage = L("Sign in to report.", "Inicia sesión para reportar.")
                            } else {
                                showReport = true
                            }
                        } label: { smallIcon("exclamationmark.bubble", tint: .orange) }
                        .accessibilityLabel(L("Report an error at this place", "Reportar un error en este lugar"))

                        Button { showInfo = true } label: { smallIcon("info") }
                            .accessibilityLabel(L("Place info", "Información del lugar"))
                            .sheet(isPresented: $showInfo) {
                                ScrollView { VStack(alignment: .leading, spacing: 4) {
                                    Text(currentPOI.poiType.label).font(.caption).foregroundStyle(.secondary)
                                    Text(L("Added by \(currentPOI.authorDisplayName)", "Agregado por \(currentPOI.authorDisplayName)")).font(.subheadline)
                                    if let source = currentPOI.source {
                                        Text(L("Source: \(source)", "Fuente: \(source)")).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    if currentPOI.poiType == .secure_parking {
                                        TheftRiskCard(coordinate: currentPOI.coordinate, style: .info)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24) }
                                .presentationDetents([.height(300), .medium])
                                .presentationDragIndicator(.visible)
                            }
                        // Report / block the author (App Store 1.2).
                        if let authorId = currentPOI.authorId,
                           appState.currentUserId != nil,
                           authorId != appState.currentUserId,
                           currentPOI.author != "admin" {
                            UserActionsMenu(userId: authorId, username: currentPOI.author) {
                                dismiss()
                            }
                        }
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if appState.isAdmin {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Button { showEdit = true } label: { Label(L("Edit", "Editar"), systemImage: "pencil") }
                            Button(role: .destructive) { showDeleteAlert = true } label: {
                                Label(L("Delete place from map", "Eliminar lugar del mapa"), systemImage: "trash")
                            }
                        } label: {
                            if deleting { ProgressView() } else { Image(systemName: "pencil.circle") }
                        }
                        .accessibilityLabel(L("Administration", "Administración"))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
            .sheet(isPresented: $showEdit) {
                AdminEditPOIView(poi: currentPOI, appState: appState)
            }
            .sheet(isPresented: $showReport) {
                ReportSheet(poi: currentPOI, appState: appState)
            }
            .sheet(item: Binding(get: { reportingLegacyPhoto.map { LegacyPhotoRef(url: $0) } },
                                 set: { reportingLegacyPhoto = $0?.url })) { ref in
                ReportSheet(poi: currentPOI, legacyPhotoURL: ref.url, appState: appState)
            }
            .alert(L("Delete this point?", "¿Eliminar este punto?"), isPresented: $showDeleteAlert) {
                Button(L("Cancel", "Cancelar"), role: .cancel) {}
                Button(L("Delete", "Eliminar"), role: .destructive) {
                    Task {
                        deleting = true
                        do {
                            try await appState.adminDeletePOI(currentPOI)
                            dismiss()
                        } catch {
                            appState.showToast(L("❌ Couldn't delete.", "❌ No se pudo eliminar."))
                        }
                        deleting = false
                    }
                }
            } message: {
                Text(L("This action is permanent. The place will be removed from the map for all users.", "Esta acción es permanente. El lugar se eliminará del mapa para todos los usuarios."))
            }
            // Once the user actually sees the theft details, clear the
            // unread badge on the app icon.
            .onAppear {
                if currentPOI.poiType == .furto { AppDelegate.clearBadge() }
            }
        }
        .poiPhotoWindows(poi: currentPOI, appState: appState, model: photosModel)
        .presentationDetents([.medium, .large])
    }

    private func smallIcon(_ name: String, tint: Color = .blue) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .background(Color(.secondarySystemBackground), in: Circle())
    }

    @ViewBuilder
    private func photoArea(legacyPhoto: URL?) -> some View {
        let canAdd = currentPOI.poiType.allowsPhotos
        if !photosModel.photos.isEmpty || legacyPhoto != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let legacyPhoto {
                        AsyncImage(url: legacyPhoto) { phase in
                            if case .success(let img) = phase { img.resizable().scaledToFill() }
                            else { ProgressView() }
                        }
                        .frame(width: photosModel.photos.isEmpty ? 330 : 260, height: 190)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .contextMenu {
                            Button { reportingLegacyPhoto = legacyPhoto.absoluteString } label: {
                                Label(L("Report photo", "Denunciar foto"), systemImage: "flag")
                            }
                        }
                    }
                    ForEach(photosModel.photos) { photo in
                        AsyncImage(url: URL(string: photo.url)) { phase in
                            if case .success(let img) = phase { img.resizable().scaledToFill() }
                            else { ProgressView() }
                        }
                        .frame(width: (photosModel.photos.count == 1 && legacyPhoto == nil) ? 330 : 260, height: 190)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                        .onTapGesture { photosModel.viewing = photo }
                    }
                    if canAdd {
                        Button(action: addPhoto) {
                            VStack(spacing: 6) {
                                if photosModel.uploading { ProgressView() }
                                else { Image(systemName: "camera.fill").font(.title2) }
                                Text(L("Add", "Agregar")).font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(.blue)
                            .frame(width: 100, height: 190)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                        }
                        .disabled(photosModel.uploading)
                    }
                }
            }
            .padding(.horizontal, -20)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        } else if canAdd {
            Button(action: addPhoto) {
                HStack(spacing: 8) {
                    if photosModel.uploading { ProgressView() }
                    else { Image(systemName: "camera.fill") }
                    Text(L("Add a photo", "Agregar una foto")).font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.blue)
                .frame(maxWidth: .infinity, minHeight: 64)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color.blue.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                )
            }
            .disabled(photosModel.uploading)
        }
    }

    private func addPhoto() {
        if appState.currentUserId == nil {
            photosModel.errorMessage = L("Sign in to add photos.", "Inicia sesión para agregar fotos.")
        } else {
            photosModel.showPicker = true
        }
    }

    /// Phase 2 — plan a bike-friendly route from the user's current location
    /// to this POI and dismiss the sheet so the polyline is visible on the
    /// map. If we don't have a location yet, prompt for one and abort.
    private func fetchRouteAndDismiss() async {
        guard let userLoc = currentDeviceLocation() else {
            await MainActor.run {
                appState.routeError = L("Turn on location to calculate the route.", "Activa la ubicación para calcular la ruta.")
            }
            return
        }
        _ = await appState.planRoute(from: userLoc, to: currentPOI.coordinate,
                                     destinationName: currentPOI.title)
        // If the fetch succeeded, close the sheet so the drawn route is visible.
        if appState.currentRoute != nil {
            await MainActor.run { dismiss() }
        }
    }
}

// MARK: - Admin: edit POI title/description

struct AdminEditPOIView: View {
    let poi: POI
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var description: String
    @State private var loading = false
    @State private var error = ""

    init(poi: POI, appState: AppState) {
        self.poi = poi
        self.appState = appState
        _title = State(initialValue: poi.title)
        _description = State(initialValue: poi.description)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Title", "Título")) {
                    TextField(L("Title", "Título"), text: $title)
                }
                Section(L("Description", "Descripción")) {
                    TextEditor(text: $description)
                        .frame(minHeight: 140)
                }
                if !error.isEmpty {
                    Section { Text(error).foregroundStyle(.red).font(.caption) }
                }
            }
            .navigationTitle(L("Edit point", "Editar punto"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if loading { ProgressView() } else { Text(L("Save", "Guardar")).fontWeight(.semibold) }
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || loading)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        let newTitle = title.trimmingCharacters(in: .whitespaces)
        guard !newTitle.isEmpty else {
            error = L("The title can't be empty.", "El título no puede estar vacío.")
            return
        }
        loading = true; error = ""
        defer { loading = false }
        do {
            try await appState.updatePOIContent(poi, title: newTitle, description: description)
            dismiss()
        } catch {
            self.error = L("Couldn't save. Try again.", "No se pudo guardar. Inténtalo de nuevo.")
        }
    }
}

// MARK: - Array chunk helper

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

// MARK: - Location Manager

class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined

    override init() {
        super.init()
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
    }

    func requestLocation() {
        manager.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
    }
}
