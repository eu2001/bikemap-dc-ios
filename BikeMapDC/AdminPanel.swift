import SwiftUI
import Combine
import Supabase

// Painel do administrador (FEATURES_2026-12-17 §11), modelled on Crew Connect's
// admin screens. Backed by sql/23_admin_tools.sql — every RPC checks is_admin().
// Tabs: Resumo · Usuários · Atividade · Pontos · Denúncias · Mensagens.

// MARK: - API

enum AdminAPI {
    struct City: Encodable { let p_city: String }
    struct UserArg: Encodable { let p_user: UUID }
    struct UsersArgs: Encodable {
        let p_city: String; let p_query: String; let p_filter: String; let p_sort: String
        let p_limit: Int; let p_offset: Int
    }
    struct ActivityArgs: Encodable {
        let p_city: String; let p_since: String; let p_kind: String?; let p_user: UUID?; let p_limit: Int
    }
    struct PointsArgs: Encodable {
        let p_city: String; let p_status: String?; let p_type: String?; let p_query: String
        let p_since: String?; let p_limit: Int; let p_offset: Int
    }
    struct ContentArgs: Encodable { let p_open: Bool; let p_city: String }
    struct ResolveArgs: Encodable { let p_type: String; let p_id: UUID; let p_action: String }
    struct SendArgs: Encodable { let p_user: UUID; let p_body: String; let p_context: String }

    static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    static func dashboard() async throws -> AdminDashboard {
        try await supabase.rpc("admin_dashboard", params: City(p_city: appCity)).execute().value
    }
    static func users(query: String, filter: String, sort: String, limit: Int, offset: Int) async throws -> [AdminUserRow] {
        try await supabase.rpc("admin_users", params: UsersArgs(p_city: appCity, p_query: query, p_filter: filter,
                                                               p_sort: sort, p_limit: limit, p_offset: offset))
            .execute().value
    }
    private struct ModeratorArgs: Encodable { let p_user: UUID; let p_on: Bool }
    /// Only the admin can; the server checks it.
    static func setModerator(_ user: UUID, _ on: Bool) async throws {
        try await supabase.rpc("set_moderator", params: ModeratorArgs(p_user: user, p_on: on)).execute()
    }
    static func overview(_ user: UUID) async throws -> AdminUserOverview {
        try await supabase.rpc("admin_user_overview", params: UserArg(p_user: user)).execute().value
    }
    static func activity(since: Date, kind: String?, user: UUID?, limit: Int = 200) async throws -> [AdminActivityRow] {
        try await supabase.rpc("admin_activity", params: ActivityArgs(p_city: appCity, p_since: iso(since),
                                                                     p_kind: kind, p_user: user, p_limit: limit))
            .execute().value
    }
    struct PlaceArgs: Encodable { let p_kind: String; let p_ref: String }
    /// Where an activity row happened (admin_activity_place); nil = no place.
    static func activityPlace(kind: String, ref: String) async throws -> AdminActivityPlace? {
        try await supabase.rpc("admin_activity_place", params: PlaceArgs(p_kind: kind, p_ref: ref)).execute().value
    }
    static func points(status: String?, type: String?, query: String, since: Date?, limit: Int, offset: Int) async throws -> [AdminPointRow] {
        try await supabase.rpc("admin_points", params: PointsArgs(p_city: appCity, p_status: status, p_type: type,
                                                                 p_query: query, p_since: since.map(iso),
                                                                 p_limit: limit, p_offset: offset))
            .execute().value
    }
    static func contentReports(open: Bool) async throws -> [AdminContentReport] {
        try await supabase.rpc("admin_content_reports", params: ContentArgs(p_open: open, p_city: appCity))
            .execute().value
    }
    static func resolveContent(type: String, id: UUID, action: String) async throws {
        try await supabase.rpc("admin_resolve_content", params: ResolveArgs(p_type: type, p_id: id, p_action: action))
            .execute()
    }
    static func inbox() async throws -> [AdminInboxRow] {
        try await supabase.rpc("admin_inbox", params: City(p_city: appCity)).execute().value
    }
    static func thread(_ user: UUID) async throws -> [AdminThreadMessage] {
        try await supabase.rpc("admin_thread", params: UserArg(p_user: user)).execute().value
    }
    static func send(to user: UUID, body: String, context: String) async throws {
        try await supabase.rpc("admin_send_message", params: SendArgs(p_user: user, p_body: body, p_context: context))
            .execute()
    }

