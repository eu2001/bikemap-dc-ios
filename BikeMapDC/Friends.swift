import CoreLocation
import SwiftUI
import MapKit
import Supabase

// MARK: - Data

struct UserResult: Decodable, Identifiable {
    let id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    var friendship: String          // none | sent | received | friends
    var created_at: Date? = nil     // browse_users only
}

struct FriendRow: Decodable, Identifiable {
    let request_id: UUID
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let relation: String            // friends | sent | received
    let km_this_year: Double?
    let last_ride_at: Date?
    var id: UUID { request_id }
}

struct RankRow: Decodable, Identifiable {
    let rank: Int
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let km: Double
    let rides: Int
    let is_me: Bool
    var id: UUID { user_id }
}

enum FriendAPI {
    struct Q: Encodable { let q: String }
    struct Target: Encodable { let target: UUID }
    struct Other: Encodable { let other: UUID }
    struct Respond: Encodable { let request_id: UUID; let accept: Bool }
    struct Rank: Encodable { let p_scope: String }

    struct Page: Encodable { let p_limit: Int; let p_offset: Int }
    /// Everyone in my city, newest accounts first (max 100, server-side).
    static func browse(limit: Int, offset: Int) async throws -> [UserResult] {
        try await supabase.rpc("browse_users", params: Page(p_limit: limit, p_offset: offset)).execute().value
    }
    static func search(_ q: String) async throws -> [UserResult] {
        try await supabase.rpc("search_users", params: Q(q: q)).execute().value
    }
    static func send(_ id: UUID) async throws -> String {
        try await supabase.rpc("send_friend_request", params: Target(target: id)).execute().value
    }
    static func respond(_ req: UUID, accept: Bool) async throws {
        try await supabase.rpc("respond_friend_request", params: Respond(request_id: req, accept: accept)).execute()
    }
    static func remove(_ id: UUID) async throws {
        try await supabase.rpc("remove_friend", params: Other(other: id)).execute()
    }
    static func friends() async throws -> [FriendRow] {
        try await supabase.rpc("my_friends").execute().value
    }
    static func ranking(_ scope: String) async throws -> [RankRow] {
        try await supabase.rpc("ride_ranking", params: Rank(p_scope: scope)).execute().value
    }
}

private func avatar(_ url: String?, _ asset: String?, size: CGFloat = 40) -> some View {
    ProfileAvatarView(avatarUrl: url, assetId: asset ?? "bobcat", size: size)
}

// MARK: - Amigos tab

