import UserNotifications
import SwiftUI
import MapKit
import CoreLocation
import Combine
import Supabase

// MARK: - Formatting helpers

enum RideFormat {
    static func km(_ meters: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f mi", meters / 1000 * milesPerKm)
    }
    static func duration(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
    static func speed(meters: Double, seconds: Int) -> String {
        guard seconds > 0 else { return "0.0 mph" }
        return String(format: "%.1f mph", meters / Double(seconds) * 3.6 * milesPerKm)
    }
    static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale.app
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }
    static func defaultTitle(for date: Date = Date()) -> String {
        let h = Calendar.current.component(.hour, from: date)
        switch h {
        case 5..<12:  return L("Morning ride", "Paseo de la mañana")
        case 12..<18: return L("Afternoon ride", "Paseo de la tarde")
        default:      return L("Evening ride", "Paseo de la noche")
        }
    }
}

enum RideVisibility: String, CaseIterable, Identifiable {
    case friends, privateOnly = "private", publicAll = "public"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .friends: return L("Friends", "Amigos")
        case .privateOnly: return L("Only me", "Solo yo")
        case .publicAll: return L("Public", "Pública")
        }
    }
    var icon: String {
        switch self {
        case .friends: return "person.2.fill"
        case .privateOnly: return "lock.fill"
        case .publicAll: return "globe.americas.fill"
        }
    }
}

// MARK: - Recorder

