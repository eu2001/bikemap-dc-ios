import SwiftUI
import UserNotifications
import CoreLocation
import AVFoundation

/// Plays a brief bird-chirp on first launch of this process. Held as a static
/// property so the player object outlives the call site. Deactivates the
/// audio session as soon as the clip finishes so other apps (music, podcasts)
/// resume at full volume.
/// Plays the launch bird-chirp clip. Used on cold launch (`playOnce`) and
/// when a furto alert arrives while the app is in the foreground
/// (`playAlert`) so the user gets the same audio cue as on the lockscreen
/// banner. Internal visibility so AppState can reach it.
enum LaunchSound {
    private static var player: AVAudioPlayer?
    private static var hasPlayed = false

    static func playOnce() {
        guard !hasPlayed else { return }
        hasPlayed = true
        playFile(delay: 0.25)
    }

    /// Re-playable — for in-app foreground furto alerts. Bypasses the
    /// "only fire once per process" gate.
    static func playAlert() {
        playFile(delay: 0)
    }

    private static func playFile(delay: TimeInterval) {
        guard let url = Bundle.main.url(forResource: "crow_caw", withExtension: "caf") else {
            print("LaunchSound: crow_caw.m4a not found in bundle")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default,
                                                                options: [.mixWithOthers, .duckOthers])
                try AVAudioSession.sharedInstance().setActive(true)
                let p = try AVAudioPlayer(contentsOf: url)
                p.volume = 0.8
                p.prepareToPlay()
                p.play()
                player = p

                // Release the session shortly after playback ends so any other
                // app's audio (Spotify, podcast, etc.) un-ducks back to full.
                let releaseAfter = p.duration + 0.2
                DispatchQueue.main.asyncAfter(deadline: .now() + releaseAfter) {
                    player = nil
                    try? AVAudioSession.sharedInstance().setActive(
                        false, options: [.notifyOthersOnDeactivation]
                    )
                }
            } catch {
                print("LaunchSound error: \(error)")
            }
        }
    }
}

@main
struct BikeMapDCApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var appState = AppState()
    @State private var showSplash = true
    @AppStorage(IntroView.seenKey) private var introSeen = false
    @StateObject private var terms = TermsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppLanguage.key) private var language = AppLanguage.system.rawValue

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if !introSeen {
                        // First run on this iPhone (IntroView.swift).
                        IntroView { introSeen = true }
                            .transition(.opacity)
                    } else
                    // Terms gate (TermsOfUse.swift): signed in, terms not yet
                    // accepted for this user (App Store 1.2).
                    // Waits for the one-time Google/Apple profile setup first.
                    if let uid = appState.currentUserId, appState.currentUserName != nil,
                       appState.currentProfile?.needsSetup != true,
                       terms.status(for: uid) != .accepted {
                        if terms.status(for: uid) == .needed {
                            TermsGateView(appState: appState, userId: uid)
                                .transition(.opacity)
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color(.systemBackground).ignoresSafeArea())
                                .task(id: uid) { await terms.check(userId: uid) }
                        }
                    } else if appState.currentUserName != nil || appState.guestAccess {
                        MainTabView(appState: appState)
                            .transition(.opacity)
                    } else {
                        WelcomeView(appState: appState)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: appState.currentUserName)
                .animation(.easeInOut(duration: 0.3), value: appState.guestAccess)
                .animation(.easeInOut(duration: 0.3), value: introSeen)
                // A new language redraws every screen.
                .id(language)

                if showSplash {
                    SplashView()
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .animation(.easeInOut(duration: 0.5), value: showSplash)
            .task {
                // Splash visível por ~1s — tempo suficiente para o pulso da logo
                // sem bloquear a abertura do mapa.
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // Slow network: waits for the saved session, 8 s at most.
                for _ in 0..<70 where appState.restoringSession {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                showSplash = false
            }
            .onAppear {
                appDelegate.appState = appState
                appState.requestPushPermission()
                LaunchSound.playOnce()
            }
            // Navigate to POI when notification is tapped
            .onChange(of: appState.notificationTargetPOI) { _, poi in
                // ContentView observes this via appState directly
            }
            // Clear the app icon badge whenever the app becomes active
            // so the red dot disappears after the user has seen the alert.
            // Also auto-open the latest unread furto so users who open the
            // app from the home screen (not via push tap) land on the new
            // stolen-bike point.
            .environment(\.viewerIsAdmin, appState.isAdmin)
            .environment(\.locale, .app)
            .onChange(of: scenePhase) { _, phase in
                // Logout cancels the poll: turn it on again for whoever signed in.
                if phase == .background && appState.currentUserId != nil { BackgroundPoll.schedule() }
                if phase == .active {
                    AppDelegate.clearBadge()
                    Task { await appState.openLatestUnreadFurtoIfAny() }
                    // Road problems expire by themselves; refresh them.
                    Task { await appState.fetchRoadIssues() }
                    Task { await appState.refreshSocial() }
                    // Re-fetch the profile on every foreground so admin
                    // block/delete actions take effect across devices —
                    // if the profile is gone or blocked, fetchProfile
                    // triggers logout automatically.
                    if let uid = appState.currentUserId {
                        Task { await appState.fetchProfile(userId: uid) }
                    }
                }
            }
        }
    }
}

