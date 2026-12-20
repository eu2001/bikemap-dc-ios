import SwiftUI
import Supabase

// Ban (admins), block and report (everyone). Backed by sql/13_moderation.sql.

// MARK: - API

struct BlockedUser: Decodable, Identifiable {
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    var id: UUID { user_id }
}

struct UserReportRow: Decodable, Identifiable {
    let report_id: UUID
    let reported_id: UUID
    let reported_username: String?
    let reported_avatar: String?
    let reported_avatar_url: String?
    let reporter_username: String?
    let reason: String
    let details: String?
    let created_at: Date
    let open_reports: Int
    let already_banned: Bool
    var id: UUID { report_id }
}

struct BannedUser: Decodable, Identifiable {
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let reason: String?
    let banned_at: Date?
    var id: UUID { user_id }
}

enum UserReportReason: String, CaseIterable, Identifiable {
    case harassment, inappropriate, spam, fake, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .harassment:    return L("Harassment or abuse", "Acoso u ofensa")
        case .inappropriate: return L("Inappropriate or illegal content", "Contenido inapropiado o ilegal")
        case .spam:          return L("Spam or advertising", "Spam o publicidad")
        case .fake:          return L("Fake profile", "Perfil falso")
        case .other:         return L("Other reason", "Otro motivo")
        }
    }
}

enum ModerationAPI {
    struct Target: Encodable { let target: UUID }
    struct Report: Encodable { let p_user: UUID; let p_reason: String; let p_details: String }
    struct Ban: Encodable { let p_user: UUID; let p_reason: String; let p_hide_photos: Bool; let p_hide_points: Bool }
    struct User: Encodable { let p_user: UUID }
    struct Resolve: Encodable { let p_user: UUID; let p_resolution: String }

    static func block(_ id: UUID) async throws {
        try await supabase.rpc("block_user", params: Target(target: id)).execute()
    }
    static func unblock(_ id: UUID) async throws {
        try await supabase.rpc("unblock_user", params: Target(target: id)).execute()
    }
    static func blocked() async throws -> [BlockedUser] {
        try await supabase.rpc("my_blocked_users").execute().value
    }
    static func report(_ id: UUID, reason: UserReportReason, details: String) async throws {
        try await supabase.rpc("report_user", params: Report(p_user: id, p_reason: reason.rawValue, p_details: details)).execute()
    }
    static func ban(_ id: UUID, reason: String, hidePhotos: Bool, hidePoints: Bool) async throws {
        try await supabase.rpc("admin_ban_user", params: Ban(p_user: id, p_reason: reason,
                                                            p_hide_photos: hidePhotos, p_hide_points: hidePoints)).execute()
        try? await supabase.rpc("admin_resolve_user_reports", params: Resolve(p_user: id, p_resolution: "banned")).execute()
    }
    static func unban(_ id: UUID) async throws {
        try await supabase.rpc("admin_unban_user", params: User(p_user: id)).execute()
    }
    static func dismissReports(_ id: UUID) async throws {
        try await supabase.rpc("admin_resolve_user_reports", params: Resolve(p_user: id, p_resolution: "dismissed")).execute()
    }
    static func reports() async throws -> [UserReportRow] {
        try await supabase.rpc("admin_user_reports").execute().value
    }
    static func banned() async throws -> [BannedUser] {
        try await supabase.rpc("admin_banned_users").execute().value
    }
}

// MARK: - "…" menu for another cyclist

/// Small ellipsis button: Denunciar / Bloquear. `onBlocked` lets the list refresh.
struct UserActionsMenu: View {
    let userId: UUID
    let username: String
    var onBlocked: () -> Void = {}
    /// When set, adds "Remover do grupo" (creator of a group ride or admin).
    var onRemoveFromGroup: (() -> Void)? = nil
    @State private var reporting = false
    @State private var confirmBlock = false
    @State private var done: String?

