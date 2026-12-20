import Foundation
import MapKit
import Combine
import Supabase
import AuthenticationServices
import UserNotifications

// MARK: - Disk-cache helpers
// Snapshot of a fetched list, persisted to the Caches directory so the next
// cold launch can render the map without waiting for the network.

private struct CacheSnapshot<T: Codable>: Codable {
    let timestamp: Date
    let rows: [T]
}

private struct CachedInfraRow: Codable {
    let name: String
    let type: String
    let coordinates: [[Double]]
    let extensionKm: String?
    let reason: String?
    let status: String?
    let forecast: String?
    enum CodingKeys: String, CodingKey {
        case name, type, coordinates
        case extensionKm = "extension_km"
        case reason, status, forecast
    }
}

private let CacheTTL: TimeInterval = 24 * 60 * 60

private func cacheURL(_ name: String) -> URL {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    return dir.appendingPathComponent(name)
}

private func loadCache<T: Codable>(_ name: String, _: T.Type) -> CacheSnapshot<T>? {
    guard let data = try? Data(contentsOf: cacheURL(name)),
          let snap = try? JSONDecoder().decode(CacheSnapshot<T>.self, from: data)
    else { return nil }
    return snap
}

private func saveCache<T: Codable>(_ name: String, _ rows: [T]) {
    let snap = CacheSnapshot(timestamp: Date(), rows: rows)
    guard let data = try? JSONEncoder().encode(snap) else { return }
    try? data.write(to: cacheURL(name))
}

class AppState: ObservableObject {

    // MARK: - Auth

    @Published var currentUserName: String?
    @Published var currentUserId: UUID?
    @Published var currentProfile: ProfileRow?
    @Published var selectedBikeId: String? = UserDefaults.standard.string(forKey: "selectedBikeId") {
        didSet { UserDefaults.standard.set(selectedBikeId, forKey: "selectedBikeId") }
    }

    var selectedBike: BikeRow? {
        guard let id = selectedBikeId else { return nil }
        return bikes.first { $0.id.uuidString == id }
    }

    // MARK: - Data

    @Published var pois:           [POI]              = []
    @Published var bikes:          [BikeRow]          = []
    @Published var userPOIs:       [POI]              = []
    @Published var infraFeatures:  [BikeInfraFeature] = []

    // MARK: - Route planning (Phase 2)

    /// Currently displayed bike route. Set by `fetchBikeRoute(...)`, cleared
    /// by `clearBikeRoute()`. `BikeMapView` renders it as an MKPolyline
    /// overlay on top of the infra features.
    @Published var currentRoute: BikeRoute?
    @Published var routeLoading: Bool = false
    @Published var routeError: String?
    /// Safe-route plan (options, warnings, parking) — see RoutePlanner.swift.
    @Published var routePlan: RoutePlan?
    /// Set when the signed-in account turns out to be banned (shown as an alert).
    @Published var suspendedMessage: String?
    @Published var selectedRouteIndex: Int = 0
    @Published var showRouteSearch = false
    /// Set when an admin_message notification is opened: Perfil shows "Mensagens da equipe BikeMap".
    @Published var showTeamMessages = false
    /// Unread messages from the BikeMap team (my_admin_unread).
    @Published var teamUnread = 0

    /// Ask the `bike-route` edge function for a bike-optimized route from
    /// `from` to `to`. Sets `currentRoute` on success and returns the route.
    /// Returns nil on any failure (and sets `routeError`).
    @MainActor
    func fetchBikeRoute(from: CLLocationCoordinate2D,
                        to: CLLocationCoordinate2D,
                        profile: String = "cycling-regular") async -> BikeRoute? {
        routeError = nil
        // Too far from Greater São Paulo: don't route over highways.
        if DCBounds.kmOutsideCity(from) > DCBounds.maxRouteKmOutside
            || DCBounds.kmOutsideCity(to) > DCBounds.maxRouteKmOutside {
            self.currentRoute = nil
            self.routeError = DCBounds.routeTooFarMessage
            return nil
        }
        routeLoading = true
        defer { routeLoading = false }
        struct Body: Encodable {
            let from_lat: Double, from_lng: Double
            let to_lat: Double,   to_lng: Double
            let profile: String
        }
        do {
            let resp: BikeRouteResponse = try await supabase.functions.invoke(
                "bike-route",
                options: .init(body: Body(
                    from_lat: from.latitude, from_lng: from.longitude,
                    to_lat: to.latitude,     to_lng: to.longitude,
                    profile: profile))
            )
            // Convert [[lng, lat], ...] → [CLLocationCoordinate2D].
            let coords = resp.coordinates.compactMap { pair -> CLLocationCoordinate2D? in
                guard pair.count == 2 else { return nil }
                return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
            }
            let route = BikeRoute(
                coordinates: coords,
                distanceMeters: resp.distance_m,
                durationSeconds: resp.duration_s,
                profile: resp.profile
            )
            self.currentRoute = route
            return route
        } catch {
            print("fetchBikeRoute error: \(error)")
            self.routeError = L("Couldn't calculate the route. Try again.", "No se pudo calcular la ruta. Inténtalo de nuevo.")
            return nil
        }
    }

    @MainActor
    func clearBikeRoute() {
        currentRoute = nil
        routeError = nil
    }

    // MARK: - Favorites (sql/21_poi_favorites.sql)

    /// Ids of the places the signed-in person marked as favorite.
    @Published var favoriteIds: Set<String> = []
    /// Map filter: show only favorite places.
    @Published var onlyFavorites = false

    // MARK: - Problemas na ciclovia (sql/22_community_features.sql, RoadIssues.swift)

    /// Active road problems (buraco, obra…) shown as small markers on the map.
    @Published var roadIssues: [RoadIssue] = []
    /// Road problem whose sheet is open (tap on a marker).
    @Published var selectedRoadIssue: RoadIssue?
    /// True while the "Avisar problema na ciclovia" pick-on-map flow is running.
    @Published var pendingRoadIssue = false


    // MARK: - Layer visibility

    /// Place tapped on the crash map (RiskMaps.swift).
    @Published var riskSpot: RiskSpot?
    /// Turns a layer on or off. Only one risk map at a time.
    func setLayer(_ key: String, _ on: Bool) {
        let risks = RiskKind.shown.map(\.layerKey) + [theftRiskLayerKey]
        if on, risks.contains(key) { risks.forEach { layerVisibility[$0] = $0 == key } } else { layerVisibility[key] = on }
    }

    @Published var layerVisibility: [String: Bool] = {
        var v: [String: Bool] = [:]
        let defaultOnInfra: Set<InfraType> = Set(InfraType.allCases).subtracting([.signed_route, .mountain_bike_trail])
        InfraType.allCases.forEach { v[$0.rawValue] = defaultOnInfra.contains($0) }
        // All point layers start on. The map only draws the points around the
        // area on screen (BikeMapView.syncPOIs), so this stays light.
        // Accident layers start off (too much on the map at once).
        let defaultOnPOI = Set(POIType.allCases).subtracting([.acidente_ferido, .acidente_morte])
        POIType.allCases.forEach { v[$0.rawValue] = defaultOnPOI.contains($0) }
        return v
    }()

