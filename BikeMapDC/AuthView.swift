import SwiftUI

/// "Meu Perfil": what other cyclists see of me (name, rides, km, badges,
/// friends, groups), my own lists, and my notifications. Everything that is a
/// setting lives behind the gear (SettingsView.swift).
struct AuthView: View {
    @ObservedObject var appState: AppState
    /// Shown as the "Perfil" tab: no "Fechar", and closing goes to the map.
    var inTab = false
    @Environment(\.dismiss) private var dismissSheet
    @State private var showEditProfile = false
    @State private var allNotifs       = false
    @State private var summary: UserSummary?
    @State private var summaryFailed   = false
    @State private var openFriend: UserSummary.Friend?
    private let shortNotifs = 10

    /// Closes the profile sheet, or (as a tab) switches to the map.
    private func dismiss() {
        if inTab { appState.selectedTab = .map } else { dismissSheet() }
    }

    private var favoriteCount: Int {
        appState.pois.filter { appState.favoriteIds.contains($0.id) }.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L("My profile", "Mi perfil"), selection: $appState.profileShowsNotifications) {
                    Text(L("Profile", "Perfil")).tag(false)
                    Text(appState.unreadNotifications > 0
                         ? L("Notifications (\(appState.unreadNotifications))", "Notificaciones (\(appState.unreadNotifications))") : L("Notifications", "Notificaciones")).tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if appState.profileShowsNotifications { notificationsList } else { profileList }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle(L("My profile", "Mi perfil"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !inTab {
                    ToolbarItem(placement: .topBarLeading) { Button(L("Close", "Cerrar")) { dismiss() } }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView(appState: appState) { dismiss() }
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .overlay(alignment: .topTrailing) {
                                if appState.teamUnread > 0 || (appState.isAdmin && appState.pendingPOICount > 0) {
                                    Circle().fill(.red).frame(width: 9, height: 9).offset(x: 4, y: -4)
                                }
                            }
                    }
                    .accessibilityLabel(L("Settings", "Configuración"))
                }
            }
            .onAppear { Task { await refresh() } }
            .onChange(of: appState.profileShowsNotifications) { _, on in
                if on { Task { await openedNotifications() } }
            }
            .sheet(isPresented: $showEditProfile) { EditProfileView(appState: appState) }
            .navigationDestination(isPresented: inTab ? $appState.showTeamMessages : .constant(false)) {
                TeamMessagesView(appState: appState)
            }
            .navigationDestination(item: $openFriend) { f in
                UserSummaryView(userId: f.id, username: f.username ?? L("Rider", "Ciclista"), avatar: f.avatar,
                                avatarUrl: f.avatar_url, onChange: { Task { await loadSummary() } })
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func refresh() async {
        if appState.profileShowsNotifications { await openedNotifications() }
        await loadSummary()
        await appState.fetchBikes()
        await appState.fetchUserPOIs()
        await appState.refreshPendingCount()
        appState.teamUnread = await TeamMessagesAPI.unread()
    }

    /// The list is on screen: clears the number.
    private func openedNotifications() async {
        await appState.refreshSocial()
        await appState.markNotificationsRead()
        await appState.fetchRecentActivity()
    }

    private func loadSummary() async {
        guard let id = appState.currentUserId else { return }
        do { summary = try await FriendAPI.summary(id); summaryFailed = false }
        catch { summaryFailed = summary == nil }
    }

    // MARK: - Perfil

    private var profileList: some View {
        List {
            if let profile = appState.currentProfile {
                Section {
                    HStack(spacing: 14) {
                        ProfileAvatarView(avatarUrl: profile.avatarUrl, assetId: profile.avatar, size: 72)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.username).font(.title3.weight(.bold)).lineLimit(2)
                            if let d = summary {
                                Text(L("Joined \(UserSummarySections.format(d.created_at, "MMMM yyyy"))", "Se unió en \(UserSummarySections.format(d.created_at, "MMMM 'de' yyyy"))"))
                                    .font(.footnote).foregroundStyle(Color(.secondaryLabel))
                            }
                            if profile.isPremium {
                                Label(L("Premium member", "Miembro Premium"), systemImage: "star.fill")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { showEditProfile = true } label: {
                            Image(systemName: "pencil.circle.fill").font(.title).foregroundStyle(.blue)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("Edit profile", "Editar perfil"))
                    }
                    .padding(.vertical, 4)
                } footer: { Text(visibilityNote(profile)) }
            }

            if let d = summary, let s = d.stats {
                UserSummarySections(d: d, s: s) { openFriend = $0 }
            } else if summaryFailed {
                Button(L("Couldn't load. Try again", "No se pudo cargar. Intentar de nuevo")) { Task { await loadSummary() } }
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }

            Section {
                NavigationLink { MyBikesPage(appState: appState) } label: {
                    row("🚲", L("My bikes", "Mis bicis"), appState.bikes.count)
                }
                NavigationLink { MyFavoritesPage(appState: appState) } label: {
                    row("♥️", L("My favorites", "Mis favoritos"), favoriteCount)
                }
                NavigationLink { MyContributionsPage(appState: appState) } label: {
                    row("📍", L("My contributions", "Mis contribuciones"), appState.userPOIs.count)
                }
                NavigationLink {
                    List { AchievementsSection() }
                        .navigationTitle(L("Badges", "Insignias")).navigationBarTitleDisplayMode(.inline)
                } label: { row("🏅", L("Monthly challenge and badges", "Reto del mes e insignias"), nil) }
            } header: { Text(L("Only you see this", "Solo tú lo ves")) }
        }
        .refreshable { await refresh() }
    }

    private func visibilityNote(_ p: ProfileRow) -> String {
        if p.ridesPrivate { return L("You chose not to show your rides: only you see the miles and rides below. To change this, tap the gear.", "Elegiste no mostrar tus paseos: solo tú ves las millas y los paseos de abajo. Para cambiarlo, toca el engranaje.") }
        if p.hideFromSearch { return L("Only your friends see this summary. To change this, tap the gear.", "Solo tus amigos ven este resumen. Para cambiarlo, toca el engranaje.") }
        return L("This is how other riders see your profile.", "Así ven tu perfil los otros ciclistas.")
    }

    private func row(_ emoji: String, _ title: String, _ count: Int?) -> some View {
        HStack(spacing: 12) {
            Text(emoji).frame(width: 28)
            Text(title)
            Spacer()
            if let count { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    // MARK: - Notificações

    private var notificationsList: some View {
        List {
            Section(L("For you", "Para ti")) {
                if appState.notifications.isEmpty {
                    Text(L("No notifications yet.", "Aún no hay notificaciones.")).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(appState.notifications.prefix(allNotifs ? appState.notifications.count : shortNotifs)) { entry in
                    Button {
                        if entry.poi_id != nil || !inTab { dismiss() }
                        Task { await appState.openNotification(entry) }
                    } label: {
                        HStack(spacing: 12) {
                            Text(notificationIcon(for: entry.type))
                                .font(.title3)
                                .frame(width: 36, height: 36)
                                .background(Color.blue.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    // The icon on the left already shows the emoji.
                                    Text(String(entry.title.drop { !$0.isLetter && !$0.isNumber }))
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)
                                    if entry.read_at == nil || appState.justReadNotifications.contains(entry.id) {
                                        Circle().fill(Color.blue)
                                            .frame(width: 6, height: 6)
                                    }
                                }
                                if let body = entry.body, !body.isEmpty {
                                    Text(body)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Text(entry.created_at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .app)))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if entry.poi_id != nil || entry.type.hasPrefix("friend_") || entry.type.hasPrefix("group_ride_")
                                || entry.type == "ride_like" || entry.type == "admin_message" {
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                SeeMoreButton(expanded: $allNotifs, total: appState.notifications.count, limit: shortNotifs)
            }
            if !appState.recentActivity.isEmpty {
                Section(L("What's new on the map", "Novedades en el mapa")) {
                    ForEach(appState.recentActivity) { activityCard($0) }
                }
            }
        }
        .refreshable { await openedNotifications() }
    }

    private func activityCard(_ entry: AppState.ActivityEntry) -> some View {
        let isFurto = entry.kind == .furtoAlert
        let emoji = isFurto ? "🚨" : "✅"
        let typeLabel = POIType(rawValue: entry.typeRaw)?.label ?? entry.typeRaw
        let subtitle = isFurto ? L("Missing bike", "Bici desaparecida") : L("Point approved · \(typeLabel)", "Punto aprobado · \(typeLabel)")
        return Button {
            // Selecting a POI from the feed routes through the same path as
            // tapping a marker on the map; dismiss the profile sheet so the
            // user lands on the detail.
            if let poi = entry.poi {
                appState.notificationTargetPOI = poi
            }
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(emoji).font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title.isEmpty ? subtitle : entry.title)
                        .font(.subheadline)
                        .fontWeight(isFurto ? .heavy : .semibold)
                        .foregroundStyle(isFurto ? Color.red : Color.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if let user = entry.authorUsername, !user.isEmpty {
                            Text("@\(user)").font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text("· " + relativeTime(entry.when))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                if entry.poi != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(Color.secondary.opacity(0.6))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = Date().timeIntervalSince(date)
        if diff < 60 { return L("now", "ahora") }
        if diff < 3600 { return L("\(Int(diff/60)) min ago", "hace \(Int(diff/60)) min") }
        if diff < 86_400 { return L("\(Int(diff/3600))h ago", "hace \(Int(diff/3600)) h") }
        if diff < 604_800 { return L("\(Int(diff/86_400))d ago", "hace \(Int(diff/86_400)) d") }
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: .app))
    }

    private func notificationIcon(for type: String) -> String {
        switch type {
        case "furto_alert":  return "🚨"
        case "poi_approved": return "✅"
        case "poi_rejected": return "🗑️"
        case "admin_message": return "📩"
        case "friend_request": return "👋"
        case "friend_accepted": return "🤝"
        case "ride_like", "group_ride_like": return "❤️"
        case "group_ride_comment": return "💬"
        case "group_ride_join", "group_ride_accepted": return "🚴"
        default:             return "🔔"
        }
    }
}
