import SwiftUI
import Supabase

// Summary of another cyclist, opened by tapping a person: photo, name, when
// they joined, rides, km, badges, friends and ride groups. The server
// (user_summary) decides what the person lets others see; no map or place of a
// ride is ever shown.

private struct ViewerIsAdminKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// The person using the app is an admin (set at the root of the app).
    var viewerIsAdmin: Bool {
        get { self[ViewerIsAdminKey.self] }
        set { self[ViewerIsAdminKey.self] = newValue }
    }
}

struct UserSummary: Decodable {
    struct Stats: Decodable {
        var total_km, longest_km: Double
        var total_rides, weeks_streak, points_added, checks_done, issues_reported, group_rides_joined, friends: Int
        var asMyStats: MyStats {
            var s = MyStats()
            s.total_km = total_km; s.longest_km = longest_km; s.total_rides = total_rides
            s.weeks_streak = weeks_streak; s.points_added = points_added; s.checks_done = checks_done
            s.issues_reported = issues_reported; s.group_rides_joined = group_rides_joined; s.friends = friends
            return s
        }
    }
    struct Friend: Decodable, Identifiable, Hashable {
        let id: UUID
        let username, avatar, avatar_url: String?
        let mutual: Bool
    }
    struct Group: Decodable, Identifiable { let id: UUID; let title: String? }
    struct Ride: Decodable { let title: String?; let started_at: Date; let distance_m: Double }

    let username, avatar, avatar_url: String?
    let created_at: Date
    let friendship: String      // self | none | sent | received | friends
    let limited, rides_hidden: Bool
    let stats: Stats?
    let friends: [Friend]?
    let groups: [Group]?
    let rides: [Ride]?
}

extension FriendAPI {
    /// Nil = the profile isn't available to me.
    static func summary(_ id: UUID) async throws -> UserSummary? {
        try await supabase.rpc("user_summary", params: Target(target: id)).execute().value
    }
}