    /// Adding places and reports: only from in or near DC. Shows why when it isn't.
    func canContributeHere() -> Bool {
        guard let here = LastKnownLocation.coordinate, DCBounds.kmOutsideCity(here) <= DCBounds.maxRouteKmOutside else {
            showToast(DCBounds.contributeTooFarMessage)
            return false
        }
        return true
    }

    // MARK: - UI state

    /// True quando o usuário escolheu "Continuar como visitante" na tela de
    /// boas-vindas. Necessário pela diretriz Apple 5.1.1(v) — funcionalidades
    /// que não dependem de conta (só ver o mapa) precisam estar acessíveis
    /// sem login. Limpado automaticamente quando o login/cadastro dá certo.
    @Published var guestAccess       = false
    /// Bottom tab (MainTabView) and the full-screen ride recorder.
    /// Theft risk of a place or ZIP code (TheftRisk.swift).
    @Published var theftSpot: TheftSpot?
    @Published var selectedTab: MainTab = .map
    @Published var showRideRecorder  = false
    /// Set by a group-ride notification: Amigos opens Grupos de pedal.
    @Published var showGroupRides    = false
    /// Contagem de POIs aguardando moderação. Alimenta o badge vermelho
    /// no avatar e a linha "Painel do Administrador" do Meu Perfil.
    @Published var pendingPOICount: Int = 0
    @Published var showSidebar       = false
    @Published var showLegend        = false
    @Published var showRanking       = false
    @Published var showAuth          = false
    @Published var showAddPoint      = false
    @Published var showReportFurto   = false
    @Published var selectedPOI: POI?
    @Published var mapPickingMode: MapPickingMode?
    @Published var pendingAddCoordinate: CLLocationCoordinate2D?
    @Published var pendingPOIType: POIType?
    @Published var shouldCenterOnUser    = false
    /// When set, BikeMapView pans + zooms to this coordinate then clears it.
    @Published var centerOnCoordinate: CLLocationCoordinate2D? = nil
    @Published var notificationTargetPOI: POI? = nil

    /// Unread community-alert notifications for the current user. Surfaced
    /// as a small banner in the map UI; the user taps one to open its POI.
    struct UnreadAlert: Identifiable {
        let id: UUID            // notifications row id
        let poiId: String
        let title: String
        let body: String
        let lat: Double?
        let lng: Double?
    }
    @Published var unreadAlerts: [UnreadAlert] = []

    /// All recent notifications for the signed-in user (approved POIs, furto
    /// alerts, etc.). Surfaced in the profile screen.
    struct NotificationEntry: Identifiable, Decodable {
        let id: UUID
        let type: String
        let poi_id: String?
        let title: String
        let body: String?
        let lat: Double?
        let lng: Double?
        var read_at: Date?
        let created_at: Date
        var ref_id: String? = nil
    }
    @Published var notifications: [NotificationEntry] = []

    /// Number shown on the profile photo and on the Perfil tab.
    var unreadNotifications: Int { notifications.filter { $0.read_at == nil }.count }
    /// Unread when the list was last opened: they keep the blue dot.
    @Published var justReadNotifications: Set<UUID> = []
    /// The saved session is still being checked: keeps the splash on screen so
    /// a signed-in user never sees the login page flash by.
    @Published var restoringSession = true
    /// Meu Perfil: false = Perfil, true = Notificações.
    @Published var profileShowsNotifications = false
    /// Friend requests waiting for my answer (Amigos tab).
    @Published var pendingFriends: [FriendRow] = []
    /// Set by a friend notification: Amigos opens the Amigos segment.
    @Published var showFriendsList = false

    /// The person opened the notifications list: clears the number.
    @MainActor
    func markNotificationsRead() async {
        guard let userId = currentUserId else { return }
        let unread = notifications.filter { $0.read_at == nil }.map(\.id)
        guard !unread.isEmpty else { return }
        justReadNotifications = Set(unread)
        for i in notifications.indices where notifications[i].read_at == nil {
            notifications[i].read_at = Date()
        }
        _ = try? await supabase
            .from("notifications")
            .update(["read_at": ISO8601DateFormatter().string(from: Date())])
            .eq("user_id", value: userId)
            .is("read_at", value: nil)
            .execute()
    }

    /// Reloads the notifications and the friend requests.
    func refreshSocial() async {
        guard currentUserId != nil else { return }
        await fetchNotifications()
        if let rows = try? await FriendAPI.friends() {
            await MainActor.run { self.pendingFriends = rows.filter { $0.relation == "received" } }
        }
    }

    /// Community activity feed shown on the Notifications tab of Meu Perfil.
    /// = 5 most recent approved POIs (non-furto) + every furto from the
    /// past 30 days. Populated by `fetchRecentActivity()`.
    struct ActivityEntry: Identifiable {
        let id: String
        let kind: Kind
        let typeRaw: String
        let title: String
        let authorUsername: String?
        let lat: Double?
        let lng: Double?
        let when: Date
        let poi: POI?
        enum Kind { case approved, furtoAlert }
    }
    @Published var recentActivity: [ActivityEntry] = []
    @Published var zoomDelta: Double     = 0   // +1 = zoom in, -1 = zoom out

    // MARK: - Toast

    @Published var toastMessage: String?
    private var toastTimer: Timer?

    // MARK: - Realtime

    private var realtimeTask: Task<Void, Never>?

    // MARK: - Init

    init() {
        Task { await restoreSession() }
        // No live "bike desaparecida" toast any more (like SJC): theft reports
        // are simple reports reviewed by an admin.
    }

    deinit { realtimeTask?.cancel() }

    private func startFurtoListener() {
        // Fires the in-app toast only when an admin approves a community alert
        // (UPDATE pending → approved). The original INSERT-based listener fired
        // on submission, before admin review — wrong for the approval flow.
        realtimeTask = Task {
            let channel = supabase.channel("furto-alerts")
            // Shared database: only listen to SP's points.
            let changes = channel.postgresChange(AnyAction.self, schema: "public", table: "pois",
                                                 filter: .eq("city", value: appCity))
            await channel.subscribe()
            for await change in changes {
                guard case .update(let action) = change else { continue }
                let new = action.record
                guard let type      = new["type"]?.stringValue, type == "furto",
                      let newStatus = new["status"]?.stringValue, newStatus == "approved",
                      let authorId  = new["author_id"]?.stringValue else { continue }
                // Guard against double-fires when an already-approved row is updated
                // for unrelated reasons (e.g. admin edits the title later).
                if let oldStatus = action.oldRecord["status"]?.stringValue,
                   oldStatus == "approved" { continue }
                await MainActor.run {
                    if authorId != self.currentUserId?.uuidString {
                        self.showToast(L("🔓 New missing bike reported in the area.", "🔓 Nueva bici desaparecida reportada en la zona."))
                        // Audio cue matching the APNs lockscreen banner sound
                        // (crow_caw.caf). APNs already plays the sound on
                        // banners; this covers the foreground case where iOS
                        // suppresses banner audio if the app is active.
                        LaunchSound.playAlert()
                    }
                }
            }
        }
    }