    /// Full point row (with description) for the edit sheet.
    static func poi(_ id: String) async -> POI? {
        let rows: [POIRow]? = try? await supabase.from("pois").select().eq("id", value: id).limit(1).execute().value
        return rows?.first?.asPOI
    }
}

// MARK: - Models (every field optional so a missing key never breaks decoding)

struct AdminDashboard: Decodable {
    var users, users_new_7d, users_new_30d, users_active_7d, banned: Double?
    var points, points_pending, points_new_7d, photos_7d: Double?
    var point_reports_open, user_reports_open, content_reports_open: Double?
    /// Last full month with official records ("YYYY-MM-DD"); crashes include deaths.
    var crashes_month, thefts_month: String?
    var crashes_last_month, thefts_last_month: Double?
    var rides_7d, km_30d, friendships, group_rides, road_issues_active, messages_unread: Double?
}

struct AdminUserRow: Decodable, Identifiable, Hashable {
    let user_id: UUID
    var username: String?
    var avatar: String?
    var avatar_url: String?
    var email: String?
    var city: String?
    var created_at: Date?
    var last_sign_in_at: Date?
    var provider: String?
    var is_admin: Bool?
    var is_owner: Bool?
    var is_banned: Bool?
    var is_demo: Bool?
    var points: Int?
    var photos: Int?
    var rides: Int?
    var km: Double?
    var friends: Int?
    var open_reports: Int?
    var id: UUID { user_id }
}

struct AdminActivityPlace: Decodable {
    var id: String?
    var lat, lng: Double?
    var title, type, description: String?
    var deleted: Bool?
}

struct AdminActivityRow: Decodable, Identifiable {
    var kind: String?
    var at: Date?
    var user_id: UUID?
    var username: String?
    var avatar: String?
    var avatar_url: String?
    var title: String?
    var detail: String?
    var ref_id: String?
    let uid = UUID()
    enum CodingKeys: String, CodingKey { case kind, at, user_id, username, avatar, avatar_url, title, detail, ref_id }
    var id: UUID { uid }
}

struct AdminPointRow: Decodable, Identifiable {
    let id: String
    var title: String?
    var type: String?
    var status: String?
    var city: String?
    var lat: Double?
    var lng: Double?
    var created_at: Date?
    var author_id: UUID?
    var author_username: String?
    var photos: Int?
    var open_reports: Int?
    var favorites: Int?
}

struct AdminContentReport: Decodable, Identifiable {
    var content_type: String?
    let content_id: UUID
    var author_id: UUID?
    var author_username: String?
    var content_text: String?
    var is_hidden: Bool?
    var reports: Int?
    var reasons: String?
    var last_report_at: Date?
    var resolved: Bool?
    var id: UUID { content_id }
}

struct AdminInboxRow: Decodable, Identifiable {
    let user_id: UUID
    var username: String?
    var avatar: String?
    var avatar_url: String?
    var city: String?
    var last_body: String?
    var last_from_admin: Bool?
    var last_at: Date?
    var unread: Int?
    var id: UUID { user_id }
}

struct AdminThreadMessage: Decodable, Identifiable {
    let id: UUID
    var from_admin: Bool?
    var admin_username: String?
    var body: String?
    var context: String?
    var created_at: Date?
    var read_at: Date?
}

/// Who the admin is writing to (and an optional "Sobre: …" context).
struct AdminChatTarget: Hashable, Identifiable {
    let userId: UUID
    let username: String
    var context: String = ""
    var id: UUID { userId }
}

enum AdminRoute: Hashable {
    case user(UUID)
    case chat(AdminChatTarget)
}

// MARK: - Shared formatting / small views