/// Records a ride with GPS. Lives for the whole app session, so switching tabs
/// or locking the phone doesn't lose the ride (background location is on).
@MainActor
final class RideRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = RideRecorder()

    enum State { case idle, recording, paused }

    @Published private(set) var state: State = .idle
    @Published private(set) var locations: [CLLocation] = []
    @Published private(set) var distance: Double = 0
    @Published private(set) var movingSeconds: Int = 0
    @Published private(set) var currentSpeed: Double = 0   // m/s
    /// Indexes into `locations` where a new stretch starts (after a pause).
    @Published private(set) var segmentStarts: Set<Int> = []
    @Published var permissionDenied = false
    /// Planned route shown as a guide while recording (Strava-style).
    @Published var guide: [CLLocationCoordinate2D] = []
    /// True when the rider has stood still for 5 minutes: the recording
    /// screen asks "Você ainda está pedalando?".
    @Published var askStillRiding = false

    // "Still riding?" check: stopped within `stillRadius` for `stillAfter`.
    static let stillAfter: TimeInterval = 5 * 60
    static let stillRadius: CLLocationDistance = 30
    static let stillNotificationId = "still-riding"
    static let stillCategory = "STILL_RIDING"
    private var stillAnchor: CLLocation?
    private var stillSince: Date?
    private var stillAsked = false

    private let manager = CLLocationManager()
    private var timer: Timer?
    private var lastTick: Date?

    var isActive: Bool { state != .idle }
    var coordinates: [CLLocationCoordinate2D] { locations.map(\.coordinate) }

    /// The track split at pauses, so the map doesn't draw a line across a pause.
    var segments: [[CLLocationCoordinate2D]] {
        var out: [[CLLocationCoordinate2D]] = []
        for (i, l) in locations.enumerated() {
            if i == 0 || segmentStarts.contains(i) { out.append([]) }
            out[out.count - 1].append(l.coordinate)
        }
        return out
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted { permissionDenied = true; return }
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        locations = []; distance = 0; movingSeconds = 0; currentSpeed = 0; segmentStarts = []
        state = .recording
        resetStillCheck()
        RideAlertMonitor.shared.reset()
        // Needed for the "Você ainda está pedalando?" notification when the
        // phone is locked. Asks only the first time.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        beginUpdates()
    }

    func pause() {
        guard state == .recording else { return }
        state = .paused
        currentSpeed = 0
        stopTimer()
        resetStillCheck()
    }

    func resume() {
        guard state == .paused else { return }
        state = .recording
        // Don't draw a straight line across the pause: the next fix starts fresh.
        lastAccepted = nil
        resetStillCheck()
        startTimer()
    }

    // MARK: "Você ainda está pedalando?"

    /// Rider says they're still riding: ask again after another 5 minutes
    /// without moving.
    func keepRiding() {
        askStillRiding = false
        removeStillNotification()
        stillSince = Date()
        stillAsked = false
    }

    /// Pause, and don't count the minutes spent standing still.
    func pauseFromStillPrompt() {
        let idle = stillSince.map { Int(Date().timeIntervalSince($0)) } ?? 0
        pause()
        movingSeconds = max(0, movingSeconds - max(0, idle))
    }

    private func resetStillCheck() {
        stillAnchor = nil
        stillSince = nil
        stillAsked = false
        askStillRiding = false
        removeStillNotification()
    }

    private func checkStill() {
        guard state == .recording, !stillAsked, let since = stillSince,
              Date().timeIntervalSince(since) >= Self.stillAfter else { return }
        stillAsked = true
        askStillRiding = true
        let content = UNMutableNotificationContent()
        content.title = L("Still riding?", "¿Sigues pedaleando?")
        content.body = L("You've been stopped in the same place for 5 minutes. Recording continues until you answer.", "Llevas 5 minutos detenido en el mismo lugar. La grabación continúa hasta que respondas.")
        content.sound = .default
        content.categoryIdentifier = Self.stillCategory
        content.userInfo = ["still_riding": "1"]
        let req = UNNotificationRequest(identifier: Self.stillNotificationId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func removeStillNotification() {
        let c = UNUserNotificationCenter.current()
        c.removePendingNotificationRequests(withIdentifiers: [Self.stillNotificationId])
        c.removeDeliveredNotifications(withIdentifiers: [Self.stillNotificationId])
    }

    /// Stops recording and returns what was recorded; the recorder goes idle.
    func finish() -> (points: [CLLocation], segmentStarts: Set<Int>, distance: Double, moving: Int) {
        let result = (locations, segmentStarts, distance, movingSeconds)
        stopAll()
        guide = []
        return result
    }

    func discard() { stopAll(); locations = []; distance = 0; movingSeconds = 0; guide = [] }

    private func beginUpdates() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        startTimer()
    }

    private func stopAll() {
        state = .idle
        resetStillCheck()
        stopTimer()
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        lastAccepted = nil
        currentSpeed = 0
    }

    private func startTimer() {
        lastTick = Date()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func stopTimer() {
        if let t = lastTick { movingSeconds += Int(Date().timeIntervalSince(t).rounded()) }
        timer?.invalidate(); timer = nil; lastTick = nil
    }

    private func tick() {
        guard state == .recording, let t = lastTick else { return }
        let now = Date()
        let step = Int(now.timeIntervalSince(t))
        if step >= 1 {
            movingSeconds += step
            lastTick = t.addingTimeInterval(TimeInterval(step))
        }
        checkStill()
    }

    private var lastAccepted: CLLocation?

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locs: [CLLocation]) {
        Task { @MainActor in
            for loc in locs { self.accept(loc) }
            if let last = locs.last { LastKnownLocation.coordinate = last.coordinate }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            if status == .denied || status == .restricted {
                self.permissionDenied = true
                if self.state != .idle { self.pause() }
            }
        }
    }

    private func accept(_ loc: CLLocation) {
        guard state == .recording else { return }
        guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 30 else { return }
        guard abs(loc.timestamp.timeIntervalSinceNow) < 30 else { return }
        if let prev = lastAccepted {
            let d = loc.distance(from: prev)
            let dt = max(loc.timestamp.timeIntervalSince(prev.timestamp), 0.5)
            if d / dt > 25 { return }          // GPS jump (or a car)
            distance += d
        }
        currentSpeed = max(loc.speed, 0)
        // Moved away from where the rider stopped: start a new "still" window.
        if let a = stillAnchor, loc.distance(from: a) <= Self.stillRadius {
            // still around the same spot
        } else {
            stillAnchor = loc
            stillSince = Date()
            stillAsked = false
            if askStillRiding { askStillRiding = false; removeStillNotification() }
        }
        let afterPause = lastAccepted == nil && !locations.isEmpty
        lastAccepted = loc
        if locations.count < 30000 {
            if afterPause { segmentStarts.insert(locations.count) }
            locations.append(loc)
        }
        // Via proibida / road issue warnings (RideAlerts.swift).
        RideAlertMonitor.shared.check(loc.coordinate)
    }
}