    // MARK: - Session restore

    func restoreSession() async {
        do {
            let session = try await supabase.auth.session
            await MainActor.run {
                self.currentUserId = session.user.id
            }
            await fetchProfile(userId: session.user.id)
            await MainActor.run { self.requestPushPermission() }
            await openLatestUnreadFurtoIfAny()
        } catch {
            // No active session — show welcome screen
        }
        await MainActor.run { self.restoringSession = false }
        // Always load POIs — the table is publicly readable
        await fetchPOIs()
        // If this user is an admin, prime the pending-count badge.
        await refreshPendingCount()
    }

    // MARK: - Auth

    func register(email: String, password: String, username: String, avatar: String) async throws {
        // Call edge function so we can validate username uniqueness server-side
        struct RegisterBody: Encodable {
            let email, password, username, avatar: String
        }
        struct RegisterResponse: Decodable {
            let error: String?
        }

        let url = URL(string: "https://dcxnctllnmhxferekyfg.supabase.co/functions/v1/register-user")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(RegisterBody(email: email, password: password,
                                                             username: username, avatar: avatar))
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let httpResp = resp as? HTTPURLResponse, httpResp.statusCode != 201 {
            let body = try JSONDecoder().decode(RegisterResponse.self, from: data)
            throw AppError.message(body.error ?? L("Error creating account.", "Error al crear la cuenta."))
        }

        // Now sign in
        try await signIn(email: email, password: password)
        await MainActor.run { showToast(L("🎉 Account created! Welcome, \(username)!", "🎉 ¡Cuenta creada! ¡Bienvenido(a), \(username)!")) }
    }

    func signIn(email: String, password: String) async throws {
        let session = try await supabase.auth.signIn(email: email, password: password)
        await MainActor.run {
            self.currentUserId = session.user.id
            self.guestAccess = false
        }
        await fetchProfile(userId: session.user.id)
        await fetchPOIs()
        await MainActor.run { self.requestPushPermission() }
        await openLatestUnreadFurtoIfAny()
    }

    /// Uploads JPEG bytes to `profile-photos/<user_id>/<timestamp>.jpg`,
    /// updates the `avatar_url` column, and returns the public URL. Returns
    /// nil on any error.
    func uploadAvatarPhoto(_ data: Data) async -> String? {
        guard let userId = currentUserId else { return nil }
        // Lowercase: the storage rule compares the folder with auth.uid(), which is lowercase.
        let fileName = "\(userId.uuidString.lowercased())/\(Int(Date().timeIntervalSince1970)).jpg"
        do {
            _ = try await supabase.storage
                .from("profile-photos")
                .upload(fileName,
                        data: data,
                        options: FileOptions(cacheControl: "3600",
                                             contentType: "image/jpeg",
                                             upsert: true))
            let url = try supabase.storage
                .from("profile-photos")
                .getPublicURL(path: fileName)
            // Persist on the row and locally.
            try await supabase.from("profiles")
                .update(["avatar_url": url.absoluteString])
                .eq("id", value: userId)
                .execute()
            let oldUrl = currentProfile?.avatarUrl
            await MainActor.run { self.currentProfile?.avatarUrl = url.absoluteString }
            // Delete the photo this one replaces so old pictures don't pile up.
            if let oldUrl, let range = oldUrl.range(of: "/profile-photos/") {
                let oldKey = String(oldUrl[range.upperBound...]).components(separatedBy: "?")[0]
                if oldKey != fileName {
                    _ = try? await supabase.storage.from("profile-photos").remove(paths: [oldKey])
                }
            }
            return url.absoluteString
        } catch {
            print("uploadAvatarPhoto error: \(error)")
            return nil
        }
    }

    /// Clears the uploaded photo (sets DB column to null and best-effort
    /// deletes the storage object). Asset avatar becomes visible again.
    func clearAvatarPhoto() async {
        guard let userId = currentUserId else { return }
        let oldUrl = currentProfile?.avatarUrl
        do {
            // Sends {"avatar_url": null}. (A plain struct with a nil field would
            // send {} and leave the old photo in place.)
            struct Patch: Encodable {
                enum CodingKeys: String, CodingKey { case avatar_url }
                func encode(to encoder: Encoder) throws {
                    var c = encoder.container(keyedBy: CodingKeys.self)
                    try c.encodeNil(forKey: .avatar_url)
                }
            }
            try await supabase.from("profiles")
                .update(Patch())
                .eq("id", value: userId)
                .execute()
            await MainActor.run { self.currentProfile?.avatarUrl = nil }
        } catch {
            print("clearAvatarPhoto: DB update failed: \(error)")
            return
        }
        // Best-effort delete of the storage object so we don't accumulate
        // orphaned files. A failed delete doesn't roll back the column.
        if let oldUrl,
           let range = oldUrl.range(of: "/profile-photos/") {
            let key = String(oldUrl[range.upperBound...])
            do {
                _ = try await supabase.storage.from("profile-photos").remove(paths: [key])
            } catch {
                print("clearAvatarPhoto: storage delete failed (non-fatal): \(error)")
            }
        }
    }

    // MARK: - Google / Apple sign-in (same as SJC)
    //
    // No e-mail or password typed: the account saved on the phone is used.
    // A first-time user gets a profile from the database trigger with a free
    // username and needs_setup = true; ContentView then shows ProfileSetupView
    // (completeSetup) to choose the username and set the city to SP.

    /// Apple: the token comes from SignInWithAppleButton (see WelcomeView).
    func signInWithApple(idToken: String, rawNonce: String) async throws {
        let session = try await supabase.auth.signInWithIdToken(
            credentials: OpenIDConnectCredentials(provider: .apple, idToken: idToken, nonce: rawNonce)
        )
        await afterSignIn(userId: session.user.id)
    }

    /// Google: opens Google's account picker in a secure browser sheet.
    /// Returns false when the user closed it.
    func signInWithGoogle() async throws -> Bool {
        do {
            let session = try await supabase.auth.signInWithOAuth(
                provider: .google,
                redirectTo: oauthRedirectURL
            ) { webSession in
                webSession.prefersEphemeralWebBrowserSession = false
            }
            await afterSignIn(userId: session.user.id)
            return true
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return false
        }
    }

    private func afterSignIn(userId: UUID) async {
        await MainActor.run {
            self.currentUserId = userId
            self.guestAccess = false
        }
        await fetchProfile(userId: userId)
        await fetchPOIs()
        await MainActor.run { self.requestPushPermission() }
        await openLatestUnreadFurtoIfAny()
    }