enum AdminFmt {
    private static var ptBR: Locale { .app }
    static func date(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = DateFormatter(); f.locale = ptBR; f.dateFormat = "MM/dd/yy"
        return f.string(from: d)
    }
    static func dateTime(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = DateFormatter(); f.locale = ptBR; f.dateFormat = "MM/dd/yy h:mm a"
        return f.string(from: d)
    }
    /// "há 3 dias"
    static func ago(_ d: Date?) -> String {
        guard let d else { return "—" }
        let f = RelativeDateTimeFormatter(); f.locale = ptBR; f.unitsStyle = .full
        return f.localizedString(for: d, relativeTo: Date())
    }
    static func km(_ v: Double?) -> String {
        let v = (v ?? 0) * milesPerKm
        let s = v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.1f", v)
        return s
    }
    static func provider(_ p: String?) -> String {
        switch p {
        case "apple":  return "Apple"
        case "google": return "Google"
        default:       return "E-mail"
        }
    }
    static func reason(_ r: String) -> String {
        switch r {
        case "harassment":    return L("Harassment or abuse", "Acoso u ofensa")
        case "inappropriate": return L("Inappropriate content", "Contenido inapropiado")
        case "spam":          return L("Spam or advertising", "Spam o publicidad")
        case "fake":          return L("False information", "Información falsa")
        case "other":         return L("Other reason", "Otro motivo")
        default:              return r
        }
    }
    static func reasons(_ list: String?) -> String {
        (list ?? "").split(separator: ",")
            .map { reason($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: ", ")
    }
    static func pointStatus(_ s: String?) -> (String, Color) {
        switch s {
        case "approved": return (L("Approved", "Aprobado"), .green)
        case "pending":  return (L("Pending", "Pendiente"), .orange)
        case "rejected": return (L("Rejected", "Rechazado"), .red)
        default:         return (s ?? "—", .gray)
        }
    }
}

struct AdminBadge: View {
    let text: String
    var color: Color = .purple
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct AdminChip: View {
    let title: String
    let selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.purple : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Horizontal row of chips.
struct AdminChipRow<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.0) { opt in
                    AdminChip(title: opt.1, selected: selection == opt.0) { selection = opt.0 }
                }
            }
            .padding(.horizontal)
        }
    }
}

struct AdminStatTile: View {
    let label: String
    let value: String
    var highlight = false
    var tappable = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title2.weight(.bold)).monospacedDigit()
                .foregroundStyle(highlight ? Color.orange : Color.primary)
            HStack(spacing: 2) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .minimumScaleFactor(0.85)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if tappable {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(highlight ? Color.orange.opacity(0.14) : Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(highlight ? Color.orange.opacity(0.6) : .clear, lineWidth: 1))
    }
}

/// Full-screen photo (admin).
struct AdminPhotoViewer: View {
    let url: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: URL(string: url)) { phase in
                if case .success(let img) = phase { img.resizable().scaledToFit() }
                else { ProgressView().tint(.white) }
            }
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.white.opacity(0.15), in: Circle())
            }
            .accessibilityLabel(L("Close", "Cerrar"))
            .padding()
        }
    }
}

// MARK: - Panel navigation state

enum AdminTab: CaseIterable, Hashable {
    case resumo, usuarios, atividade, pontos, denuncias, mensagens, moderadores
    var rawValue: String {
        switch self {
        case .resumo: return L("Summary", "Resumen")
        case .usuarios: return L("Users", "Usuarios")
        case .atividade: return L("Activity", "Actividad")
        case .pontos: return L("Points", "Puntos")
        case .denuncias: return L("Reports", "Denuncias")
        case .mensagens: return L("Messages", "Mensajes")
        case .moderadores: return L("Moderators", "Moderadores")
        }
    }
}

enum AdminReportsSub: CaseIterable, Hashable {
    case users, points, content
    var rawValue: String {
        switch self {
        case .users: return L("Users", "Usuarios")
        case .points: return L("Points and photos", "Puntos y fotos")
        case .content: return L("Content", "Contenido")
        }
    }
}

final class AdminNav: ObservableObject {
    @Published var tab: AdminTab = .resumo
    @Published var path = NavigationPath()
    @Published var userFilter = "all"
    @Published var activityKind: String? = nil
    @Published var activityUser: AdminChatTarget? = nil
    @Published var reportsSub: AdminReportsSub = .users
    @Published var showPending = false
    /// Closes the whole panel (used by "Ver no mapa").
    var close: () -> Void = {}

    func open(_ route: AdminRoute) { path.append(route) }
    func showActivity(for user: AdminChatTarget) {
        activityUser = user
        activityKind = nil
        path = NavigationPath()
        tab = .atividade
    }
}

// MARK: - Panel