struct UserSummaryView: View {
    let userId: UUID
    let username: String
    let avatar: String?
    let avatarUrl: String?
    /// Friendship changed or person blocked: the screen behind reloads.
    var onChange: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.viewerIsAdmin) private var viewerIsAdmin
    @State private var data: UserSummary?
    @State private var loading = true
    @State private var failed = false
    @State private var busy = false
    @State private var error: String?
    @State private var openFriend: UserSummary.Friend?

    var body: some View {
        List {
            Section { header }
            // Admin → user; the person reads it in Perfil → Mensagens da equipe.
            if viewerIsAdmin, let d = data, d.friendship != "self" {
                Section {
                    NavigationLink {
                        AdminChatView(target: AdminChatTarget(userId: userId, username: d.username ?? username))
                    } label: { Label(L("Send team message", "Enviar mensaje del equipo"), systemImage: "envelope") }
                } footer: { Text(L("Only admins see this button.", "Solo los administradores ven este botón.")) }
            }
            if let d = data {
                if d.limited {
                    Text(L("Only friends see this person's summary.", "Solo los amigos ven el resumen de esta persona.")).foregroundStyle(.secondary)
                } else if let s = d.stats {
                    UserSummarySections(d: d, s: s) { openFriend = $0 }
                }
            } else if loading {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if failed {
                Button(L("Couldn't load. Try again", "No se pudo cargar. Intentar de nuevo")) { Task { await load() } }
            } else {
                Text(L("This profile isn't available.", "Este perfil no está disponible.")).foregroundStyle(.secondary)
            }
        }
        .navigationDestination(item: $openFriend) { f in
            UserSummaryView(userId: f.id, username: f.username ?? L("Rider", "Ciclista"), avatar: f.avatar,
                            avatarUrl: f.avatar_url, onChange: onChange)
        }
        .navigationTitle(L("Rider", "Ciclista"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                ProfileAvatarView(avatarUrl: data?.avatar_url ?? avatarUrl,
                                  assetId: data?.avatar ?? avatar ?? "bobcat", size: 72)
                VStack(alignment: .leading, spacing: 2) {
                    Text(data?.username ?? username).font(.title3.weight(.bold)).lineLimit(2)
                    if let d = data {
                        Text(L("Joined \(UserSummarySections.format(d.created_at, "MMMM yyyy"))", "Se unió en \(UserSummarySections.format(d.created_at, "MMMM 'de' yyyy"))"))
                            .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                        let mutual = (d.friends ?? []).filter(\.mutual).count
                        if mutual > 0 {
                            Text(mutual == 1 ? L("1 mutual friend", "1 amigo en común") : L("\(mutual) mutual friends", "\(mutual) amigos en común"))
                                .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                        }
                    }
                }
                Spacer(minLength: 0)
                // Every person can be reported or blocked.
                if let d = data, d.friendship != "self" {
                    UserActionsMenu(userId: userId, username: d.username ?? username) { onChange(); dismiss() }
                }
            }
            if let d = data {
                switch d.friendship {
                case "self": EmptyView()
                case "friends": Label(L("You're friends", "Son amigos"), systemImage: "checkmark").font(.subheadline).foregroundStyle(.green)
                case "sent": Text(L("Request sent", "Solicitud enviada")).font(.subheadline).foregroundStyle(.secondary)
                default:
                    Button { connect() } label: {
                        Text(d.friendship == "received" ? L("Accept friend request", "Aceptar solicitud de amistad") : L("Connect", "Conectar")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func load() async {
        loading = true
        do { data = try await FriendAPI.summary(userId); failed = false }
        catch { failed = true }
        loading = false
    }

    private func connect() {
        busy = true
        Task {
            do {
                _ = try await FriendAPI.send(userId)   // also accepts their request
                onChange()
                await load()
            } catch {
                self.error = "\(error)".contains("blocked")
                    ? L("This person can't be added.", "No se puede agregar a esta persona.")
                    : L("Couldn't send the request. Try again later.", "No se pudo enviar la solicitud. Inténtalo más tarde.")
            }
            busy = false
        }
    }
}

/// Numbers, badges, friends, groups and rides. The same sections on another
/// person's summary and on "Meu Perfil", so people see their own profile the
/// way others do.
struct UserSummarySections: View {
    let d: UserSummary
    let s: UserSummary.Stats
    let openFriend: (UserSummary.Friend) -> Void
    @State private var expanded: Set<String> = []

    var body: some View {
        Section {
            HStack {
                number(d.rides_hidden ? "—" : "\(s.total_rides)", s.total_rides == 1 ? L("ride", "paseo") : L("rides", "paseos"))
                number(d.rides_hidden ? "—" : String(format: s.total_km >= 100 ? "%.0f" : "%.1f", s.total_km * milesPerKm), L("miles", "millas"))
                number("\(s.points_added)", s.points_added == 1 ? L("place on the map", "lugar en el mapa") : L("places on the map", "lugares en el mapa"))
            }
        } footer: {
            if d.rides_hidden { Text(L("This person prefers not to show their rides.", "Esta persona prefiere no mostrar sus paseos.")) }
        }

        if !d.rides_hidden {
            let rides = d.rides ?? []
            Section(L("Latest rides", "Últimos paseos")) {
                if rides.isEmpty { empty(L("No rides to show.", "No hay paseos para mostrar.")) }
                ForEach(Array(cut("rides", rides, 3).enumerated()), id: \.offset) { _, r in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.title ?? L("Ride", "Paseo")).lineLimit(1)
                            Text(Self.format(r.started_at, L("MMM d, yyyy", "d 'de' MMM 'de' yyyy"))).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(RideFormat.km(r.distance_m, digits: 1)).fontWeight(.semibold).monospacedDigit()
                    }
                }
                more("rides", rides.count, 3)
            }
        }

        let badges = Badge.all(s.asMyStats).filter(\.achieved)
        Section(L("Badges (\(badges.count))", "Insignias (\(badges.count))")) {
            if badges.isEmpty { empty(L("No badges yet.", "Aún no hay insignias.")) }
            ForEach(cut("badges", badges, 3)) { b in
                HStack(spacing: 10) { Text(b.emoji).font(.title3); Text(b.title) }
            }
            more("badges", badges.count, 3)
        }

        let friends = d.friends ?? []
        Section(L("Friends (\(friends.count))", "Amigos (\(friends.count))")) {
            if friends.isEmpty { empty(L("No friends to show.", "No hay amigos para mostrar.")) }
            // Faces, 4 per line: two lines, the rest behind "Ver mais".
            if !friends.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 4), spacing: 12) {
                    ForEach(cut("friends", friends, 8)) { f in
                        Button { openFriend(f) } label: {
                            VStack(spacing: 4) {
                                ProfileAvatarView(avatarUrl: f.avatar_url, assetId: f.avatar ?? "bobcat", size: 48)
                                Text(f.username ?? L("Rider", "Ciclista")).font(.caption).lineLimit(1).foregroundStyle(Color(.label))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 4)
            }
            more("friends", friends.count, 8)
        }

        let groups = d.groups ?? []
        Section(L("Group rides (\(groups.count))", "Rodadas grupales (\(groups.count))")) {
            if groups.isEmpty { empty(L("Not in any group rides.", "No participa en ninguna rodada grupal.")) }
            ForEach(cut("groups", groups, 3)) { g in
                HStack(spacing: 10) { Text("🚴").font(.title3); Text(g.title ?? L("Group ride", "Rodada grupal")) }
            }
            more("groups", groups.count, 3)
        }
    }

    private func number(_ v: String, _ l: String) -> some View {
        VStack(spacing: 1) {
            Text(v).font(.title3.weight(.bold)).monospacedDigit()
            Text(l).font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func empty(_ t: String) -> some View { Text(t).font(.footnote).foregroundStyle(.secondary) }

    private func cut<T>(_ key: String, _ all: [T], _ limit: Int) -> [T] {
        expanded.contains(key) ? all : Array(all.prefix(limit))
    }

    @ViewBuilder
    private func more(_ key: String, _ total: Int, _ limit: Int) -> some View {
        if total > limit {
            let open = expanded.contains(key)
            Button(open ? L("Show less", "Ver menos") : L("See more (\(total - limit))", "Ver más (\(total - limit))")) {
                if open { expanded.remove(key) } else { expanded.insert(key) }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
    }

    static func format(_ d: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale.app
        f.dateFormat = pattern
        return f.string(from: d)
    }
}

/// Makes a person's photo and name open their summary.
private struct UserSummaryTap: ViewModifier {
    let userId: UUID
    let username: String
    let avatar: String?
    let avatarUrl: String?
    let enabled: Bool
    let onChange: () -> Void
    @State private var open = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Rectangle())
                .onTapGesture { open = true }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(L("Opens this person's summary", "Abre el resumen de la persona"))
                .sheet(isPresented: $open) {
                    NavigationStack {
                        UserSummaryView(userId: userId, username: username, avatar: avatar,
                                        avatarUrl: avatarUrl, onChange: onChange)
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) { Button(L("Close", "Cerrar")) { open = false } }
                            }
                    }
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
        } else {
            content
        }
    }
}

extension View {
    func opensUserSummary(_ id: UUID, _ username: String?, _ avatar: String?, _ avatarUrl: String?,
                          enabled: Bool = true, onChange: @escaping () -> Void = {}) -> some View {
        modifier(UserSummaryTap(userId: id, username: username ?? L("Rider", "Ciclista"), avatar: avatar,
                                avatarUrl: avatarUrl, enabled: enabled, onChange: onChange))
    }
}