// MARK: - App Delegate (push notifications)

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    var appState: AppState?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // "Você ainda está pedalando?" (RideRecorder): answer from the lock screen.
        let stillCategory = UNNotificationCategory(
            identifier: RideRecorder.stillCategory,
            actions: [
                UNNotificationAction(identifier: "STILL_CONTINUE", title: L("Continue", "Continuar"), options: []),
                UNNotificationAction(identifier: "STILL_PAUSE", title: L("Pause", "Pausar"), options: []),
            ],
            intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current().setNotificationCategories([stillCategory])
        // Register + schedule the BGAppRefreshTask. iOS decides when to
        // fire (usually within an hour or two if the app is used regularly).
        // Belt-and-suspenders backup for APNs.
        BackgroundPoll.register()
        BackgroundPoll.schedule()
        return true
    }

    // Called when APNs gives us a device token
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        appState?.savePushToken(token)
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Failed to register for push: \(error)")
    }

    // Show notification even when app is in foreground
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The app shows its own "still riding?" dialog when it's open.
        if notification.request.identifier == RideRecorder.stillNotificationId {
            completionHandler([]); return
        }
        completionHandler([.banner, .sound, .badge])
    }

    // Handle notification tap → navigate to POI
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if info["still_riding"] as? String == "1" {
            let action = response.actionIdentifier
            DispatchQueue.main.async {
                let rec = RideRecorder.shared
                switch action {
                case "STILL_CONTINUE": rec.keepRiding()
                case "STILL_PAUSE":    rec.pauseFromStillPrompt()
                default:               self.appState?.showRideRecorder = true  // dialog shows there
                }
            }
            completionHandler()
            return
        }
        if (info["type"] as? String) == "admin_message" {
            DispatchQueue.main.async {
                self.appState?.selectedTab = .profile
                self.appState?.showTeamMessages = true
            }
        }
        if let type = info["type"] as? String {
            DispatchQueue.main.async {
                if type.hasPrefix("friend_") {
                    self.appState?.selectedTab = .friends
                    self.appState?.showFriendsList = true
                } else if type.hasPrefix("group_ride_") {
                    self.appState?.selectedTab = .friends
                    self.appState?.showGroupRides = true
                } else if type == "ride_like" {
                    self.appState?.profileShowsNotifications = true
                    self.appState?.selectedTab = .profile
                }
            }
        }
        if let latStr = info["lat"] as? String, let lngStr = info["lng"] as? String,
           let lat = Double(latStr), let lng = Double(lngStr) {
            let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
            let title = info["poi_title"] as? String ?? L("Missing bike", "Bici desaparecida")
            let desc  = info["poi_description"] as? String ?? ""
            let poiId = info["poi_id"] as? String ?? ""
            let poi   = POI(id: poiId, type: POIType.furto.rawValue,
                            lat: lat, lng: lng,
                            title: title, description: desc,
                            author: "", createdAt: nil)
            DispatchQueue.main.async {
                self.appState?.notificationTargetPOI = poi
                // Ensure the furto layer is on and the pin is in the data
                // array so the user sees it after dismissing the detail sheet.
                self.appState?.layerVisibility[POIType.furto.rawValue] = true
                if let app = self.appState,
                   !app.pois.contains(where: { $0.id == poi.id }) {
                    app.pois.append(poi)
                }
                AppDelegate.clearBadge()
            }
        }
        completionHandler()
    }

    /// Clear the app icon badge. Called on notification tap and when the
    /// app becomes active (scenePhase → .active) so the red dot disappears
    /// after the user has seen the new theft alert.
    static func clearBadge() {
        UNUserNotificationCenter.current().setBadgeCount(0) { error in
            if let error { print("clearBadge error: \(error)") }
        }
    }
}

// MARK: - Splash Screen

struct SplashView: View {
    @State private var pulse = false

    var body: some View {
        ZStack {
            Color.white
                .ignoresSafeArea()

            Image("logo")
                .resizable()
                .scaledToFit()
                .frame(width: 240, height: 240)
                .opacity(pulse ? 1.0 : 0.35)
                .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true), value: pulse)
                .onAppear { pulse = true }
        }
    }
}