// MARK: - Saving (with an offline queue)

struct PendingRide: Codable {
    var points: [[Double?]]
    var title: String
    var visibility: String
    var moving: Int
}

enum RideStore {
    private static var queueURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("pending_rides.json")
    }

    /// [lng, lat, epoch, speed|null, (1 = first point after a pause)]
    static func wirePoints(_ locs: [CLLocation], segmentStarts: Set<Int> = []) -> [[Double?]] {
        locs.enumerated().map { i, l in
            var p: [Double?] = [l.coordinate.longitude, l.coordinate.latitude,
                                l.timestamp.timeIntervalSince1970, l.speed >= 0 ? l.speed : nil]
            if segmentStarts.contains(i) { p.append(1) }
            return p
        }
    }

    private struct SaveArgs: Encodable {
        let p_points: [[Double?]]
        let p_title: String
        let p_visibility: String
        let p_moving_s: Int
    }

    static func upload(_ ride: PendingRide) async throws {
        _ = try await supabase.rpc("save_ride", params: SaveArgs(
            p_points: ride.points, p_title: ride.title,
            p_visibility: ride.visibility, p_moving_s: ride.moving)).execute()
    }

    /// Returns true when it reached the server; false when kept for later.
    static func save(_ ride: PendingRide) async -> Bool {
        do { try await upload(ride); return true }
        catch { enqueue(ride); return false }
    }

    static func enqueue(_ ride: PendingRide) {
        var q = loadQueue(); q.append(ride)
        try? FileManager.default.createDirectory(at: queueURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? JSONEncoder().encode(q).write(to: queueURL, options: .atomic)
    }

    static func loadQueue() -> [PendingRide] {
        guard let d = try? Data(contentsOf: queueURL) else { return [] }
        return (try? JSONDecoder().decode([PendingRide].self, from: d)) ?? []
    }

    /// Sends rides that were saved while offline. Returns how many were sent.
    @discardableResult
    static func flushQueue() async -> Int {
        let q = loadQueue()
        guard !q.isEmpty else { return 0 }
        var left: [PendingRide] = []
        var sent = 0
        for r in q {
            do { try await upload(r); sent += 1 } catch { left.append(r) }
        }
        if left.isEmpty { try? FileManager.default.removeItem(at: queueURL) }
        else { try? JSONEncoder().encode(left).write(to: queueURL, options: .atomic) }
        return sent
    }
}

// MARK: - Data from the server

struct RideStats: Decodable {
    var week_km: Double = 0
    var month_km: Double = 0
    var year_km: Double = 0
    var total_km: Double = 0
    var rides: Int = 0
    var hours: Double = 0
    var co2_kg: Double = 0
}

struct FeedRide: Decodable, Identifiable, Hashable {
    let ride_id: UUID
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let title: String
    let started_at: Date
    let ended_at: Date
    let distance_m: Double
    let duration_s: Int
    let visibility: String
    let is_mine: Bool
    var id: UUID { ride_id }
}

enum RideAPI {
    static func stats() async throws -> RideStats {
        try await supabase.rpc("my_ride_stats").execute().value
    }

    struct FeedArgs: Encodable { let p_limit: Int }
    static func feed(limit: Int = 50) async throws -> [FeedRide] {
        try await supabase.rpc("friends_feed", params: FeedArgs(p_limit: limit)).execute().value
    }

    struct TrackArgs: Encodable { let p_ride: UUID }
    static func track(_ ride: UUID) async throws -> [CLLocationCoordinate2D] {
        let raw: [[Double]] = try await supabase.rpc("ride_track", params: TrackArgs(p_ride: ride)).execute().value
        return raw.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) : nil }
    }

    static func update(_ ride: UUID, title: String, visibility: String) async throws {
        struct Patch: Encodable { let title: String; let visibility: String }
        try await supabase.from("rides").update(Patch(title: title, visibility: visibility))
            .eq("id", value: ride).execute()
    }

    static func delete(_ ride: UUID) async throws {
        try await supabase.from("rides").delete().eq("id", value: ride).execute()
    }
}