    /// One-time setup for Google/Apple accounts: saves the username and sets
    /// the account's city to SP.
    func completeSetup(username: String) async throws {
        guard let uid = currentUserId else { return }
        struct Patch: Encodable {
            let username: String
            let city: String
            let needs_setup: Bool
        }
        do {
            try await supabase.from("profiles")
                .update(Patch(username: username, city: appCity, needs_setup: false))
                .eq("id", value: uid)
                .execute()
        } catch let e as PostgrestError where e.code == "23505" {
            throw AppError.message(L("Username already taken.", "Nombre de usuario ya en uso."))
        }
        await MainActor.run {
            self.currentProfile?.username = username
            self.currentProfile?.needsSetup = false
            self.currentUserName = username
            showToast(L("🎉 Welcome, \(username)!", "🎉 ¡Bienvenido(a), \(username)!"))
        }
    }

    func logout() {
        // Cancel the background poll so a signed-out device doesn't keep
        // hitting Supabase for the previous user.
        BackgroundPoll.cancel()
        Task {
            try? await supabase.auth.signOut()
            await MainActor.run {
                self.currentUserName = nil
                self.currentUserId = nil
                self.currentProfile = nil
                self.guestAccess = false
                self.pois          = []
                self.bikes         = []
                self.userPOIs      = []
                self.selectedBikeId = nil
                self.favoriteIds   = []
                self.onlyFavorites = false
                self.notifications = []
                self.justReadNotifications = []
                self.pendingFriends = []
                showToast(L("You signed out. 👋", "Cerraste sesión. 👋"))
            }
        }
    }

    /// Permanently deletes the current user's account.
    ///
    /// Calls the `delete-account` Supabase Edge Function, which uses the
    /// service role to: remove bikes + bike photos, delete push tokens,
    /// anonymize POI contributions, delete the profile row, and finally
    /// delete the auth user. On success the caller is signed out and all
    /// local state is cleared.
    ///
    /// Required for App Store Guideline 5.1.1(v) — apps with account
    /// creation must offer in-app account deletion.
    func deleteAccount() async throws {
        guard currentUserId != nil else {
            throw AppError.message(L("You're not signed in.", "No has iniciado sesión."))
        }
        // The Supabase Swift SDK automatically attaches the current
        // session's JWT in the Authorization header, which the edge
        // function uses to identify the caller.
        try await supabase.functions.invoke(
            "delete-account",
            options: .init()
        )

        // Sign out locally (server already deleted the user)
        try? await supabase.auth.signOut()
        await MainActor.run {
            self.currentUserName = nil
            self.currentUserId = nil
            self.currentProfile = nil
            self.guestAccess = false
            self.pois          = []
            self.bikes         = []
            self.userPOIs      = []
            self.selectedBikeId = nil
            showToast(L("Account deleted. We'll miss you. 🚴", "Cuenta eliminada. Te vamos a extrañar. 🚴"))
        }
    }

    // MARK: - Profile

    func fetchProfile(userId: UUID) async {
        do {
            let rows: [ProfileRow] = try await supabase
                .from("profiles")
                .select()
                .eq("id", value: userId)
                .limit(1)
                .execute()
                .value

            guard let profile = rows.first else {
                // No profile row for this auth user — admin must have deleted
                // them. Force logout so they go back to the welcome screen
                // (and can't access blocked-but-cached state).
                print("fetchProfile: profile row missing — forcing logout")
                await MainActor.run {
                    showToast(L("Your account was removed by an admin.", "Tu cuenta fue eliminada por el administrador."))
                    logout()
                }
                return
            }
            if profile.isBlocked {
                // Admin blocked this user. Force logout so they can't keep
                // adding pois (the RLS policy would reject anyway, but the
                // UI shouldn't pretend everything is fine).
                print("fetchProfile: profile is_blocked = true — forcing logout")
                await MainActor.run {
                    var msg = L("Your account was suspended for violating community rules.", "Tu cuenta fue suspendida por violar las reglas de la comunidad.")
                    if let r = profile.blockedReason, !r.isEmpty { msg += L("\n\nReason: \(r)", "\n\nMotivo: \(r)") }
                    suspendedMessage = msg
                    logout()
                }
                return
            }
            await MainActor.run {
                self.currentProfile = profile
                self.currentUserName = profile.username
            }
            await loadFavorites()
        } catch {
            print("fetchProfile error: \(error)")
        }
    }

    var currentUser: ProfileRow? { currentProfile }

    func updateProfile(username: String, avatar: String) async throws {
        guard let userId = currentUserId else { return }
        try await supabase
            .from("profiles")
            .update(["username": username, "avatar": avatar])
            .eq("id", value: userId)
            .execute()
        await MainActor.run {
            self.currentProfile?.username = username
            self.currentProfile?.avatar   = avatar
            self.currentUserName          = username
        }
    }

    func resetPassword(email: String) async throws {
        // Depende do "Site URL" configurado no painel do Supabase
        // (Authentication → URL Configuration). Apple-style flow: o usuário
        // clica no link do e-mail, Supabase mostra um formulário pra digitar
        // a nova senha, depois redireciona pro Site URL.
        try await supabase.auth.resetPasswordForEmail(email)
    }

    func changePassword(newPassword: String) async throws {
        try await supabase.auth.update(user: UserAttributes(password: newPassword))
    }

    // MARK: - POIs

    func fetchPOIs() async {
        // 1. Show cached data instantly if available (snappy cold-launch).
        //    Then *always* fetch fresh in step 2 so points added by other
        //    clients (Android, other iPhones) show up without waiting for
        //    the 24h TTL to roll over. Cache TTL is now just a hint for
        //    "how stale data could be if the network is down".
        if let cached = loadCache("pois_cache.json", POIRow.self) {
            await MainActor.run { self.pois = cached.rows.map(\.asPOI) }
            let age = Date().timeIntervalSince(cached.timestamp)
            print("fetchPOIs cache hit (\(cached.rows.count) rows, age \(Int(age))s) — revalidating")
        }

        // 2. Always paginate from Supabase to pick up new community points.
        let pageSize = 1000
        var all: [POIRow] = []
        var offset = 0
        do {
            while true {
                let page: [POIRow] = try await supabase
                    .from("pois")
                    .select()
                    .eq("status", value: "approved")
                    .order("id", ascending: true)
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                if page.isEmpty { break }
                all.append(contentsOf: page)
                if page.count < pageSize { break }
                offset += pageSize
            }
            await MainActor.run { self.pois = all.map(\.asPOI) }
            saveCache("pois_cache.json", all)
            print("fetchPOIs refreshed \(all.count) rows from network")
        } catch {
            print("fetchPOIs error: \(error)")
            // Cache (if any) was already shown in step 1; nothing else to do.
        }
        // Road problems load together with the points.
        await fetchRoadIssues()
    }