    var body: some View {
        Menu {
            if let onRemoveFromGroup {
                Button(L("Remove from group", "Quitar del grupo"), systemImage: "person.badge.minus", role: .destructive) { onRemoveFromGroup() }
            }
            Button(L("Report user", "Denunciar usuario"), systemImage: "exclamationmark.bubble") { reporting = true }
            Button(L("Block user", "Bloquear usuario"), systemImage: "hand.raised", role: .destructive) { confirmBlock = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(L("More options for \(username)", "Más opciones para \(username)"))
        .modifier(UserActionsSheets(userId: userId, username: username, reporting: $reporting,
                                    confirmBlock: $confirmBlock, done: $done, onBlocked: onBlocked))
    }
}

/// The sheets/dialogs behind the menu, reusable from context menus.
struct UserActionsSheets: ViewModifier {
    let userId: UUID
    let username: String
    @Binding var reporting: Bool
    @Binding var confirmBlock: Bool
    @Binding var done: String?
    var onBlocked: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $reporting) {
                ReportUserSheet(userId: userId, username: username) { done = $0 }
            }
            .confirmationDialog(L("Block \(username)?", "¿Bloquear a \(username)?"), isPresented: $confirmBlock, titleVisibility: .visible) {
                Button(L("Block", "Bloquear"), role: .destructive) {
                    Task {
                        do {
                            try await ModerationAPI.block(userId)
                            done = L("\(username) was blocked.", "Bloqueaste a \(username).")
                            onBlocked()
                        } catch { done = L("Couldn't block. Try again.", "No se pudo bloquear. Inténtalo de nuevo.") }
                    }
                }
            } message: {
                Text(L("You'll stop being friends, won't appear in each other's searches and won't see each other's rides. You can unblock in your profile.", "Dejarán de ser amigos, no aparecerán en las búsquedas del otro y no verán los paseos del otro. Puedes desbloquear en tu perfil."))
            }
            .alert(done ?? "", isPresented: Binding(get: { done != nil }, set: { if !$0 { done = nil } })) {
                Button("OK") {}
            }
    }
}