/// Small cache so scrolling the feed doesn't refetch tracks.
@MainActor
final class TrackCache {
    static let shared = TrackCache()
    private var store: [UUID: [CLLocationCoordinate2D]] = [:]
    func get(_ id: UUID) async -> [CLLocationCoordinate2D] {
        if let c = store[id] { return c }
        let t = (try? await RideAPI.track(id)) ?? []
        store[id] = t
        return t
    }
    func forget(_ id: UUID) { store[id] = nil }
}

// MARK: - Track map (used in previews and details)

struct RideTrackMap: View {
    let coordinates: [CLLocationCoordinate2D]
    var showEnds = true
    var interactive = true

    var body: some View {
        Map(initialPosition: .automatic, interactionModes: interactive ? .all : []) {
            if coordinates.count >= 2 {
                MapPolyline(coordinates: coordinates)
                    .stroke(Color(red: 0.95, green: 0.35, blue: 0.1), lineWidth: 4)
                if showEnds, let a = coordinates.first, let b = coordinates.last {
                    Annotation("", coordinate: a) { endDot(.green) }
                    Annotation("", coordinate: b) { endDot(.red) }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .id(coordinates.count)   // re-fit when the track arrives
    }

    private func endDot(_ c: Color) -> some View {
        Circle().fill(c).frame(width: 12, height: 12)
            .overlay(Circle().stroke(.white, lineWidth: 2))
    }
}

// MARK: - Pedaladas tab

struct RidesTab: View {
    @ObservedObject var appState: AppState
    @ObservedObject var recorder = RideRecorder.shared
    @State private var stats = RideStats()
    @State private var rides: [FeedRide] = []
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Group {
                if appState.currentUserId == nil {
                    LoginPrompt(appState: appState, icon: "bicycle",
                                title: L("Record your rides", "Graba tus paseos"),
                                text: L("Sign in to record routes, see your kilometers and share with friends.", "Inicia sesión para grabar recorridos, ver tus kilómetros y compartir con amigos."))
                } else {
                    list
                }
            }
            .navigationTitle(L("Rides", "Paseos"))
            .navigationDestination(for: FeedRide.self) { ride in
                RideDetailView(ride: ride) { Task { await load() } }
            }
        }
        .onChange(of: appState.showRideRecorder) { if !appState.showRideRecorder { Task { await load() } } }
        .task(id: appState.currentUserId) { await load() }
    }

    private var list: some View {
        List {
            if recorder.isActive {
                Section {
                    Button { appState.showRideRecorder = true } label: {
                        HStack {
                            Image(systemName: "record.circle").foregroundStyle(.red)
                            Text(recorder.state == .paused ? L("Ride paused", "Paseo en pausa") : L("Recording ride…", "Grabando paseo…"))
                                .fontWeight(.semibold)
                            Spacer()
                            Text(RideFormat.km(recorder.distance)).monospacedDigit()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }

            Section {
                MonthSummaryCard(reloadKey: rides.count)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            }

            Section {
                statsCard
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                if !recorder.isActive {
                    Button {
                        recorder.start()
                        if !recorder.permissionDenied { appState.showRideRecorder = true }
                    } label: {
                        Label(L("Start ride", "Iniciar paseo"), systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }

            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }

            Section(L("My rides", "Mis paseos")) {
                let mine = rides.filter(\.is_mine)
                if loading && mine.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if mine.isEmpty {
                    Text(L("No rides yet. Tap \"Start ride\" before heading out on your bike.", "Aún no hay paseos. Toca \"Iniciar paseo\" antes de salir en bici."))
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(mine) { r in
                        NavigationLink(value: r) { RideRow(ride: r) }
                    }
                }
            }
        }
        .refreshable { await load() }
        .alert(L("Location off", "Ubicación desactivada"), isPresented: $recorder.permissionDenied) {
            Button(L("Open Settings", "Abrir Ajustes")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(L("To record your ride, allow location access in iPhone Settings.", "Para grabar el paseo, permite el acceso a la ubicación en los Ajustes del iPhone."))
        }
    }

    private var statsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 0) {
                statBox(String(format: "%.1f", stats.week_km * milesPerKm), L("mi this week", "mi en la semana"))
                statBox(String(format: "%.1f", stats.month_km * milesPerKm), L("mi this month", "mi en el mes"))
                statBox(String(format: "%.0f", stats.year_km * milesPerKm), L("mi this year", "mi en el año"))
            }
            Divider()
            HStack(spacing: 14) {
                Label(L("\(stats.rides) ride\(stats.rides == 1 ? "" : "s")", "\(stats.rides) paseo\(stats.rides == 1 ? "" : "s")"), systemImage: "bicycle")
                Label(String(format: "%.1f h", stats.hours), systemImage: "clock")
                Label(String(format: L("%.1f lb CO₂ avoided", "%.1f lb de CO₂ evitados"), stats.co2_kg * 2.20462), systemImage: "leaf")
            }
            .font(.caption)
            .foregroundStyle(Color(.secondaryLabel))
        }
    }

    private func statBox(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title2.weight(.bold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
        .frame(maxWidth: .infinity)
    }

    private func load() async {
        guard appState.currentUserId != nil else { return }
        loading = true
        let sent = await RideStore.flushQueue()
        if sent > 0 { message = L("✅ \(sent) ride(s) recorded offline were uploaded.", "✅ Se enviaron \(sent) paseo(s) grabado(s) sin internet.") }
        if !RideStore.loadQueue().isEmpty {
            message = L("⏳ Some rides are waiting for internet to upload.", "⏳ Hay paseos esperando internet para enviarse.")
        }
        async let s = try? RideAPI.stats()
        async let f = try? RideAPI.feed(limit: 100)
        if let s = await s { stats = s }
        if let f = await f { rides = f }
        loading = false
    }
}

struct RideRow: View {
    let ride: FeedRide
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bicycle")
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.orange))
            VStack(alignment: .leading, spacing: 2) {
                Text(ride.title).fontWeight(.semibold).lineLimit(1)
                Text(ride.started_at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .app)))
                    .font(.caption).foregroundStyle(Color(.secondaryLabel))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(RideFormat.km(ride.distance_m, digits: 1)).fontWeight(.semibold).monospacedDigit()
                HStack(spacing: 4) {
                    Image(systemName: (RideVisibility(rawValue: ride.visibility) ?? .friends).icon)
                    Text(RideFormat.duration(ride.duration_s)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(Color(.secondaryLabel))
            }
        }
    }
}

// MARK: - Recording screen

struct RideRecordingView: View {
    @ObservedObject var recorder: RideRecorder
    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @State private var showFinish = false
    @State private var title = RideFormat.defaultTitle()
    @State private var visibility: RideVisibility = .friends
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var tooShort = false
    @State private var resultText: String?

