import SwiftUI

// Painel do administrador → Atividade (admin_activity): every action, newest first.

struct AdminActivityView: View {
    @ObservedObject var appState: AppState
    @EnvironmentObject private var nav: AdminNav
    @State private var opening = false
    @State private var kind: String
    @State private var range = "7d"
    @State private var rows: [AdminActivityRow] = []
    @State private var loading = true
    @State private var error: String?
    let user: AdminChatTarget?

    init(appState: AppState, kind: String? = nil, user: AdminChatTarget? = nil) {
        self.appState = appState
        _kind = State(initialValue: kind ?? "")
        self.user = user
    }

    private static let ranges: [(String, String)] = [("24h", "24h"), ("7d", L("7 days", "7 días")), ("30d", L("30 days", "30 días"))]
    private static let kinds: [(String, String)] = [
        ("", L("All", "Todo")), ("signup", L("Accounts", "Cuentas")), ("point", L("Points", "Puntos")), ("photo", L("Photos", "Fotos")), ("ride", L("Rides", "Paseos")),
        ("friend", L("Friendships", "Amistades")), ("group_ride", L("Groups", "Grupos")), ("comment", L("Comments", "Comentarios")), ("road_issue", L("Issues", "Problemas")),
        ("check", L("Reviews", "Evaluaciones")), ("report", L("Reports", "Denuncias")),
    ]

    static func emoji(_ kind: String?) -> String {
        switch kind {
        case "signup":     return "👋"
        case "point":      return "📍"
        case "photo":      return "📷"
        case "ride":       return "🚲"
        case "friend":     return "🤝"
        case "group_ride": return "👥"
        case "comment":    return "💬"
        case "road_issue": return "⚠️"
        case "check":      return "✅"
        case "report":     return "🚩"
        default:           return "•"
        }
    }

    private var since: Date {
        switch range {
        case "24h": return Date().addingTimeInterval(-86_400)
        case "30d": return Date().addingTimeInterval(-30 * 86_400)
        default:    return Date().addingTimeInterval(-7 * 86_400)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L("Period", "Período"), selection: $range) {
                ForEach(Self.ranges, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.top, 10)
            AdminChipRow(options: Self.kinds, selection: $kind)
                .padding(.vertical, 8)
            if let user {
                HStack {
                    Label(L("Only \(user.username)", "Solo \(user.username)"), systemImage: "person.fill")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        nav.activityUser = nil
                    } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel(L("Show all", "Mostrar todos"))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal).padding(.bottom, 6)
            }
            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty && error == nil {
                    Text(L("No activity in this period.", "Sin actividad en este período.")).foregroundStyle(.secondary)
                }
                ForEach(rows) { r in
                    HStack(spacing: 4) {
                        Button { open(r) } label: { row(r).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                        if let uid = r.user_id {
                            Button { nav.open(.user(uid)) } label: {
                                Image(systemName: "person.crop.circle")
                                    .font(.title3).foregroundStyle(.secondary)
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L("View user", "Ver usuario"))
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await load() }
        }
        .task(id: "\(kind)|\(range)") { await load() }
    }

    private func row(_ r: AdminActivityRow) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(Self.emoji(r.kind)).font(.title3).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(r.username ?? "—").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text(AdminFmt.ago(r.at)).font(.caption2).foregroundStyle(.secondary)
                }
                Text(r.title ?? "").font(.subheadline).lineLimit(2)
                if let d = r.detail, !d.isEmpty {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Goes to where it happened: the point or road problem on the map, or the
    /// ride groups. Accounts, rides and friendships open the person's file.
    private func open(_ r: AdminActivityRow) {
        let kind = r.kind ?? ""
        if kind == "group_ride" || kind == "comment" {
            nav.close()
            appState.selectedTab = .friends
            appState.showGroupRides = true
            return
        }
        guard ["point", "photo", "check", "report", "road_issue"].contains(kind), let ref = r.ref_id else {
            if let uid = r.user_id { nav.open(.user(uid)) }
            return
        }
        guard !opening else { return }
        opening = true
        Task {
            defer { opening = false }
            do {
                guard let place = try await AdminAPI.activityPlace(kind: kind, ref: ref),
                      let lat = place.lat, let lng = place.lng else {
                    if let uid = r.user_id { nav.open(.user(uid)) }   // e.g. a report about a person
                    return
                }
                var poi: POI?
                if kind != "road_issue", place.deleted != true {
                    poi = appState.pois.first { $0.id == place.id }
                    if poi == nil, let id = place.id { poi = await AdminAPI.poi(id) }
                }
                nav.close()
                appState.selectedTab = .map
                appState.shouldCenterOnUser = false
                appState.centerOnCoordinate = .init(latitude: lat, longitude: lng)
                if place.deleted == true { appState.showToast(L("This point was deleted. It used to be here.", "Este punto fue eliminado. Estaba aquí.")) }
                if let poi {
                    appState.layerVisibility[poi.type] = true
                    // The point card is a sheet: wait for the panel to close.
                    try? await Task.sleep(for: .milliseconds(600))
                    appState.selectedPOI = poi
                }
            } catch {
                self.error = L("Couldn't open the place. Try again.", "No se pudo abrir el lugar. Inténtalo de nuevo.")
            }
        }
    }

    private func load() async {
        loading = true
        do {
            rows = try await AdminAPI.activity(since: since, kind: kind.isEmpty ? nil : kind, user: user?.userId)
            error = nil
        } catch {
            if !Task.isCancelled { self.error = L("Couldn't load the activity.", "No se pudo cargar la actividad.") }
        }
        loading = false
    }
}
