import SwiftUI

enum MainTab: Hashable { case map, rides, friends, profile }

/// Bottom tab bar (same as BikeMap SJC): Mapa, Pedaladas, Amigos, Perfil.
struct MainTabView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        TabView(selection: $appState.selectedTab) {
            ContentView(appState: appState)
                .tabItem { Label(L("Map", "Mapa"), systemImage: "map") }
                .tag(MainTab.map)
            RidesTab(appState: appState)
                .tabItem { Label(L("Rides", "Paseos"), systemImage: "bicycle") }
                .tag(MainTab.rides)
            FriendsTab(appState: appState)
                .tabItem { Label(L("Friends", "Amigos"), systemImage: "person.2") }
                .tag(MainTab.friends)
                .badge(appState.pendingFriends.count)
            Group {
                if appState.currentUserName != nil {
                    AuthView(appState: appState, inTab: true)
                } else {
                    GuestProfileTab(appState: appState)
                }
            }
            .tabItem { Label(L("Profile", "Perfil"), systemImage: "person.crop.circle") }
            .tag(MainTab.profile)
            .badge(appState.unreadNotifications)
        }
        // Notifications and friend requests: now, then every minute while open.
        .task(id: appState.currentUserId) {
            while !Task.isCancelled {
                await appState.refreshSocial()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // "Via proibida" / road issue warnings while recording (RideAlerts.swift).
        .overlay(alignment: .top) { RideAlertBanner().padding(.top, 8) }
        .onAppear {
            RideAlertMonitor.shared.appState = appState
            CriticalPointAlerts.shared.attach(appState)
        }
        .fullScreenCover(isPresented: $appState.showRideRecorder) {
            RideRecordingView(recorder: RideRecorder.shared)
        }
        // "Você ainda está pedalando?" is asked on the recording screen.
        .onReceive(RideRecorder.shared.$askStillRiding) { ask in
            if ask && !appState.showRideRecorder { appState.showRideRecorder = true }
        }
        .alert(L("Account suspended", "Cuenta suspendida"),
               isPresented: Binding(get: { appState.suspendedMessage != nil },
                                    set: { if !$0 { appState.suspendedMessage = nil } })) {
            Button("OK") {}
        } message: { Text(appState.suspendedMessage ?? "") }
    }
}

private struct GuestProfileTab: View {
    @ObservedObject var appState: AppState
    @State private var showAbout = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 56))
                .foregroundStyle(.blue)
            Text(L("You're a guest", "Estás como invitado")).font(.title2.weight(.semibold))
            Text(L("Sign in or create an account to add places, record rides and join the leaderboard.", "Inicia sesión o crea una cuenta para agregar lugares, grabar paseos y participar en el ranking."))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                withAnimation(.easeInOut(duration: 0.3)) { appState.guestAccess = false }
            } label: {
                Text(L("Sign in or create account", "Iniciar sesión o crear cuenta")).fontWeight(.semibold).padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            AboutRow(showAbout: $showAbout)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 32)
                .padding(.top, 24)
        }
        .sheet(isPresented: $showAbout) { ContactView() }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

/// "Sobre o BikeMap DC" row — opens the about / contact screen.
struct AboutRow: View {
    @Binding var showAbout: Bool
    var body: some View {
        Button { showAbout = true } label: {
            HStack(spacing: 12) {
                Image("logo")
                    .resizable().scaledToFill()
                    .frame(width: 32, height: 32)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color(.systemGray4), lineWidth: 1))
                Text(L("About BikeMap DC", "Acerca de BikeMap DC")).foregroundStyle(Color(.label))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
    }
}