    func addPOI(type: POIType, coordinate: CLLocationCoordinate2D,
                title: String, description: String,
                incidentAt: Date? = nil, photo: Data? = nil) {
        guard let userId = currentUserId,
              let userName = currentUserName else { return }

        let id = "u_\(Int(Date().timeIntervalSince1970))"
        let newPOI = POI(id: id, type: type.rawValue,
                         lat: coordinate.latitude, lng: coordinate.longitude,
                         title: title, description: description, author: userName,
                         createdAt: Date())

        Task {
            do {
                struct InsertRow: Encodable {
                    let id, type, title, description, status: String
                    let lat, lng: Double
                    let authorUsername: String
                    let authorId: UUID
                    let incidentAt: String?
                    enum CodingKeys: String, CodingKey {
                        case id, type, title, description, status, lat, lng
                        case authorUsername = "author_username"
                        case authorId = "author_id"
                        case incidentAt = "incident_at"
                    }
                }
                // Points go live right away (like SJC). Stolen-bike reports
                // still wait for an admin.
                let status = type == .furto ? "pending" : "approved"
                let incidentAtISO = incidentAt.map { ISO8601DateFormatter().string(from: $0) }
                try await supabase.from("pois").insert(
                    InsertRow(id: id, type: type.rawValue, title: title,
                              description: description, status: status,
                              lat: coordinate.latitude, lng: coordinate.longitude,
                              authorUsername: userName, authorId: userId,
                              incidentAt: incidentAtISO)
                ).execute()

                // The photo goes into poi_photos once the point exists.
                var photoFailed = false
                if let photo, type.allowsPhotos {
                    do { _ = try await addPOIPhoto(poiId: id, data: photo) }
                    catch { photoFailed = true; print("addPOI photo: \(error)") }
                }
                let photoLost = photoFailed

                await fetchPOIs()
                await MainActor.run {
                    showToast(photoLost
                              ? L("⚠️ Submitted, but the photo wasn't. Check your connection.", "⚠️ Enviado, pero la foto no. Revisa tu conexión.")
                              : type == .furto
                              ? L("✅ Report sent. It will show on the map once an admin approves it.", "✅ Reporte enviado. Aparecerá en el mapa cuando un admin lo apruebe.")
                              : L("✅ Place published on the map! Thanks for contributing.", "✅ ¡Lugar publicado en el mapa! Gracias por contribuir."))
                }

                // Notify admin immediately if this is a furto report
                if type == .furto {
                    try? await supabase.functions.invoke(
                        "notify-admin-furto",
                        options: .init(body: [
                            "poi_id":          id,
                            "title":           title,
                            "description":     description,
                            "lat":             String(coordinate.latitude),
                            "lng":             String(coordinate.longitude),
                            "author":          userName
                        ])
                    )
                }
            } catch {
                await MainActor.run {
                    showToast(L("❌ Error saving the point. Try again.", "❌ Error al guardar el punto. Inténtalo de nuevo."))
                }
            }
        }
    }

    // MARK: - User POIs

    func fetchUserPOIs() async {
        guard let userId = currentUserId else { return }
        do {
            let rows: [POIRow] = try await supabase
                .from("pois")
                .select()
                .eq("author_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            await MainActor.run { self.userPOIs = rows.map(\.asPOI) }
        } catch {
            print("fetchUserPOIs error: \(error)")
        }
    }

    // MARK: - Bikes

    func fetchBikes() async {
        guard let userId = currentUserId else { return }
        do {
            let rows: [BikeRow] = try await supabase
                .from("bikes")
                .select()
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .execute()
                .value
            await MainActor.run { self.bikes = rows }
        } catch {
            print("fetchBikes error: \(error)")
        }
    }

    func addBike(nickname: String, brand: String, color: String, aro: String,
                 serialNumber: String, details: String, imageData: Data?) async throws {
        guard let userId = currentUserId else { return }

        var imageUrl: String? = nil
        if let imageData { imageUrl = await uploadBikePhoto(imageData) }

        struct InsertBike: Encodable {
            let user_id: UUID
            let nickname, brand, color, aro, serial_number, details: String
            let image_url: String?
        }
        let inserted: BikeRow = try await supabase
            .from("bikes")
            .insert(InsertBike(user_id: userId, nickname: nickname, brand: brand,
                               color: color, aro: aro, serial_number: serialNumber,
                               details: details, image_url: imageUrl))
            .select()
            .single()
            .execute()
            .value
        await MainActor.run { self.bikes.insert(inserted, at: 0) }
    }

    func updateBike(_ bike: BikeRow, imageData: Data?) async throws {
        var imageUrl = bike.imageUrl
        if let imageData { imageUrl = await uploadBikePhoto(imageData) }

        struct UpdateBike: Encodable {
            let nickname, brand, color, aro, serial_number, details: String
            let image_url: String?
        }
        let updated: BikeRow = try await supabase
            .from("bikes")
            .update(UpdateBike(nickname: bike.nickname, brand: bike.brand,
                               color: bike.color, aro: bike.aro,
                               serial_number: bike.serialNumber,
                               details: bike.details, image_url: imageUrl))
            .eq("id", value: bike.id)
            .select()
            .single()
            .execute()
            .value
        await MainActor.run {
            if let idx = self.bikes.firstIndex(where: { $0.id == bike.id }) {
                self.bikes[idx] = updated
            }
        }
    }

    func deleteBike(_ bike: BikeRow) async throws {
        try await supabase.from("bikes").delete().eq("id", value: bike.id).execute()
        await MainActor.run { self.bikes.removeAll { $0.id == bike.id } }
    }

    private func uploadBikePhoto(_ data: Data) async -> String? {
        let fileName = "bike_\(Int(Date().timeIntervalSince1970)).jpg"
        do {
            try await supabase.storage
                .from("bike-photos")
                .upload(fileName, data: data, options: .init(contentType: "image/jpeg", upsert: false))
            let url = try supabase.storage.from("bike-photos").getPublicURL(path: fileName)
            return url.absoluteString
        } catch {
            print("uploadBikePhoto error: \(error)")
            return nil
        }
    }

    // MARK: - Photo Upload

    func uploadFurtoPhoto(_ data: Data) async -> String? {
        let fileName = "alert_\(Int(Date().timeIntervalSince1970)).jpg"
        do {
            try await supabase.storage
                .from("community-alert-photos")
                .upload(fileName, data: data, options: .init(contentType: "image/jpeg", upsert: false))
            let url = try supabase.storage
                .from("community-alert-photos")
                .getPublicURL(path: fileName)
            return url.absoluteString
        } catch {
            print("uploadFurtoPhoto error: \(error)")
            return nil
        }
    }

    // MARK: - Infrastructure Features

    func fetchInfraFeatures() async {
        // Helper: rebuild domain features from cached/fetched rows.
        func toFeatures(_ rows: [CachedInfraRow]) -> [BikeInfraFeature] {
            rows.compactMap { row -> BikeInfraFeature? in
                guard let infraType = InfraType(rawValue: row.type) else { return nil }
                let coords = row.coordinates.map {
                    CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0])
                }
                return BikeInfraFeature(
                    name: row.name, type: infraType,
                    coordinates: coords,
                    extensionKm: row.extensionKm,
                    reason: row.reason,
                    status: row.status,
                    forecast: row.forecast
                )
            }
        }