struct FriendsTab: View {
    @ObservedObject var appState: AppState
    enum Top: CaseIterable {
    case friends, groups
    var rawValue: String {
        switch self {
        case .friends: return L("Friends", "Amigos")
        case .groups: return L("Group rides", "Rodadas grupales")
        }
    }
}
    enum Segment: CaseIterable {
    case activity, friends, ranking
    var rawValue: String {
        switch self {
        case .activity: return L("Activity", "Actividad")
        case .friends: return L("Friends", "Amigos")
        case .ranking: return L("Leaderboard", "Ranking")
        }
    }
}
    @State private var top: Top = .friends
    @State private var segment: Segment = .activity

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $top) {
                    ForEach(Top.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal).padding(.top, 8).padding(.bottom, 4)
                if top == .groups {
                    if appState.currentUserId == nil {
                        LoginPrompt(appState: appState, icon: "person.3",
                                    title: L("Group rides", "Rodadas grupales"),
                                    text: L("Sign in to see and share group rides.", "Inicia sesión para ver y compartir rodadas grupales."))
                    } else {
                        GroupRidesView(appState: appState)
                    }
                } else if appState.currentUserId == nil {
                    LoginPrompt(appState: appState, icon: "person.2",
                                title: L("Ride with your friends", "Pedalea con tus amigos"),
                                text: L("Sign in to add friends, see their rides and the mileage leaderboard.", "Inicia sesión para agregar amigos, ver sus paseos y el ranking de kilómetros."))
                } else {
                    Picker("", selection: $segment) {
                        ForEach(Segment.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal).padding(.vertical, 8)
                    // The Amigos segment has its own list of requests.
                    if segment != .friends {
                        PendingRequestsCard(appState: appState) { segment = .friends }
                    }
                    switch segment {
                    case .activity: ActivityFeedView(appState: appState)
                    case .friends: FriendsList(appState: appState)
                    case .ranking: RankingList(appState: appState)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(L("Friends", "Amigos"))
            .navigationDestination(for: FeedRide.self) { RideDetailView(ride: $0) }
            .onAppear { openGroupsIfAsked() }
            .onChange(of: appState.showGroupRides) { openGroupsIfAsked() }
            .onChange(of: appState.showFriendsList) { openGroupsIfAsked() }
        }
    }

    /// A group-ride notification was tapped: show Grupos de pedal.
    private func openGroupsIfAsked() {
        if appState.showFriendsList {
            top = .friends
            segment = .friends
            appState.showFriendsList = false
        }
        guard appState.showGroupRides else { return }
        top = .groups
        appState.showGroupRides = false
    }
}

/// "Pedidos de conexão": requests waiting for my answer, on top of the tab
/// until each one is accepted or refused.
private struct PendingRequestsCard: View {
    @ObservedObject var appState: AppState
    var seeAll: () -> Void
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        if !appState.pendingFriends.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("👋 Connection requests (\(appState.pendingFriends.count))", "👋 Solicitudes de conexión (\(appState.pendingFriends.count))"))
                    .font(.subheadline.weight(.bold))
                ForEach(appState.pendingFriends.prefix(2)) { r in
                    HStack(spacing: 10) {
                        HStack(spacing: 10) {
                            avatar(r.avatar_url, r.avatar, size: 34)
                            Text(r.username ?? "—").fontWeight(.semibold).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .opensUserSummary(r.user_id, r.username, r.avatar, r.avatar_url) {
                            Task { await appState.refreshSocial() }
                        }
                        Button(L("Decline", "Rechazar")) { answer(r, false) }.buttonStyle(.bordered).tint(.secondary)
                        Button(L("Accept", "Aceptar")) { answer(r, true) }.buttonStyle(.borderedProminent).tint(.green)
                    }
                    .controlSize(.small)
                    .disabled(busy)
                }
                if failed {
                    Text(L("Couldn't respond to the request.", "No se pudo responder a la solicitud.")).font(.caption).foregroundStyle(.red)
                }
                if appState.pendingFriends.count > 2 {
                    Button(L("See all (\(appState.pendingFriends.count))", "Ver todas (\(appState.pendingFriends.count))"), action: seeAll)
                        .font(.subheadline).frame(maxWidth: .infinity)
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal).padding(.bottom, 8)
        }
    }

    private func answer(_ r: FriendRow, _ accept: Bool) {
        busy = true
        Task {
            do { try await FriendAPI.respond(r.request_id, accept: accept); failed = false }
            catch { failed = true }
            await appState.refreshSocial()
            busy = false
        }
    }
}

// MARK: Atividade

private struct ActivityFeed: View {
    @State private var rides: [FeedRide] = []
    @State private var loading = true