struct AdminPanelView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var nav = AdminNav()

    var body: some View {
        NavigationStack(path: $nav.path) {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AdminTab.allCases, id: \.self) { t in
                            AdminChip(title: t.rawValue, selected: nav.tab == t) { nav.tab = t }
                        }
                    }
                    .padding(.horizontal).padding(.vertical, 10)
                }
                if appState.pendingPOICount > 0 {
                    Button { nav.showPending = true } label: {
                        HStack {
                            Image(systemName: "checkmark.seal.fill")
                            Text(L("Awaiting approval (\(appState.pendingPOICount))", "Esperando aprobación (\(appState.pendingPOICount))")).fontWeight(.semibold)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.bold))
                        }
                        .foregroundStyle(.white).padding(12)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal).padding(.bottom, 10)
                    }
                }
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L("Admin dashboard", "Panel de administrador"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Close", "Cerrar")) { dismiss() } }
            }
            .navigationDestination(for: AdminRoute.self) { route in
                switch route {
                case .user(let id): AdminUserDetailView(appState: appState, userId: id)
                case .chat(let t):  AdminChatView(target: t)
                }
            }
            .sheet(isPresented: $nav.showPending,
                   onDismiss: { Task { await appState.refreshPendingCount() } }) {
                // The existing pending-points approval screen, unchanged.
                AdminView(appState: appState)
            }
        }
        .environmentObject(nav)
        .onAppear { nav.close = { dismiss() } }
        .task { await appState.refreshPendingCount() }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var content: some View {
        switch nav.tab {
        case .resumo:    AdminDashboardView()
        case .usuarios:  AdminUserListView(filter: nav.userFilter).id(nav.userFilter)
        case .atividade: AdminActivityView(appState: appState, kind: nav.activityKind, user: nav.activityUser)
                            .id("\(nav.activityKind ?? "")-\(nav.activityUser?.userId.uuidString ?? "")")
        case .pontos:    AdminPointsView(appState: appState)
        case .denuncias: AdminReportsHub(appState: appState)
        case .mensagens: AdminInboxView()
        case .moderadores: AdminTeamView(appState: appState)
        }
    }
}

// MARK: - Resumo

struct AdminDashboardView: View {
    @EnvironmentObject private var nav: AdminNav
    @State private var d: AdminDashboard?
    @State private var error: String?

    private struct Tile: Identifiable {
        let label: String
        let value: Double?
        var action: Bool = false     // orange when > 0
        var tap: (() -> Void)? = nil
        var id: String { label }
    }

    private var tiles: [Tile] {
        let d = d ?? AdminDashboard()
        return [
            Tile(label: L("Users", "Usuarios"), value: d.users) { users("all") },
            Tile(label: L("New (7 days)", "Nuevos (7 días)"), value: d.users_new_7d) { users("new") },
            Tile(label: L("Active (7 days)", "Activos (7 días)"), value: d.users_active_7d) { users("active") },
            Tile(label: L("Points on the map", "Puntos en el mapa"), value: d.points) { nav.tab = .pontos },
            Tile(label: L("New points (7 days)", "Puntos nuevos (7 días)"), value: d.points_new_7d) { activity("point") },
            Tile(label: L("Rides (7 days)", "Paseos (7 días)"), value: d.rides_7d) { activity("ride") },
            Tile(label: L("Crashes", "Accidentes") + monthSuffix(d.crashes_month), value: d.crashes_last_month),
            Tile(label: L("Bike thefts", "Robos de bicis") + monthSuffix(d.thefts_month), value: d.thefts_last_month),
            Tile(label: L("User connections", "Conexiones entre usuarios"), value: d.friendships),
        ]
    }

    var body: some View {
        ScrollView {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal).padding(.top, 8)
            }
            if d == nil && error == nil {
                ProgressView().padding(.top, 40)
            } else {
                // 3 rows of 3 tiles.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(tiles) { t in
                        let n = Int((t.value ?? 0).rounded())
                        let hot = t.action && n > 0
                        if let tap = t.tap {
                            Button(action: tap) {
                                AdminStatTile(label: t.label, value: "\(n)", highlight: hot, tappable: true)
                            }
                            .buttonStyle(.plain)
                        } else {
                            AdminStatTile(label: t.label, value: "\(n)")
                        }
                    }
                }
                .padding()

                AdminTrendsCard()   // Estatísticas (AdminTrends.swift)
                    .padding(.horizontal).padding(.bottom)
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: nav.showPending) { _, open in if !open { Task { await load() } } }
    }

    /// " (nov)" for "2026-11-01".
    private func monthSuffix(_ month: String?) -> String {
        guard let date = AdminTrendRow(month: month).date else { return "" }
        let f = DateFormatter(); f.locale = Locale.app; f.dateFormat = "MMM"
        return " (" + f.string(from: date).replacingOccurrences(of: ".", with: "") + ")"
    }

    private func users(_ filter: String) { nav.userFilter = filter; nav.tab = .usuarios }
    private func activity(_ kind: String) { nav.activityUser = nil; nav.activityKind = kind; nav.tab = .atividade }
    private func reports(_ sub: AdminReportsSub) { nav.reportsSub = sub; nav.tab = .denuncias }

    private func load() async {
        do { d = try await AdminAPI.dashboard(); error = nil }
        catch { self.error = L("Couldn't load the summary. Pull to refresh.", "No se pudo cargar el resumen. Desliza para actualizar.") }
    }
}