        // 1. Cache fast path.
        if let cached = loadCache("infra_cache.json", CachedInfraRow.self) {
            let features = toFeatures(cached.rows)
            await MainActor.run { self.infraFeatures = features }
            let age = Date().timeIntervalSince(cached.timestamp)
            print("fetchInfraFeatures cache hit (\(features.count) features, age \(Int(age))s)")
            // Show the cache right away, but always refresh once per launch so
            // new layers (e.g. Via Proibida) appear without waiting 24 h.
            if age < 60 { return }
        }

        do {
            // Paginate — RMSP has ~9k features, well over Supabase's 1000-row cap.
            let pageSize = 1000
            var rows: [CachedInfraRow] = []
            var offset = 0
            while true {
                let page: [CachedInfraRow] = try await supabase
                    .from("infra_features")
                    .select()
                    .order("id", ascending: true)
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                if page.isEmpty { break }
                rows.append(contentsOf: page)
                if page.count < pageSize { break }
                offset += pageSize
            }

            let features = toFeatures(rows)
            await MainActor.run { self.infraFeatures = features }
            saveCache("infra_cache.json", rows)
            print("fetchInfraFeatures refreshed \(features.count) features from network")
        } catch {
            print("fetchInfraFeatures error: \(error)")
            // Cache (if any) was already shown in step 1; nothing else to do.
        }
    }

    // MARK: - Admin

    var isAdmin: Bool { currentProfile?.isAdmin == true }
    /// The admin, who chooses the moderators.
    var isOwner: Bool { isAdmin && currentProfile?.isOwner == true }

    func fetchPendingPOIs() async -> [POI] {
        do {
            let rows: [POIRow] = try await supabase
                .from("pois")
                .select()
                .eq("status", value: "pending")
                .order("created_at", ascending: false)
                .execute()
                .value
            await MainActor.run { self.pendingPOICount = rows.count }
            return rows.map { $0.asPOI }
        } catch {
            print("fetchPendingPOIs error: \(error)")
            return []
        }
    }

    /// Atualiza apenas a contagem (mais barato que buscar todos os POIs).
    /// Chamado no foreground do app + após cada aprovação/rejeição pra
    /// manter o badge vermelho do avatar atualizado.
    func refreshPendingCount() async {
        // If the profile hasn't loaded yet, wait for it (max ~3 s) so we
        // don't early-out as "not admin" when actually the user IS admin —
        // that was the bug that left the red badge empty.
        if currentProfile == nil {
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 100_000_000) // 100 ms
                if currentProfile != nil { break }
            }
        }
        guard isAdmin else {
            await MainActor.run { pendingPOICount = 0 }
            return
        }
        do {
            let rows: [POIRow] = try await supabase
                .from("pois")
                .select("id")
                .eq("status", value: "pending")
                .execute()
                .value
            await MainActor.run { pendingPOICount = rows.count }
        } catch {
            // mantém contagem atual em erros transientes
        }
    }

    func approvePOI(_ poi: POI) async throws {
        try await supabase
            .from("pois")
            .update(["status": "approved"])
            .eq("id", value: poi.id)
            .execute()

        // The server-side trigger `assign_code_on_approve` assigns a fresh
        // PA0001/RP0042/etc. code and prepends it to the title. Re-fetch the
        // row so the local copy uses the new title instead of the old one.
        var finalPOI = poi
        var authorIdStr: String? = nil
        if let rows: [POIRow] = try? await supabase
            .from("pois").select().eq("id", value: poi.id).limit(1)
            .execute().value,
           let row = rows.first {
            finalPOI = row.asPOI
            authorIdStr = row.authorId?.uuidString
        }

        await MainActor.run {
            if let idx = self.pois.firstIndex(where: { $0.id == finalPOI.id }) {
                self.pois[idx] = finalPOI
            } else {
                self.pois.append(finalPOI)
                print("approvePOI: appended \(finalPOI.id) of type '\(finalPOI.type)' as \(finalPOI.title)")
            }
            self.layerVisibility[finalPOI.type] = true
            self.centerOnCoordinate = finalPOI.coordinate
            pendingPOICount = max(0, pendingPOICount - 1)
            showToast(L("✅ Point approved and published on the map.", "✅ Punto aprobado y publicado en el mapa."))
        }
        // Refresh cache in the background, but make sure the just-approved POI
        // survives the refresh even if Postgres read-after-write isn't perfectly
        // consistent yet.
        let approvedId = poi.id
        Task { [weak self] in
            await self?.fetchPOIsForcingRefresh(ensuringIncludes: poi, idForCheck: approvedId)
        }

        // notify-poi-approved fires AFTER the local state is updated so the
        // payload carries the final code-prefixed title (e.g. FU0042 - …),
        // which the user sees on the lock screen and in the POI detail sheet
        // after tapping the push.
        var body: [String: String] = [
            "poi_id":      finalPOI.id,
            "poi_type":    finalPOI.type,
            "title":       finalPOI.title,
            "description": finalPOI.description,
            "lat":         String(finalPOI.lat),
            "lng":         String(finalPOI.lng),
        ]
        if let aid = authorIdStr { body["author_id"] = aid }
        try? await supabase.functions.invoke(
            "notify-poi-approved", options: .init(body: body)
        )
    }

    func rejectPOI(_ poi: POI) async throws {
        print("rejectPOI: DELETE \(poi.id)")
        let resp = try await supabase
            .from("pois")
            .delete()
            .eq("id", value: poi.id)
            .execute()
        print("rejectPOI: DELETE response status \(resp.response.statusCode)")
        await MainActor.run {
            self.pois.removeAll { $0.id == poi.id }
            self.userPOIs.removeAll { $0.id == poi.id }
            pendingPOICount = max(0, pendingPOICount - 1)
            showToast(L("🗑️ Point rejected.", "🗑️ Punto rechazado."))
        }
        await fetchPOIsForcingRefresh()
        print("rejectPOI: done for \(poi.id)")
    }

    /// Forces a fresh fetch from Supabase even if the disk cache is still
    /// within its TTL. Used after admin actions that mutate the public POI set.
    /// If `ensuringIncludes` is provided, the POI is re-injected into the
    /// in-memory array if the server fetch happens to miss it (read-after-write
    /// lag, etc.) so the map stays consistent with what the admin just did.
    private func fetchPOIsForcingRefresh(ensuringIncludes ensure: POI? = nil,
                                         idForCheck ensureId: String? = nil) async {
        let pageSize = 1000
        var all: [POIRow] = []
        var offset = 0
        do {
            while true {
                let page: [POIRow] = try await supabase
                    .from("pois")
                    .select()
                    .eq("status", value: "approved")
                    .order("id", ascending: true)
                    .range(from: offset, to: offset + pageSize - 1)
                    .execute()
                    .value
                if page.isEmpty { break }
                all.append(contentsOf: page)
                if page.count < pageSize { break }
                offset += pageSize
            }
            var finalPOIs = all.map(\.asPOI)
            if let ensure, let id = ensureId,
               !finalPOIs.contains(where: { $0.id == id }) {
                finalPOIs.append(ensure)
                print("fetchPOIsForcingRefresh: server missed \(id); re-injected locally")
            }
            await MainActor.run { self.pois = finalPOIs }
            saveCache("pois_cache.json", all)
            print("fetchPOIsForcingRefresh: \(finalPOIs.count) POIs in array")
        } catch {
            print("fetchPOIsForcingRefresh error: \(error)")
        }
    }

    /// Permite que o admin edite título, descrição e localização de qualquer POI.
    /// Passe `lat`/`lng` pra também relocar; omita pra manter a posição atual.
    func updatePOIContent(_ poi: POI,
                          title: String,
                          description: String,
                          lat: Double? = nil,
                          lng: Double? = nil) async throws {
        guard isAdmin else { return }
        struct Patch: Encodable {
            let title: String
            let description: String
            let lat: Double?
            let lng: Double?
        }
        try await supabase
            .from("pois")
            .update(Patch(title: title, description: description, lat: lat, lng: lng))
            .eq("id", value: poi.id)
            .execute()

        let newLat = lat ?? poi.lat
        let newLng = lng ?? poi.lng

        await MainActor.run {
            if let idx = pois.firstIndex(where: { $0.id == poi.id }) {
                pois[idx] = POI(
                    id: poi.id, type: poi.type,
                    lat: newLat, lng: newLng,
                    title: title, description: description,
                    author: poi.author, createdAt: poi.createdAt
                )
            }
            if selectedPOI?.id == poi.id {
                selectedPOI = POI(
                    id: poi.id, type: poi.type,
                    lat: newLat, lng: newLng,
                    title: title, description: description,
                    author: poi.author, createdAt: poi.createdAt
                )
            }
            showToast(L("✏️ Point updated.", "✏️ Punto actualizado."))
        }
    }

    /// Admin deleta qualquer ponto do mapa (incluindo aprovados).
    func adminDeletePOI(_ poi: POI) async throws {
        guard isAdmin else { return }
        try await supabase.from("pois").delete().eq("id", value: poi.id).execute()
        await MainActor.run {
            pois.removeAll { $0.id == poi.id }
            userPOIs.removeAll { $0.id == poi.id }
            if selectedPOI?.id == poi.id { selectedPOI = nil }
            showToast(L("🗑️ Point deleted from the map.", "🗑️ Punto eliminado del mapa."))
        }
        // Persist the new state so other devices / next cold launch don't
        // resurrect the deleted pin from the disk cache.
        await fetchPOIsForcingRefresh()
    }

    // MARK: - Unread furto notifications

    /// If the current user has any unread `furto_alert` notification, open the
    /// most recent one in the POI detail sheet and mark it as read so it won't
    /// surface again. Called on app launch/foreground so users who open the
    /// app from the home screen (not via the push tap) still land on the new
    /// stolen-bike point.
    /// Fetches all unread community-alert notifications for the current user
    /// and surfaces them via `unreadAlerts`. Does NOT auto-open the detail
    /// sheet — the user must tap the banner to navigate to a specific alert.
    func openLatestUnreadFurtoIfAny() async {
        guard let userId = currentUserId else { return }
        struct NotifRow: Decodable {
            let id: UUID
            let poi_id: String?
            let title: String?
            let body: String?
            let lat: Double?
            let lng: Double?
        }
        do {
            let rows: [NotifRow] = try await supabase
                .from("notifications")
                .select("id,poi_id,title,body,lat,lng")
                .eq("user_id", value: userId)
                .eq("type", value: "furto_alert")
                .is("read_at", value: nil)
                .order("created_at", ascending: false)
                .limit(20)
                .execute()
                .value
            let alerts: [UnreadAlert] = rows.compactMap { n in
                guard let pid = n.poi_id else { return nil }
                return UnreadAlert(
                    id: n.id, poiId: pid,
                    title: n.title ?? L("Missing bike", "Bici desaparecida"),
                    body: n.body ?? "",
                    lat: n.lat, lng: n.lng
                )
            }
            await MainActor.run {
                self.unreadAlerts = alerts
                // Keep the furto layer visible so the pins show on the map.
                if !alerts.isEmpty {
                    self.layerVisibility[POIType.furto.rawValue] = true
                }
            }
        } catch {
            print("openLatestUnreadFurtoIfAny error: \(error)")
        }
    }

    /// Community activity feed: 5 most recent approved POIs (excluding
    /// furto) plus every furto alert from the past `furtoWindowDays`.
    /// Shown on the Notifications tab of Meu Perfil.
    func fetchRecentActivity(approvedLimit: Int = 5, furtoWindowDays: Int = 30) async {
        do {
            // 5 latest non-furto approvals
            let approved: [POIRow] = try await supabase
                .from("pois")
                .select()
                .eq("status", value: "approved")
                .neq("type", value: "furto")
                .order("created_at", ascending: false)
                .limit(approvedLimit)
                .execute()
                .value

            // All furto alerts in the past N days
            let since = ISO8601DateFormatter().string(
                from: Date().addingTimeInterval(-Double(furtoWindowDays) * 86_400))
            let furtos: [POIRow] = try await supabase
                .from("pois")
                .select()
                .eq("status", value: "approved")
                .eq("type", value: "furto")
                .gte("created_at", value: since)
                .order("created_at", ascending: false)
                .execute()
                .value

            let approvedEntries: [ActivityEntry] = approved.map { row in
                ActivityEntry(
                    id: "approved_\(row.id)",
                    kind: .approved,
                    typeRaw: row.type,
                    title: row.title,
                    authorUsername: row.authorUsername,
                    lat: row.lat, lng: row.lng,
                    when: row.createdAt ?? Date(),
                    poi: row.asPOI
                )
            }
            let furtoEntries: [ActivityEntry] = furtos.map { row in
                ActivityEntry(
                    id: "furto_\(row.id)",
                    kind: .furtoAlert,
                    typeRaw: row.type,
                    title: row.title,
                    authorUsername: row.authorUsername,
                    lat: row.lat, lng: row.lng,
                    when: row.createdAt ?? Date(),
                    poi: row.asPOI
                )
            }
            let merged = (approvedEntries + furtoEntries)
                .sorted { $0.when > $1.when }
            await MainActor.run { self.recentActivity = merged }
        } catch {
            print("fetchRecentActivity error: \(error)")
        }
    }

    /// Loads recent notifications for the profile screen.
    func fetchNotifications() async {
        guard let userId = currentUserId else { return }
        do {
            let rows: [NotificationEntry] = try await supabase
                .from("notifications")
                .select("id,type,poi_id,title,body,lat,lng,read_at,created_at,ref_id")
                .eq("user_id", value: userId)
                .order("created_at", ascending: false)
                .limit(50)
                .execute()
                .value
            await MainActor.run { self.notifications = rows }
        } catch {
            print("fetchNotifications error: \(error)")
        }
    }

    /// Open a notification from the profile list — same effect as tapping the
    /// inline banner: opens the POI detail and marks the notification read.
    func openNotification(_ entry: NotificationEntry) async {
        if entry.type.hasPrefix("friend_") {
            await MainActor.run {
                self.selectedTab = .friends
                self.showFriendsList = true
            }
        }
        if entry.type == "ride_like" {
            await MainActor.run { self.selectedTab = .rides }
        }
        if entry.type.hasPrefix("group_ride_") {
            await MainActor.run {
                self.selectedTab = .friends
                self.showGroupRides = true
            }
        }
        if entry.type == "admin_message" {
            await MainActor.run {
                self.selectedTab = .profile
                self.showTeamMessages = true
            }
        }
        if let pid = entry.poi_id {
            let poi: POI
            if let existing = pois.first(where: { $0.id == pid }) {
                poi = existing
            } else if let lat = entry.lat, let lng = entry.lng {
                poi = POI(id: pid, type: POIType.furto.rawValue,
                          lat: lat, lng: lng,
                          title: entry.title, description: entry.body ?? "",
                          author: "", createdAt: entry.created_at)
            } else {
                return
            }
            await MainActor.run {
                self.selectedPOI = poi
                self.selectedTab = .map
                self.centerOnCoordinate = poi.coordinate
                self.layerVisibility[poi.type] = true
                if !self.pois.contains(where: { $0.id == poi.id }) {
                    self.pois.append(poi)
                }
            }
        }
        if entry.read_at == nil {
            try? await supabase
                .from("notifications")
                .update(["read_at": ISO8601DateFormatter().string(from: Date())])
                .eq("id", value: entry.id)
                .execute()
            await MainActor.run {
                self.unreadAlerts.removeAll { $0.id == entry.id }
            }
            await fetchNotifications()
        }
    }

    /// User tapped an unread-alert banner — open the POI detail sheet for it
    /// and mark the notification as read so it disappears from the banner.
    func openAlert(_ alert: UnreadAlert) async {
        let poi: POI
        if let existing = pois.first(where: { $0.id == alert.poiId }) {
            poi = existing
        } else if let lat = alert.lat, let lng = alert.lng {
            poi = POI(id: alert.poiId, type: POIType.furto.rawValue,
                      lat: lat, lng: lng,
                      title: alert.title, description: alert.body,
                      author: "", createdAt: nil)
        } else {
            return
        }
        await MainActor.run {
            self.selectedPOI = poi
            self.centerOnCoordinate = poi.coordinate
            self.layerVisibility[POIType.furto.rawValue] = true
            if !self.pois.contains(where: { $0.id == poi.id }) {
                self.pois.append(poi)
            }
            // Remove from the unread banner list immediately.
            self.unreadAlerts.removeAll { $0.id == alert.id }
        }
        // Persist the read state server-side.
        try? await supabase
            .from("notifications")
            .update(["read_at": ISO8601DateFormatter().string(from: Date())])
            .eq("id", value: alert.id)
            .execute()
    }

    // MARK: - Push Notifications

    /// APNs hands the device token to the AppDelegate, which may arrive
    /// BEFORE we've signed the user in (RLS on `push_tokens` requires a uid).
    /// We stash the last-seen token here so we can persist it as soon as
    /// auth completes.
    private var pendingPushToken: String?

    func requestPushPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, err in
            print("requestPushPermission: granted=\(granted) err=\(String(describing: err))")
            if granted {
                DispatchQueue.main.async {
                    print("requestPushPermission: calling registerForRemoteNotifications")
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
        }
        // If we already have a token cached from an earlier launch and now
        // know who the user is, persist it.
        if let tok = pendingPushToken, currentUserId != nil {
            savePushToken(tok)
        }
    }

    func savePushToken(_ token: String) {
        pendingPushToken = token
        // RLS on push_tokens requires user_id = auth.uid().
        // If the APNs token arrives before login, hold it in `pendingPushToken`
        // and re-attempt on next requestPushPermission.
        guard let userId = currentUserId else {
            print("savePushToken: holding \(token.prefix(12))… until login")
            return
        }
        Task {
            do {
                struct TokenRow: Encodable {
                    let token: String
                    let platform: String
                    let userId: UUID
                    enum CodingKeys: String, CodingKey {
                        case token, platform
                        case userId = "user_id"
                    }
                }
                try await supabase
                    .from("push_tokens")
                    .upsert(TokenRow(token: token, platform: "ios", userId: userId),
                            onConflict: "token")
                    .execute()
                print("savePushToken: ✅ saved \(token.prefix(12))… for user \(userId)")
            } catch {
                print("savePushToken error: \(error)")
            }
        }
    }

    // MARK: - Ranking

    /// One row of `map_contributors`.
    struct Contributor: Decodable, Identifiable {
        let rank: Int
        let isMe: Bool
        let profile: ProfileRow
        var id: UUID { profile.id }
        private enum Keys: String, CodingKey { case rank, is_me }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            rank = try c.decode(Int.self, forKey: .rank)
            isMe = try c.decode(Bool.self, forKey: .is_me)
            profile = try ProfileRow(from: decoder)
        }
    }

    /// Who added points with this city's app, wherever the account was created:
    /// the 20 first, plus my own row when further down (last when I never added
    /// one). Nil = could not load.
    func rankedUsers() async -> [Contributor]? {
        try? await supabase.rpc("map_contributors").execute().value
    }

    // MARK: - Admin moderation

    /// Calls the `admin-moderate-user` edge function with one of:
    /// `block` / `unblock` / `delete`. Returns true on success.
    @discardableResult
    func moderateUser(_ targetId: UUID, action: String) async -> Bool {
        guard isAdmin else {
            print("moderateUser: caller is not admin (currentProfile?.isAdmin = \(currentProfile?.isAdmin ?? false))")
            return false
        }
        struct Body: Encodable {
            let target_user_id: String
            let action: String
        }
        do {
            // Use a manual URLRequest so we can inspect the response body —
            // supabase.functions.invoke surfaces only the typed result, not
            // the raw JSON which contains the actual error string we need.
            let url = URL(string: "https://dcxnctllnmhxferekyfg.supabase.co/functions/v1/admin-moderate-user")!
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")

            // Forward the user's session access token as Bearer.
            let session = try await supabase.auth.session
            req.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")

            req.httpBody = try JSONEncoder().encode(Body(
                target_user_id: targetId.uuidString,
                action: action
            ))

            let (data, resp) = try await URLSession.shared.data(for: req)
            let body = String(data: data, encoding: .utf8) ?? "<no body>"
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            print("moderateUser \(action): HTTP \(code) body=\(body)")
            return (200...299).contains(code)
        } catch {
            print("moderateUser \(action) threw: \(error)")
            return false
        }
    }

    // MARK: - Toast

    func showToast(_ message: String) {
        toastMessage = message
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { self?.toastMessage = nil }
        }
    }
}

// MARK: - App errors

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}
