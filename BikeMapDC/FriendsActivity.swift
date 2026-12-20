import SwiftUI
import MapKit
import Supabase

// Amigos → Atividade: friends' rides (with likes) and the places they added.
// Backed by sql/15_friends_activity_likes.sql. Only friends' activity is ever returned.

// MARK: - Data

struct ActivityItem: Decodable, Identifiable, Equatable {
    let kind: String                // ride | point
    let at: Date
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let is_mine: Bool
    let ride_id: UUID?
    let title: String?
    let started_at: Date?
    let ended_at: Date?
    let distance_m: Double?
    let duration_s: Int?
    let visibility: String?
    var like_count: Int
    var liked_by_me: Bool
    var likers: [String]
    let poi_id: String?
    let poi_type: String?
    let poi_lat: Double?
    let poi_lng: Double?

    var id: String { (ride_id?.uuidString ?? poi_id ?? "") + kind }
    var name: String { is_mine ? L("You", "Tú") : (username ?? L("Rider", "Ciclista")) }

    var feedRide: FeedRide? {
        guard kind == "ride", let ride_id, let started_at, let ended_at else { return nil }
        return FeedRide(ride_id: ride_id, user_id: user_id, username: username, avatar: avatar,
                        avatar_url: avatar_url, title: title ?? L("Ride", "Paseo"), started_at: started_at,
                        ended_at: ended_at, distance_m: distance_m ?? 0, duration_s: duration_s ?? 0,
                        visibility: visibility ?? "friends", is_mine: is_mine)
    }
}

struct RideLiker: Decodable, Identifiable {
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    var id: UUID { user_id }
}

enum ActivityAPI {
    struct Args: Encodable { let p_limit: Int }
    struct Ride: Encodable { let p_ride: UUID }
    struct LikeResult: Decodable { let liked: Bool; let count: Int }

    static func feed(limit: Int = 60) async throws -> [ActivityItem] {
        try await supabase.rpc("friends_activity", params: Args(p_limit: limit)).execute().value
    }
    static func toggleLike(_ ride: UUID) async throws -> LikeResult {
        try await supabase.rpc("toggle_ride_like", params: Ride(p_ride: ride)).execute().value
    }
    static func likers(_ ride: UUID) async throws -> [RideLiker] {
        try await supabase.rpc("ride_likers", params: Ride(p_ride: ride)).execute().value
    }
}

/// "Curtido por ana, joão e mais 2"
func likedByText(_ names: [String], total: Int) -> String? {
    guard total > 0 else { return nil }
    let shown = Array(names.prefix(2))
    let rest = total - shown.count
    if shown.isEmpty { return total == 1 ? L("1 like", "1 me gusta") : L("\(total) likes", "\(total) me gusta") }
    var s = L("Liked by ", "Le gusta a ") + shown.joined(separator: ", ")
    if rest > 0 { s += L(" and \(rest) more", " y \(rest) más") }
    return s
}

// MARK: - Feed

struct ActivityFeedView: View {
    @ObservedObject var appState: AppState
    @State private var items: [ActivityItem] = []
    @State private var loading = true
    @State private var likersFor: UUID?

    private var weekRides: [ActivityItem] {
        let start = Date().addingTimeInterval(-7 * 86_400)
        return items.filter { $0.kind == "ride" && !$0.is_mine && $0.at >= start }
    }