    var body: some View {
        ZStack(alignment: .top) {
            Map(position: $camera) {
                if recorder.guide.count >= 2 {
                    MapPolyline(coordinates: recorder.guide)
                        .stroke(Color.blue.opacity(0.55), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                }
                UserAnnotation()
                ForEach(Array(recorder.segments.enumerated()), id: \.offset) { _, seg in
                    if seg.count >= 2 {
                        MapPolyline(coordinates: seg)
                            .stroke(Color(red: 0.95, green: 0.35, blue: 0.1), lineWidth: 5)
                    }
                }
            }
            .mapControls { }
            .ignoresSafeArea()

            HStack {
                Button { dismiss() } label: {
                    Label(L("Map", "Mapa"), systemImage: "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                }
                .foregroundStyle(.primary)
                Spacer()
                if recorder.state == .idle {
                    EmptyView()
                } else if recorder.state == .paused {
                    Text(L("PAUSED", "EN PAUSA")).font(.caption.weight(.bold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.yellow, in: Capsule())
                } else {
                    Label(L("RECORDING", "GRABANDO"), systemImage: "record.circle").font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.red, in: Capsule())
                }
            }
            .padding()

            VStack {
                Spacer()
                panel
            }

            RideAlertBanner()
                .padding(.top, 64)
        }
        .sheet(isPresented: $showFinish) { finishSheet }
        .alert(L("Still riding?", "¿Sigues pedaleando?"), isPresented: $recorder.askStillRiding) {
            Button(L("Continue", "Continuar"), role: .cancel) { recorder.keepRiding() }
            Button(L("Pause", "Pausar")) { recorder.pauseFromStillPrompt() }
            Button(L("Finish ride", "Terminar paseo"), role: .destructive) {
                recorder.pauseFromStillPrompt()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if recorder.distance < 50 || recorder.locations.count < 2 { tooShort = true }
                    else { showFinish = true }
                }
            }
        } message: {
            Text(L("You've been stopped in the same place for 5 minutes.", "Llevas 5 minutos detenido en el mismo lugar."))
        }
        .alert(L("Ride too short", "Paseo muy corto"), isPresented: $tooShort) {
            Button(L("Keep recording", "Seguir grabando")) { recorder.resume() }
            Button(L("Discard", "Descartar"), role: .destructive) { recorder.discard(); dismiss() }
        } message: {
            Text(L("Ride at least 50 meters to save the ride.", "Pedalea al menos 50 metros para guardar el paseo."))
        }
        .alert(resultText ?? "", isPresented: Binding(get: { resultText != nil },
                                                      set: { if !$0 { resultText = nil; dismiss() } })) {
            Button("OK") { resultText = nil; dismiss() }
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            Text(RideFormat.km(recorder.distance))
                .font(.system(size: 44, weight: .bold, design: .rounded)).monospacedDigit()
            HStack(spacing: 0) {
                metric(RideFormat.duration(recorder.movingSeconds), L("moving time", "tiempo en movimiento"))
                metric(RideFormat.speed(meters: recorder.distance, seconds: recorder.movingSeconds), L("average", "promedio"))
                metric(String(format: "%.1f mph", recorder.currentSpeed * 3.6 * milesPerKm), L("now", "ahora"))
            }
            HStack(spacing: 12) {
                if recorder.state == .paused {
                    Button { recorder.resume() } label: {
                        Label(L("Resume", "Reanudar"), systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(.green)
                } else {
                    Button { recorder.pause() } label: {
                        Label(L("Pause", "Pausar"), systemImage: "pause.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    recorder.pause()
                    if recorder.distance < 50 || recorder.locations.count < 2 { tooShort = true }
                    else { showFinish = true }
                } label: {
                    Label(L("Finish", "Terminar"), systemImage: "flag.checkered").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red)
            }
            .controlSize(.large)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func metric(_ v: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption2).foregroundStyle(Color(.secondaryLabel))
        }
        .frame(maxWidth: .infinity)
    }

    private var finishSheet: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(RideFormat.km(recorder.distance)).font(.title2.weight(.bold))
                            Text("\(RideFormat.duration(recorder.movingSeconds)) · \(RideFormat.speed(meters: recorder.distance, seconds: recorder.movingSeconds))")
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        Image(systemName: "bicycle").font(.largeTitle).foregroundStyle(.orange)
                    }
                }
                Section(L("Name", "Nombre")) {
                    TextField(L("Ride name", "Nombre del paseo"), text: $title)
                }
                Section {
                    Picker(L("Who can see", "Quién puede ver"), selection: $visibility) {
                        ForEach(RideVisibility.allCases) { v in
                            Label(v.label, systemImage: v.icon).tag(v)
                        }
                    }
                } footer: {
                    Text(L("Your friends don't see the first and last 200 m of the route, to protect where you live or work.", "Tus amigos no ven los primeros y últimos 200 m del recorrido, para proteger dónde vives o trabajas."))
                }
                Section {
                    Button(role: .destructive) { confirmDiscard = true } label: {
                        Label(L("Discard ride", "Descartar paseo"), systemImage: "trash")
                    }
                }
            }
            .navigationTitle(L("Save ride", "Guardar paseo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("Back", "Volver")) { showFinish = false; recorder.resume() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button(L("Save", "Guardar")) { Task { await save() } }.fontWeight(.semibold)
                    }
                }
            }
            .confirmationDialog(L("Discard this ride?", "¿Descartar este paseo?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button(L("Discard", "Descartar"), role: .destructive) {
                    recorder.discard(); showFinish = false; dismiss()
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private func save() async {
        saving = true
        let r = recorder.finish()
        let ride = PendingRide(points: RideStore.wirePoints(r.points, segmentStarts: r.segmentStarts),
                               title: title, visibility: visibility.rawValue, moving: r.moving)
        let ok = await RideStore.save(ride)
        saving = false
        showFinish = false
        resultText = ok ? L("✅ Ride saved! \(RideFormat.km(r.distance))", "✅ ¡Paseo guardado! \(RideFormat.km(r.distance))")
                        : L("No internet right now. The ride was saved and will be uploaded automatically.", "Sin internet por ahora. El paseo quedó guardado y se enviará automáticamente.")
    }
}

// MARK: - Ride detail

struct RideDetailView: View {
    let ride: FeedRide
    var onChange: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var track: [CLLocationCoordinate2D] = []
    @State private var loaded = false
    @State private var title = ""
    @State private var visibility: RideVisibility = .friends
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                ZStack {
                    RideTrackMap(coordinates: track, showEnds: ride.is_mine)
                    if loaded && track.count < 2 {
                        Text(ride.is_mine ? L("Route unavailable", "Recorrido no disponible") : L("Route too short to show (start and end are hidden).", "Recorrido demasiado corto para mostrar (el inicio y el final se ocultan)."))
                            .font(.footnote).padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .frame(height: 280)
                .listRowInsets(EdgeInsets())
            }
            Section {
                HStack(spacing: 0) {
                    box(RideFormat.km(ride.distance_m), L("distance", "distancia"))
                    box(RideFormat.duration(ride.duration_s), L("time", "tiempo"))
                    box(RideFormat.speed(meters: ride.distance_m, seconds: ride.duration_s), L("average", "promedio"))
                }
                LabeledContent(L("Date", "Fecha"), value: ride.started_at.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: .app)))
                if !ride.is_mine { LabeledContent(L("Rider", "Ciclista"), value: ride.username ?? "—") }
            }
            RideLikesSection(ride: ride)
            if ride.is_mine {
                Section(L("Edit", "Editar")) {
                    TextField(L("Name", "Nombre"), text: $title)
                        .onSubmit { Task { await saveEdits(); savedTitle = title } }
                    if !title.trimmingCharacters(in: .whitespaces).isEmpty && title != (savedTitle ?? ride.title) {
                        Button(L("Save name", "Guardar nombre")) { Task { await saveEdits(); savedTitle = title } }
                    }
                    Picker(L("Who can see", "Quién puede ver"), selection: $visibility) {
                        ForEach(RideVisibility.allCases) { v in Label(v.label, systemImage: v.icon).tag(v) }
                    }
                    .onChange(of: visibility) { Task { await saveEdits() } }
                }
                Section {
                    Button(L("Delete ride", "Eliminar paseo"), role: .destructive) { confirmDelete = true }
                }
            }
        }
        .navigationTitle(ride.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            title = ride.title
            visibility = RideVisibility(rawValue: ride.visibility) ?? .friends
            track = await TrackCache.shared.get(ride.ride_id)
            loaded = true
        }
        .confirmationDialog(L("Delete this ride?", "¿Eliminar este paseo?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("Delete", "Eliminar"), role: .destructive) {
                Task {
                    try? await RideAPI.delete(ride.ride_id)
                    TrackCache.shared.forget(ride.ride_id)
                    onChange(); dismiss()
                }
            }
        } message: { Text(L("This can't be undone.", "Esto no se puede deshacer.")) }
    }

    private func box(_ v: String, _ l: String) -> some View {
        VStack(spacing: 2) {
            Text(v).font(.headline).monospacedDigit()
            Text(l).font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
        .frame(maxWidth: .infinity)
    }

    @State private var savedTitle: String?

    private func saveEdits() async {
        let t = title.trimmingCharacters(in: .whitespaces)
        try? await RideAPI.update(ride.ride_id, title: t.isEmpty ? ride.title : t, visibility: visibility.rawValue)
        onChange()
    }
}

// MARK: - Shared login prompt

struct LoginPrompt: View {
    @ObservedObject var appState: AppState
    let icon: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 56)).foregroundStyle(.green)
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 32)
            Button {
                withAnimation(.easeInOut(duration: 0.3)) { appState.guestAccess = false }
            } label: {
                Text(L("Sign in or create account", "Iniciar sesión o crear cuenta")).fontWeight(.semibold).padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

extension Locale {
    /// Dates always in Portuguese ("18 de dezembro de 2026"), whatever
    /// language the phone is set to.
}