struct ReportUserSheet: View {
    let userId: UUID
    let username: String
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason: UserReportReason = .harassment
    @State private var details = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("Reason", "Motivo"), selection: $reason) {
                        ForEach(UserReportReason.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text(L("What happened?", "¿Qué pasó?")) }
                Section {
                    TextField(L("Tell us more (optional)", "Cuéntanos más (opcional)"), text: $details, axis: .vertical)
                        .lineLimit(3...6)
                } footer: {
                    Text(L("Reports are anonymous: \(username) won't know who reported. The team reviews it and may ban the account from the app.", "La denuncia es anónima: \(username) no sabrá quién denunció. El equipo la revisa y puede suspender la cuenta de la app."))
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
            }
            .navigationTitle(L("Report \(username)", "Denunciar a \(username)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Send", "Enviar")) { send() }.disabled(sending)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func send() {
        sending = true
        Task {
            do {
                try await ModerationAPI.report(userId, reason: reason,
                                               details: details.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
                onDone(L("Report sent. Thanks for helping keep the community safe.", "Denuncia enviada. Gracias por ayudar a mantener segura la comunidad."))
            } catch {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
                sending = false
            }
        }
    }
}

// MARK: - Profile: blocked users

struct BlockedUsersView: View {
    @State private var rows: [BlockedUser] = []
    @State private var loading = true

    var body: some View {
        List {
            if loading && rows.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if rows.isEmpty {
                Text(L("You haven't blocked anyone.", "No has bloqueado a nadie.")).foregroundStyle(.secondary)
            }
            ForEach(rows) { u in
                HStack(spacing: 10) {
                    ProfileAvatarView(avatarUrl: u.avatar_url, assetId: u.avatar ?? "bobcat", size: 36)
                    Text(u.username ?? "—")
                    Spacer()
                    Button(L("Unblock", "Desbloquear")) {
                        Task { try? await ModerationAPI.unblock(u.user_id); await load() }
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .navigationTitle(L("Blocked users", "Usuarios bloqueados"))
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        rows = (try? await ModerationAPI.blocked()) ?? []
        loading = false
    }
}

// MARK: - Admin: reported and banned users

struct AdminUsersView: View {
    @State private var reports: [UserReportRow] = []
    @State private var banned: [BannedUser] = []
    @State private var loading = true
    @State private var banning: (id: UUID, name: String)?
    @State private var message: String?

    /// One row per reported person, newest report first.
    private var people: [UserReportRow] {
        var seen = Set<UUID>()
        return reports.filter { seen.insert($0.reported_id).inserted }
    }

    var body: some View {
        List {
            Section {
                if loading && reports.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if people.isEmpty {
                    Text(L("No open reports.", "No hay denuncias abiertas.")).foregroundStyle(.secondary)
                }
                ForEach(people) { p in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            ProfileAvatarView(avatarUrl: p.reported_avatar_url, assetId: p.reported_avatar ?? "bobcat", size: 36)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.reported_username ?? "—").fontWeight(.semibold)
                                Text(L("\(p.open_reports) report\(p.open_reports == 1 ? "" : "s")", "\(p.open_reports) denuncia\(p.open_reports == 1 ? "" : "s")"))
                                    .font(.caption).foregroundStyle(.orange)
                            }
                            Spacer()
                        }
                        ForEach(reports.filter { $0.reported_id == p.reported_id }) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(UserReportReason(rawValue: r.reason)?.label ?? r.reason).font(.subheadline)
                                if let d = r.details, !d.isEmpty { Text(d).font(.caption) }
                                Text(L("by \(r.reporter_username ?? "—") · \(r.created_at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .app)))", "por \(r.reporter_username ?? "—") · \(r.created_at.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .app)))"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                        }
                        HStack {
                            Button(L("Dismiss", "Ignorar")) {
                                Task { try? await ModerationAPI.dismissReports(p.reported_id); await load() }
                            }
                            .buttonStyle(.bordered)
                            Spacer()
                            if p.already_banned {
                                Text(L("Already banned", "Ya suspendido")).font(.caption).foregroundStyle(.secondary)
                            } else {
                                Button(L("Ban from app", "Suspender de la app")) { banning = (p.reported_id, p.reported_username ?? L("user", "usuario")) }
                                    .buttonStyle(.borderedProminent).tint(.red)
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            } header: { Text(L("Open reports", "Denuncias abiertas")) }

            Section {
                if banned.isEmpty && !loading {
                    Text(L("No one banned.", "Nadie suspendido.")).foregroundStyle(.secondary)
                }
                ForEach(banned) { b in
                    HStack(spacing: 10) {
                        ProfileAvatarView(avatarUrl: b.avatar_url, assetId: b.avatar ?? "bobcat", size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(b.username ?? "—")
                            if let r = b.reason, !r.isEmpty {
                                Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer()
                        Button(L("Unban", "Desbanear")) {
                            Task {
                                do { try await ModerationAPI.unban(b.user_id); message = L("\(b.username ?? "User") can use the app again.", "\(b.username ?? "Usuario") puede usar la app de nuevo.") }
                                catch { message = L("Couldn't unban.", "No se pudo desbanear.") }
                                await load()
                            }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            } header: { Text(L("Banned users", "Usuarios suspendidos")) }
        }
        .navigationTitle(L("Reported users", "Usuarios denunciados"))
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: Binding(get: { banning != nil }, set: { if !$0 { banning = nil } })) {
            if let b = banning {
                BanUserSheet(userId: b.id, username: b.name) { msg in
                    message = msg
                    Task { await load() }
                }
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
    }

    private func load() async {
        async let r = try? ModerationAPI.reports()
        async let b = try? ModerationAPI.banned()
        reports = await r ?? []
        banned = await b ?? []
        loading = false
    }
}

struct BanUserSheet: View {
    let userId: UUID
    let username: String
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var hidePhotos = true
    @State private var hidePoints = false
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Reason (the person sees this message)", "Motivo (la persona ve este mensaje)"), text: $reason, axis: .vertical)
                        .lineLimit(2...4)
                }
                Section {
                    Toggle(L("Hide this person's photos", "Ocultar las fotos de esta persona"), isOn: $hidePhotos)
                    Toggle(L("Hide this person's places", "Ocultar los lugares de esta persona"), isOn: $hidePoints)
                } footer: {
                    Text(L("\(username) is signed out and can no longer post places, photos, rides or friend requests. Unbanning restores what was hidden.", "\(username) se desconecta y ya no puede publicar lugares, fotos, paseos ni solicitudes de amistad. Al reactivarlo se restaura lo que estaba oculto."))
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
            }
            .navigationTitle(L("Ban \(username)", "Expulsar a \(username)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Ban", "Banear"), role: .destructive) { ban() }
                        .disabled(working || reason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func ban() {
        working = true
        Task {
            do {
                try await ModerationAPI.ban(userId, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                                            hidePhotos: hidePhotos, hidePoints: hidePoints)
                dismiss()
                onDone(L("\(username) was banned from the app.", "\(username) fue suspendido de la app."))
            } catch {
                self.error = L("Couldn't ban. \(error.localizedDescription)", "No se pudo suspender. \(error.localizedDescription)")
                working = false
            }
        }
    }
}


struct ProfileAvatarView: View {
    let avatarUrl: String?
    let assetId: String
    var size: CGFloat = 40
    /// Each city has its own animals: people from another city may have one that is not in this app.
    private var drawing: String { UIImage(named: assetId) == nil ? "bobcat" : assetId }

    var body: some View {
        Group {
            if let url = avatarUrl.flatMap(URL.init) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    default:
                        Image(drawing).resizable().scaledToFill()
                    }
                }
            } else {
                Image(drawing).resizable().scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color(.systemGray4), lineWidth: 1))
    }
}

// MARK: - Privacy (Perfil → Privacidade)

enum PrivacyAPI {
    struct Args: Encodable { let p_hide_from_search: Bool; let p_rides_private: Bool }
    static func set(hideFromSearch: Bool, ridesPrivate: Bool) async throws {
        try await supabase.rpc("set_my_privacy",
            params: Args(p_hide_from_search: hideFromSearch, p_rides_private: ridesPrivate)).execute()
    }
}

/// Two switches for people who want to be more private. Saved on the server
/// (sql/19_privacy_and_furto_reports.sql), so they apply in every app.
struct PrivacyToggles: View {
    @ObservedObject var appState: AppState
    @State private var hide = false
    @State private var ridesPrivate = false
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        Group {
            Toggle(isOn: $hide) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Hide me from search", "No aparecer en las búsquedas"))
                    Text(L("No one can find you by search or in \"People you may know\". Only friends see your summary. Your current friends stay.", "Nadie te encuentra en la búsqueda ni en \"Personas que quizá conozcas\". Solo tus amigos ven tu resumen. Tus amigos actuales se mantienen."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $ridesPrivate) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Never show my rides", "Nunca mostrar mis paseos"))
                    Text(L("No one sees your rides, your leaderboard miles or the places you add in the feed. Only you.", "Nadie ve tus paseos, tus millas en el ranking ni los lugares que agregas en el feed. Solo tú."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            guard !loaded, let p = appState.currentProfile else { return }
            hide = p.hideFromSearch
            ridesPrivate = p.ridesPrivate
            loaded = true
        }
        .onChange(of: hide) { if loaded { save() } }
        .onChange(of: ridesPrivate) { if loaded { save() } }
        .alert(L("Couldn't save. Try again.", "No se pudo guardar. Inténtalo de nuevo."), isPresented: $failed) { Button("OK") {} }
    }

    private func save() {
        let h = hide, r = ridesPrivate
        Task {
            do {
                try await PrivacyAPI.set(hideFromSearch: h, ridesPrivate: r)
                appState.currentProfile?.hideFromSearch = h
                appState.currentProfile?.ridesPrivate = r
            } catch {
                // Put the switches back to what is saved.
                loaded = false
                hide = appState.currentProfile?.hideFromSearch ?? false
                ridesPrivate = appState.currentProfile?.ridesPrivate ?? false
                failed = true
                DispatchQueue.main.async { loaded = true }
            }
        }
    }
}
