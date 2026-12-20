import SwiftUI

/// "41º — Sua posição", on top of a ranking when I'm not in its 20 first.
struct MyPositionRow: View {
    let position: Int
    let text: String
    var body: some View {
        HStack(spacing: 12) {
            Text("\(position)º").font(.title2.weight(.bold)).monospacedDigit()
            VStack(alignment: .leading, spacing: 1) {
                Text(L("Your location", "Tu ubicación")).font(.subheadline.weight(.semibold))
                Text(text).font(.footnote).foregroundStyle(Color(.secondaryLabel))
            }
        }
        .listRowBackground(Color.green.opacity(0.12))
    }
}

struct RankingView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var ranked: [AppState.Contributor] = []
    @State private var failed = false
    @State private var loading = true
    /// Set when I'm not in the list.
    @State private var mine: AppState.Contributor?
    @State private var moderating: ProfileRow? = nil
    @State private var confirmDelete: ProfileRow? = nil
    @State private var banning: ProfileRow? = nil
    /// true inside Amigos → Ranking (no own navigation bar / Fechar button).
    var embedded = false

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var content: some View {
            List {
                if loading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowBackground(Color.clear)
                } else if failed {
                    Button(L("Couldn't load. Try again", "No se pudo cargar. Intentar de nuevo")) { Task { await loadRanking() } }
                } else if ranked.isEmpty {
                    ContentUnavailableView(
                        L("No contributors yet", "Aún no hay colaboradores"),
                        systemImage: "person.3",
                        description: Text(L("Be the first to add places to the map!", "¡Sé el primero en agregar lugares al mapa!"))
                    )
                } else {
                    if let mine {
                        Section {
                            MyPositionRow(position: mine.rank, text: myPointsText)
                        }
                    }
                    Section(L("Map contributors", "Colaboradores del mapa")) {
                        ForEach(ranked) { entry in
                            rankRow(rank: entry.rank, username: entry.profile.username, profile: entry.profile)
                        }
                    }
                }

                if let myName = appState.currentUserName {
                    let myPOIs = appState.pois.filter { $0.author == myName }
                    if !myPOIs.isEmpty {
                        Section(L("Places I added", "Mis lugares agregados")) {
                            ForEach(myPOIs.suffix(10).reversed()) { poi in
                                HStack(spacing: 10) {
                                    Text(poi.poiType.emoji)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(poi.title).font(.subheadline).fontWeight(.medium)
                                        Text(poi.poiType.label).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        if embedded { appState.selectedTab = .map } else { dismiss() }
                                        appState.selectedPOI = poi
                                    } label: {
                                        Image(systemName: "location.circle").foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(embedded ? L("Friends", "Amigos") : L("🏆 Leaderboard", "🏆 Ranking"))
            .navigationBarTitleDisplayMode(embedded ? .automatic : .inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L("Close", "Cerrar")) { dismiss() }
                    }
                }
            }
            .task { await loadRanking() }
            .sheet(isPresented: Binding(get: { banning != nil }, set: { if !$0 { banning = nil } })) {
                if let b = banning {
                    BanUserSheet(userId: b.id, username: b.username) { msg in
                        appState.showToast(msg)
                        Task { await loadRanking() }
                    }
                }
            }
            .confirmationDialog(
                Text(moderating.map { L("Moderate @\($0.username)", "Moderar @\($0.username)") } ?? ""),
                isPresented: Binding(
                    get: { moderating != nil },
                    set: { if !$0 { moderating = nil } }
                ),
                titleVisibility: .visible,
                presenting: moderating
            ) { profile in
                if profile.isBlocked {
                    Button(L("Unban", "Desbanear")) {
                        let target = profile
                        moderating = nil
                        Task {
                            do { try await ModerationAPI.unban(target.id); appState.showToast(L("✅ @\(target.username) unbanned.", "✅ @\(target.username) desbaneado.")) }
                            catch { appState.showToast(L("❌ Couldn't unban @\(target.username).", "❌ No se pudo desbanear a @\(target.username).")) }
                            await loadRanking()
                        }
                    }
                } else {
                    Button(L("Ban from app", "Suspender de la app")) {
                        banning = profile
                        moderating = nil
                    }
                }
                Button(L("Delete app user", "Eliminar usuario de la app"), role: .destructive) {
                    let target = profile
                    moderating = nil
                    confirmDelete = target
                }
                Button(L("Cancel", "Cancelar"), role: .cancel) { moderating = nil }
            }
            .alert(
                L("Delete permanently?", "¿Eliminar definitivamente?"),
                isPresented: Binding(
                    get: { confirmDelete != nil },
                    set: { if !$0 { confirmDelete = nil } }
                ),
                presenting: confirmDelete
            ) { profile in
                Button(L("Cancel", "Cancelar"), role: .cancel) { confirmDelete = nil }
                Button(L("Delete account", "Eliminar cuenta"), role: .destructive) {
                    let target = profile
                    confirmDelete = nil
                    Task { await moderate(target, action: "delete") }
                }
            } message: { profile in
                Text(L("@\(profile.username) will be permanently removed and won't be able to sign in again with this email.", "@\(profile.username) se eliminará de forma permanente y no podrá volver a entrar con este correo."))
            }
    }

    private var myPointsText: String {
        switch mine?.profile.contributionCount ?? 0 {
        case 0: return L("You haven't added any places to the Washington, DC map yet", "Aún no has agregado lugares al mapa de Washington, DC")
        case 1: return L("You added 1 place to the Washington, DC map", "Agregaste 1 lugar al mapa de Washington, DC")
        case let n: return L("You added \(n) places to the Washington, DC map", "Agregaste \(n) lugares al mapa de Washington, DC")
        }
    }

    private func loadRanking() async {
        loading = true
        let rows = await appState.rankedUsers()
        failed = rows == nil
        let all = rows ?? []
        // My own row comes after the 20 first when I'm further down.
        if let last = all.last, last.isMe, all.count > 20 || last.profile.contributionCount == 0 {
            mine = last
            ranked = Array(all.dropLast())
        } else {
            mine = nil
            ranked = all
        }
        loading = false
    }

    private func moderate(_ profile: ProfileRow, action: String) async {
        let ok = await appState.moderateUser(profile.id, action: action)
        await MainActor.run {
            if ok {
                switch action {
                case "block":   appState.showToast(L("🚫 @\(profile.username) blocked.", "🚫 @\(profile.username) bloqueado."))
                case "unblock": appState.showToast(L("✅ @\(profile.username) unblocked.", "✅ @\(profile.username) desbloqueado."))
                case "delete":  appState.showToast(L("🗑️ @\(profile.username) deleted.", "🗑️ @\(profile.username) eliminado."))
                default: break
                }
            } else {
                appState.showToast(L("❌ Couldn't moderate @\(profile.username).", "❌ No se pudo moderar a @\(profile.username)."))
            }
        }
        await loadRanking()
    }

    @ViewBuilder
    private func rankRow(rank: Int, username: String, profile: ProfileRow) -> some View {
        let displayName = username == "admin" ? L("BikeMap team", "Equipo BikeMap") : username
        let medal: String = rank == 1 ? "🥇" : rank == 2 ? "🥈" : rank == 3 ? "🥉" : "\(rank)º"
        let isMe = username == appState.currentUserName

        HStack(spacing: 12) {
            Text(medal).font(.title3).frame(width: 36)

            HStack(spacing: 12) {
            ProfileAvatarView(avatarUrl: profile.avatarUrl,
                              assetId: profile.avatar,
                              size: 40)
                .background(isMe ? Color.blue.opacity(0.12) : Color.secondary.opacity(0.08), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(displayName).fontWeight(isMe ? .bold : .regular)
                    if profile.isPremium { Text("⭐").font(.caption) }
                    if profile.isAdmin   { Text("🛡️").font(.caption) }
                    if profile.isBlocked { Text("🚫").font(.caption) }
                    if isMe { Text(L("(you)", "(tú)")).font(.caption).foregroundStyle(.secondary) }
                }
                Text(profile.contributionCount == 1 ? L("1 place", "1 lugar") : L("\(profile.contributionCount) places", "\(profile.contributionCount) lugares"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            }
            .opensUserSummary(profile.id, displayName, profile.avatar, profile.avatarUrl,
                              enabled: !isMe && appState.currentUserId != nil) { Task { await loadRanking() } }

            if appState.isAdmin && !isMe && !profile.isAdmin {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            } else if !isMe && appState.currentUserId != nil && username != "admin" {
                // Report / block another user (App Store 1.2).
                UserActionsMenu(userId: profile.id, username: displayName) {
                    Task { await loadRanking() }
                }
            }
        }
        .listRowBackground(isMe ? Color.blue.opacity(0.05) : nil)
        .contentShape(Rectangle())
        .onTapGesture {
            // Admins: the ⋯ on the right moderates; photo and name open the summary.
            guard appState.isAdmin, !isMe, !profile.isAdmin else { return }
            moderating = profile
        }
    }
}