    var body: some View {
        List {
            if loading && rides.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if rides.isEmpty {
                ContentUnavailableView(L("Nothing here yet", "Nada por aquí todavía"), systemImage: "bicycle",
                    description: Text(L("Add friends to see their rides here.", "Agrega amigos para ver sus paseos aquí.")))
                    .listRowBackground(Color.clear)
            } else {
                ForEach(rides) { r in
                    ZStack {
                        NavigationLink(value: r) { EmptyView() }.opacity(0)
                        FeedCard(ride: r) { Task { await load() } }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        if let f = try? await RideAPI.feed(limit: 50) { rides = f }
        loading = false
    }
}

private struct FeedCard: View {
    let ride: FeedRide
    var onBlocked: () -> Void = {}
    @State private var track: [CLLocationCoordinate2D] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                avatar(ride.avatar_url, ride.avatar, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ride.is_mine ? L("You", "Tú") : (ride.username ?? L("Rider", "Ciclista"))).fontWeight(.semibold)
                    Text(RideFormat.relative(ride.started_at)).font(.caption).foregroundStyle(Color(.secondaryLabel))
                }
                Spacer()
                if !ride.is_mine {
                    UserActionsMenu(userId: ride.user_id, username: ride.username ?? L("Rider", "Ciclista"), onBlocked: onBlocked)
                }
            }
            Text(ride.title).font(.headline)
            HStack(spacing: 18) {
                stat(RideFormat.km(ride.distance_m, digits: 1), L("distance", "distancia"))
                stat(RideFormat.duration(ride.duration_s), L("time", "tiempo"))
                stat(RideFormat.speed(meters: ride.distance_m, seconds: ride.duration_s), L("average", "promedio"))
            }
            RideTrackMap(coordinates: track, showEnds: ride.is_mine, interactive: false)
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .task(id: ride.ride_id) { track = await TrackCache.shared.get(ride.ride_id) }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).fontWeight(.semibold).monospacedDigit()
            Text(l).font(.caption2).foregroundStyle(Color(.secondaryLabel))
        }
    }
}

// MARK: Amigos (search + requests)

private struct FriendsList: View {
    @ObservedObject var appState: AppState
    @State private var query = ""
    @State private var results: [UserResult] = []
    @State private var searching = false
    @State private var rows: [FriendRow] = []
    @State private var toRemove: FriendRow?
    @State private var error: String?
    @State private var suggestions: [SuggestedUser] = []
    // "Pessoas no BikeMap" (browse_users): 15 per page, at most 100.
    @State private var people: [UserResult] = []
    @State private var peopleEnd = false
    @State private var peopleLoading = false
    private let peoplePage = 15
    private let peopleMax = 100