    var body: some View {
        List {
            if loading && items.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if items.isEmpty {
                ContentUnavailableView(L("Nothing here yet", "Nada por aquí todavía"), systemImage: "bicycle",
                    description: Text(L("Add friends to see their rides and the places they add to the map.", "Agrega amigos para ver sus paseos y los lugares que agregan al mapa.")))
                    .listRowBackground(Color.clear)
            } else {
                if !weekRides.isEmpty { weekSummary.plainRow() }
                ForEach($items) { $item in
                    if item.kind == "ride", let ride = item.feedRide {
                        ZStack {
                            NavigationLink(value: ride) { EmptyView() }.opacity(0)
                            ActivityRideCard(item: $item, onBlocked: { Task { await load() } },
                                             showLikers: { likersFor = item.ride_id })
                        }
                        .plainRow()
                    } else if item.kind == "point" {
                        ActivityPointCard(item: item) {
                            if let lat = item.poi_lat, let lng = item.poi_lng {
                                appState.selectedTab = .map
                                appState.centerOnCoordinate = .init(latitude: lat, longitude: lng)
                                if let poi = appState.pois.first(where: { abs($0.lat - lat) < 1e-6 && abs($0.lng - lng) < 1e-6 }) {
                                    appState.selectedPOI = poi
                                }
                            }
                        }
                        .plainRow()
                    }
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: Binding(get: { likersFor != nil }, set: { if !$0 { likersFor = nil } })) {
            if let id = likersFor { LikersSheet(rideId: id) }
        }
    }

    private var weekSummary: some View {
        let km = weekRides.reduce(0) { $0 + ($1.distance_m ?? 0) } / 1000 * milesPerKm
        let people = Set(weekRides.map(\.user_id)).count
        return HStack(spacing: 14) {
            Image(systemName: "flame.fill").font(.title2).foregroundStyle(.orange)
                .frame(width: 44, height: 44)
                .background(Color.orange.opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Your friends this week", "Tus amigos esta semana")).font(.subheadline.weight(.semibold))
                Text(L("\(String(format: "%.1f", km)) mi in \(weekRides.count) ride\(weekRides.count == 1 ? "" : "s") · \(people) friend\(people == 1 ? "" : "s")", "\(String(format: "%.1f", km)) mi en \(weekRides.count) paseo\(weekRides.count == 1 ? "" : "s") · \(people) amigo\(people == 1 ? "" : "s")"))
                    .font(.footnote).foregroundStyle(Color(.secondaryLabel))
            }
            Spacer()
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func load() async {
        if let f = try? await ActivityAPI.feed() { items = f }
        loading = false
    }
}

private extension View {
    func plainRow() -> some View {
        self.listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: Ride card

struct ActivityRideCard: View {
    @Binding var item: ActivityItem
    var onBlocked: () -> Void
    var showLikers: () -> Void
    @State private var track: [CLLocationCoordinate2D] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    ProfileAvatarView(avatarUrl: item.avatar_url, assetId: item.avatar ?? "bobcat", size: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).fontWeight(.semibold)
                        Text(RideFormat.relative(item.at)).font(.caption).foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer(minLength: 0)
                }
                .opensUserSummary(item.user_id, item.username, item.avatar, item.avatar_url,
                                  enabled: !item.is_mine, onChange: onBlocked)
                if !item.is_mine {
                    UserActionsMenu(userId: item.user_id, username: item.username ?? L("Rider", "Ciclista"), onBlocked: onBlocked)
                }
            }
            Text(item.title ?? L("Ride", "Paseo")).font(.headline)
            HStack(spacing: 18) {
                stat(RideFormat.km(item.distance_m ?? 0, digits: 1), L("distance", "distancia"))
                stat(RideFormat.duration(item.duration_s ?? 0), L("time", "tiempo"))
                stat(RideFormat.speed(meters: item.distance_m ?? 0, seconds: item.duration_s ?? 0), L("average", "promedio"))
            }
            RideTrackMap(coordinates: track, showEnds: item.is_mine, interactive: false)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
            LikeBar(item: $item, showLikers: showLikers)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .task(id: item.ride_id) { if let id = item.ride_id { track = await TrackCache.shared.get(id) } }
    }

    private func stat(_ v: String, _ l: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(v).fontWeight(.semibold).monospacedDigit()
            Text(l).font(.caption2).foregroundStyle(Color(.secondaryLabel))
        }
    }
}

/// Heart + "Curtido por …". You can't like your own ride, but you see who did.
struct LikeBar: View {
    @Binding var item: ActivityItem
    var showLikers: () -> Void
    @State private var busy = false
    @State private var bounce = false

    var body: some View {
        HStack(spacing: 10) {
            if item.is_mine {
                Image(systemName: item.like_count > 0 ? "heart.fill" : "heart")
                    .foregroundStyle(item.like_count > 0 ? .red : Color(.tertiaryLabel))
            } else {
                Button(action: toggle) {
                    Image(systemName: item.liked_by_me ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(item.liked_by_me ? .red : .primary)
                        .scaleEffect(bounce ? 1.35 : 1)
                        .frame(width: 36, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.liked_by_me ? L("Unlike", "Quitar me gusta") : L("Like", "Me gusta"))
                .sensoryFeedback(.impact(weight: .light), trigger: item.liked_by_me)
            }
            if let text = likedByText(item.likers, total: item.like_count) {
                Button(action: showLikers) {
                    Text(text).font(.footnote).foregroundStyle(Color(.secondaryLabel)).lineLimit(1)
                }
                .buttonStyle(.plain)
            } else if !item.is_mine {
                Text(L("Be the first to like", "Sé el primero en dar me gusta")).font(.footnote).foregroundStyle(Color(.tertiaryLabel))
            }
            Spacer()
        }
    }

    private func toggle() {
        guard !busy, let id = item.ride_id else { return }
        busy = true
        // Update right away; the server answer corrects it if needed.
        let wasLiked = item.liked_by_me
        item.liked_by_me.toggle()
        item.like_count += wasLiked ? -1 : 1
        if wasLiked { item.likers.removeAll { $0 == L("You", "Tú") } } else { item.likers.insert(L("You", "Tú"), at: 0) }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) { bounce = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withAnimation(.spring) { bounce = false } }
        Task {
            if let r = try? await ActivityAPI.toggleLike(id) {
                item.liked_by_me = r.liked
                item.like_count = r.count
            } else {
                item.liked_by_me = wasLiked
                item.like_count += wasLiked ? 1 : -1
                if wasLiked { item.likers.insert(L("You", "Tú"), at: 0) } else { item.likers.removeAll { $0 == L("You", "Tú") } }
            }
            busy = false
        }
    }
}

// MARK: Point card

struct ActivityPointCard: View {
    let item: ActivityItem
    var openOnMap: () -> Void

    private var type: POIType? { item.poi_type.flatMap(POIType.init(rawValue:)) }

    var body: some View {
        Button(action: openOnMap) {
            HStack(alignment: .top, spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    ProfileAvatarView(avatarUrl: item.avatar_url, assetId: item.avatar ?? "bobcat", size: 40)
                    Text(type?.emoji ?? "📍").font(.system(size: 15))
                        .frame(width: 24, height: 24)
                        .background(Color(.systemBackground), in: Circle())
                        .offset(x: 6, y: 6)
                }
                VStack(alignment: .leading, spacing: 3) {
                    (Text(item.name).fontWeight(.semibold)
                     + Text(item.is_mine ? L(" added ", " agregaste ") : L(" added ", " agregó "))
                     + Text(article + (type?.label ?? L("place", "lugar"))).fontWeight(.semibold))
                        .font(.subheadline)
                    if let t = item.title, !t.isEmpty {
                        Text(t).font(.footnote).foregroundStyle(Color(.secondaryLabel)).lineLimit(2)
                    }
                    Text(RideFormat.relative(item.at)).font(.caption2).foregroundStyle(Color(.tertiaryLabel))
                }
                Spacer(minLength: 0)
                Image(systemName: "map").foregroundStyle(.blue).padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityHint(L("Show on map", "Mostrar en el mapa"))
    }

    /// "um novo Paraciclo", "uma nova Bomba de ar"
    private var article: String {
        L("a new ", "un nuevo ")
    }
}

// MARK: Who liked

struct LikersSheet: View {
    let rideId: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var people: [RideLiker] = []
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if loading { HStack { Spacer(); ProgressView(); Spacer() } }
                ForEach(people) { p in
                    HStack(spacing: 10) {
                        ProfileAvatarView(avatarUrl: p.avatar_url, assetId: p.avatar ?? "bobcat", size: 36)
                        Text(p.username ?? "—")
                        Spacer()
                        Image(systemName: "heart.fill").foregroundStyle(.red)
                    }
                }
                if !loading {
                    Text(L("Only your friends' names are shown.", "Solo aparecen los nombres de tus amigos.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L("Likes", "Me gusta"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
            .task {
                people = (try? await ActivityAPI.likers(rideId)) ?? []
                loading = false
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Likes on the ride detail screen.
struct RideLikesSection: View {
    let ride: FeedRide
    @State private var people: [RideLiker] = []
    @State private var liked = false
    @State private var loaded = false
    @State private var myId: UUID?

    var body: some View {
        Section(L("Likes", "Me gusta")) {
            if !ride.is_mine {
                Button {
                    Task {
                        if let r = try? await ActivityAPI.toggleLike(ride.ride_id) { liked = r.liked }
                        await load()
                    }
                } label: {
                    Label(liked ? L("You liked", "Te gustó") : L("Like ride", "Dar me gusta al paseo"), systemImage: liked ? "heart.fill" : "heart")
                        .foregroundStyle(liked ? .red : .accentColor)
                }
                .sensoryFeedback(.impact(weight: .light), trigger: liked)
            }
            if loaded && people.isEmpty {
                Text(ride.is_mine ? L("No likes yet.", "Nadie ha dado me gusta aún.") : L("Be the first to like.", "Sé el primero en dar me gusta.")).foregroundStyle(.secondary)
            }
            ForEach(people) { p in
                HStack(spacing: 10) {
                    ProfileAvatarView(avatarUrl: p.avatar_url, assetId: p.avatar ?? "bobcat", size: 30)
                    Text(p.user_id == myId ? L("You", "Tú") : (p.username ?? "—"))
                    Spacer()
                    Image(systemName: "heart.fill").foregroundStyle(.red).font(.caption)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        myId = try? await supabase.auth.session.user.id
        people = (try? await ActivityAPI.likers(ride.ride_id)) ?? []
        liked = people.contains { $0.user_id == myId }
        loaded = true
    }
}

// MARK: - Suggestions ("Pessoas que você pode conhecer")

struct SuggestedUser: Decodable, Identifiable, Equatable {
    let id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
}

enum SuggestionAPI {
    struct Limit: Encodable { let p_limit: Int }
    struct Target: Encodable { let p_target: UUID }
    struct Area: Encodable { let p_lat: Double; let p_lng: Double }

    static func list() async throws -> [SuggestedUser] {
        try await supabase.rpc("suggest_friends", params: Limit(p_limit: 12)).execute().value
    }
    static func dismiss(_ id: UUID) async {
        _ = try? await supabase.rpc("dismiss_friend_suggestion", params: Target(p_target: id)).execute()
    }

    /// Sends only a rough area (the server rounds it to about 1 km and never shows it to anyone).
    /// At most once per app launch; the server also limits changes to one every 12 hours.
    @MainActor private static var sent = false
    @MainActor static func reportArea(_ c: CLLocationCoordinate2D?) {
        guard !sent, let c, supabase.auth.currentUser != nil else { return }
        sent = true
        Task { _ = try? await supabase.rpc("set_my_area", params: Area(p_lat: c.latitude, p_lng: c.longitude)).execute() }
    }
}

/// Horizontal cards with "Conectar". No reason, distance or place is ever shown.
struct SuggestionsRow: View {
    @Binding var people: [SuggestedUser]
    var onChange: () -> Void
    @State private var sent: Set<UUID> = []
    @State private var error: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(people) { p in card(p) }
            }
            .padding(.horizontal, 2).padding(.vertical, 4)
        }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    private func card(_ p: SuggestedUser) -> some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                ProfileAvatarView(avatarUrl: p.avatar_url, assetId: p.avatar ?? "bobcat", size: 56)
                Text(p.username ?? L("Rider", "Ciclista")).font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .opensUserSummary(p.id, p.username, p.avatar, p.avatar_url, onChange: onChange)
            if sent.contains(p.id) {
                Text(L("Request sent", "Solicitud enviada")).font(.caption).foregroundStyle(.secondary).frame(height: 28)
            } else {
                Button(L("Connect", "Conectar")) { connect(p) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .frame(width: 118)
        .padding(.vertical, 12).padding(.horizontal, 6)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .topTrailing) {
            if !sent.contains(p.id) {
                Button {
                    withAnimation { people.removeAll { $0.id == p.id } }
                    Task { await SuggestionAPI.dismiss(p.id) }
                } label: {
                    Image(systemName: "xmark").font(.caption2.weight(.bold))
                        .foregroundStyle(Color(.secondaryLabel)).padding(8)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Don't suggest again", "No sugerir de nuevo"))
            }
        }
    }

    private func connect(_ p: SuggestedUser) {
        Task {
            do {
                _ = try await FriendAPI.send(p.id)
                withAnimation { _ = sent.insert(p.id) }
                onChange()
            } catch {
                self.error = "\(error)".contains("blocked")
                    ? L("This person can't be added.", "No se puede agregar a esta persona.")
                    : L("Couldn't send the request. Try again later.", "No se pudo enviar la solicitud. Inténtalo más tarde.")
            }
        }
    }
}