    var body: some View {
        List {
            Section {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Search by username", "Buscar por nombre de usuario"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if searching { ProgressView() }
                }
                ForEach($results) { $u in
                    HStack(spacing: 10) {
                        HStack(spacing: 10) {
                            avatar(u.avatar_url, u.avatar, size: 34)
                            Text(u.username ?? "—")
                            Spacer(minLength: 0)
                        }
                        .opensUserSummary(u.id, u.username, u.avatar, u.avatar_url) {
                            Task { await load(); await search(debounce: false) }
                        }
                        searchButton($u)
                        UserActionsMenu(userId: u.id, username: u.username ?? L("Rider", "Ciclista")) {
                            Task { await load(); await search(debounce: false) }
                        }
                    }
                }
                if query.count >= 2 && !searching && results.isEmpty {
                    Text(L("No one found", "No se encontró a nadie")).font(.footnote).foregroundStyle(.secondary)
                }
            }

            if appState.currentUserId != nil && !people.isEmpty {
                Section {
                    ForEach($people) { $u in
                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                avatar(u.avatar_url, u.avatar, size: 34)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(u.username ?? "—")
                                    if let d = u.created_at {
                                        Text(L("Joined \(Self.monthYear(d))", "Se unió en \(Self.monthYear(d))"))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .opensUserSummary(u.id, u.username, u.avatar, u.avatar_url) {
                                Task { await load(); await loadPeople() }
                            }
                            searchButton($u)
                            UserActionsMenu(userId: u.id, username: u.username ?? L("Rider", "Ciclista")) {
                                Task { await load(); await loadPeople() }
                            }
                        }
                    }
                    if !peopleEnd || people.count > peoplePage {
                        HStack(spacing: 24) {
                            if !peopleEnd {
                                Button {
                                    Task { await loadMorePeople() }
                                } label: {
                                    if peopleLoading { ProgressView() } else { Text(L("Show more", "Ver más")) }
                                }
                                .disabled(peopleLoading)
                            }
                            if people.count > peoplePage {
                                Button(L("Show less", "Ver menos")) {
                                    people = Array(people.prefix(peoplePage))
                                    peopleEnd = false
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("People on BikeMap", "Personas en BikeMap"))
                        Text(L("Newest first", "Más nuevos primero")).font(.caption2).textCase(nil)
                    }
                }
            }

            if query.isEmpty && !suggestions.isEmpty {
                Section(L("People you may know", "Personas que quizá conozcas")) {
                    SuggestionsRow(people: $suggestions) { Task { await load() } }
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            let received = rows.filter { $0.relation == "received" }
            let friends = rows.filter { $0.relation == "friends" }
            let sent = rows.filter { $0.relation == "sent" }

            if !received.isEmpty {
                Section(L("Received requests", "Solicitudes recibidas")) {
                    ForEach(received) { r in
                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                avatar(r.avatar_url, r.avatar, size: 34)
                                Text(r.username ?? "—").fontWeight(.semibold)
                                Spacer(minLength: 0)
                            }
                            .opensUserSummary(r.user_id, r.username, r.avatar, r.avatar_url) { Task { await load() } }
                            Button(L("Decline", "Rechazar")) { act { try await FriendAPI.respond(r.request_id, accept: false) } }
                                .buttonStyle(.bordered).tint(.secondary)
                            Button(L("Accept", "Aceptar")) { act { try await FriendAPI.respond(r.request_id, accept: true) } }
                                .buttonStyle(.borderedProminent).tint(.green)
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(L("Friends (\(friends.count))", "Amigos (\(friends.count))")) {
                if friends.isEmpty {
                    Text(L("Search for your friends by username and tap Connect. Once they accept, you can see each other's rides.", "Busca a tus amigos por nombre de usuario y toca Conectar. Cuando acepten, verán los paseos del otro."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(friends) { f in
                    HStack(spacing: 10) {
                        HStack(spacing: 10) {
                        avatar(f.avatar_url, f.avatar, size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(f.username ?? "—").fontWeight(.semibold)
                            Text(f.last_ride_at.map { L("Last ride ", "Último paseo ") + RideFormat.relative($0) } ?? L("No rides yet", "Aún sin paseos"))
                                .font(.caption).foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        Text(String(format: "%.0f mi", (f.km_this_year ?? 0) * milesPerKm)).monospacedDigit()
                            .foregroundStyle(Color(.secondaryLabel))
                        }
                        .opensUserSummary(f.user_id, f.username, f.avatar, f.avatar_url) { Task { await load() } }
                        UserActionsMenu(userId: f.user_id, username: f.username ?? L("Rider", "Ciclista")) {
                            Task { await load() }
                        }
                    }
                    .swipeActions {
                        Button(L("Undo", "Deshacer"), role: .destructive) { toRemove = f }
                    }
                    .contextMenu {
                        Button(L("Unfriend", "Eliminar amistad"), systemImage: "person.badge.minus", role: .destructive) { toRemove = f }
                    }
                }
            }

            if !sent.isEmpty {
                Section(L("Sent requests", "Solicitudes enviadas")) {
                    ForEach(sent) { s in
                        HStack(spacing: 10) {
                            HStack(spacing: 10) {
                                avatar(s.avatar_url, s.avatar, size: 34)
                                Text(s.username ?? "—")
                                Spacer(minLength: 0)
                            }
                            .opensUserSummary(s.user_id, s.username, s.avatar, s.avatar_url) { Task { await load() } }
                            Button(L("Cancel", "Cancelar")) { act { try await FriendAPI.remove(s.user_id) } }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                }
            }
        }
        .refreshable { await load(); await loadPeople() }
        .task { await load() }
        .onAppear { Task { await loadPeople() } }
        .task(id: query) { await search() }
        .confirmationDialog(L("Unfriend \(toRemove?.username ?? "")?", "¿Eliminar a \(toRemove?.username ?? "") de tus amigos?"),
                            isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }),
                            titleVisibility: .visible) {
            Button(L("Unfriend", "Eliminar amistad"), role: .destructive) {
                if let f = toRemove { act { try await FriendAPI.remove(f.user_id) } }
            }
        } message: { Text(L("You'll stop seeing each other's rides.", "Dejarán de ver los paseos del otro.")) }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    @ViewBuilder
    private func searchButton(_ u: Binding<UserResult>) -> some View {
        switch u.wrappedValue.friendship {
        case "friends":
            Label(L("Friends", "Amigos"), systemImage: "checkmark").font(.caption).foregroundStyle(.green)
        case "sent":
            Text(L("Request sent", "Solicitud enviada")).font(.caption).foregroundStyle(.secondary)
        default:
            Button(u.wrappedValue.friendship == "received" ? L("Accept", "Aceptar") : L("Connect", "Conectar")) {
                let id = u.wrappedValue.id
                Task {
                    do {
                        let r = try await FriendAPI.send(id)
                        u.wrappedValue.friendship = r
                        await load()
                    } catch {
                        self.error = "\(error)".contains("blocked")
                            ? L("This person can't be added.", "No se puede agregar a esta persona.")
                            : L("Couldn't send the request. Try again later.", "No se pudo enviar la solicitud. Inténtalo más tarde.")
                    }
                }
            }
            .buttonStyle(.borderedProminent).controlSize(.small)
        }
    }

    private func act(_ op: @escaping () async throws -> Void) {
        Task {
            do { try await op() } catch { self.error = L("Something went wrong. Try again.", "Algo salió mal. Inténtalo de nuevo.") }
            await load()
            await search(debounce: false)
        }
    }

    private func load() async {
        SuggestionAPI.reportArea(LastKnownLocation.coordinate ?? CLLocationManager().location?.coordinate)
        if let r = try? await FriendAPI.friends() {
            rows = r
            appState.pendingFriends = r.filter { $0.relation == "received" }
        }
        if let s = try? await SuggestionAPI.list() { suggestions = s }
    }

    /// Page 1 of "Pessoas no BikeMap" (reloaded each time the screen opens).
    private func loadPeople() async {
        guard appState.currentUserId != nil else { people = []; return }
        guard let page = try? await FriendAPI.browse(limit: peoplePage, offset: 0) else { return }
        people = page
        peopleEnd = page.count < peoplePage
    }

    private func loadMorePeople() async {
        guard !peopleLoading, people.count < peopleMax else { peopleEnd = true; return }
        peopleLoading = true
        if let page = try? await FriendAPI.browse(limit: peoplePage, offset: people.count) {
            let known = Set(people.map(\.id))
            people += page.filter { !known.contains($0.id) }
            peopleEnd = page.count < peoplePage || people.count >= peopleMax
        }
        peopleLoading = false
    }

    static func monthYear(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale.app
        f.dateFormat = L("MMMM yyyy", "MMMM 'de' yyyy")
        return f.string(from: d)
    }

    private func search(debounce: Bool = true) async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { results = []; return }
        if debounce { try? await Task.sleep(nanoseconds: 400_000_000) }
        if Task.isCancelled { return }
        searching = true
        results = (try? await FriendAPI.search(q)) ?? []
        searching = false
    }
}

// MARK: Ranking

private struct RankingList: View {
    @ObservedObject var appState: AppState
    @State private var scope = "friends"
    @State private var period: RankPeriod = .year   // "Este mês" / "Este ano" (Achievements.swift)
    @State private var rows: [RankRow] = []
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $scope) {
                Text(L("Friends' miles", "Millas de amigos")).tag("friends")
                Text(L("City miles", "Millas de la ciudad")).tag("city")
                Text(L("Contributions", "Contribuciones")).tag("points")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.bottom, 4)
            if scope == "points" {
                // Who added the most points to the map (was the 🏆 on the map).
                RankingView(appState: appState, embedded: true)
            } else {
                kmList
            }
        }
    }

    private static let cityTop = 20
    /// The city shows the 20 first; my own row comes after them when I'm
    /// further down, and goes on top instead.
    private var listed: [RankRow] { scope == "city" ? Array(rows.prefix(Self.cityTop)) : rows }
    private var meBelow: RankRow? {
        scope == "city" ? rows.dropFirst(Self.cityTop).first { $0.is_me } : nil
    }

    private var kmList: some View {
        List {
            Picker("", selection: $period) {
                ForEach(RankPeriod.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            if let me = meBelow {
                Section {
                    MyPositionRow(position: me.rank, text: L("You rode \(String(format: "%.1f", me.km * milesPerKm)) mi \(period == .month ? "this month" : "in \(String(Calendar.current.component(.year, from: Date())))")", "Pedaleaste \(String(format: "%.1f", me.km * milesPerKm)) mi \(period == .month ? "este mes" : "en \(String(Calendar.current.component(.year, from: Date())))")"))
                }
            }
            Section(period == .month
                    ? L("Miles in \(MonthFormat.monthName(year: Calendar.current.component(.year, from: Date()), month: Calendar.current.component(.month, from: Date())))", "Millas en \(MonthFormat.monthName(year: Calendar.current.component(.year, from: Date()), month: Calendar.current.component(.month, from: Date())))")
                    : L("Miles in \(String(Calendar.current.component(.year, from: Date())))", "Millas en \(String(Calendar.current.component(.year, from: Date())))")) {
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty {
                    Text(scope == "friends"
                         ? L("No one has ridden yet \(period == .month ? "this month" : "this year"). Record a ride and invite your friends!", "Nadie ha pedaleado aún \(period == .month ? "este mes" : "este año"). ¡Graba un paseo e invita a tus amigos!")
                         : L("No one in the city has recorded rides yet \(period == .month ? "this month" : "this year").", "Nadie en la ciudad ha grabado paseos aún \(period == .month ? "este mes" : "este año")."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(listed) { r in
                    HStack(spacing: 10) {
                        Text(medal(r.rank)).font(r.rank <= 3 ? .title3 : .body.weight(.semibold))
                            .frame(width: 34)
                            .monospacedDigit()
                        avatar(r.avatar_url, r.avatar, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.is_me ? L("You", "Tú") : (r.username ?? "—")).fontWeight(r.is_me ? .bold : .regular)
                            Text(L("\(r.rides) ride\(r.rides == 1 ? "" : "s")", "\(r.rides) paseo\(r.rides == 1 ? "" : "s")"))
                                .font(.caption).foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        Text(String(format: "%.1f mi", r.km * milesPerKm))
                            .fontWeight(.semibold).monospacedDigit()
                    }
                    .opensUserSummary(r.user_id, r.username, r.avatar, r.avatar_url, enabled: !r.is_me)
                    .listRowBackground(r.is_me ? Color.green.opacity(0.12) : nil)
                }
            }
        }
        .refreshable { await load() }
        .task(id: "\(scope)-\(period.rawValue)") { if scope != "points" { await load() } }
    }

    private func medal(_ rank: Int) -> String {
        switch rank { case 1: return "🥇"; case 2: return "🥈"; case 3: return "🥉"; default: return "\(rank)º" }
    }

    private func load() async {
        loading = true
        rows = []   // never the other scope's rows while loading
        rows = (try? await (period == .month ? FriendAPI.rankingMonth(scope) : FriendAPI.ranking(scope))) ?? []
        loading = false
    }
}
