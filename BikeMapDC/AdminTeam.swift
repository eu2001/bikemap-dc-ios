import SwiftUI
import Supabase

// Painel do administrador → Moderadores (admin_team). Every moderator sees the
// list; only the admin can add or remove people (the server checks it too).

struct AdminTeamMember: Decodable, Identifiable {
    let user_id: UUID
    var username, avatar, avatar_url, email, city: String?
    var is_owner: Bool?
    var last_sign_in_at: Date?
    var id: UUID { user_id }
}

extension AdminAPI {
    static func team() async throws -> [AdminTeamMember] {
        try await supabase.rpc("admin_team").execute().value
    }
}

struct AdminTeamView: View {
    @ObservedObject var appState: AppState
    @EnvironmentObject private var nav: AdminNav
    @State private var team: [AdminTeamMember]?
    @State private var failed = false
    @State private var adding = false
    @State private var removing: AdminTeamMember?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                ForEach(team ?? []) { m in row(m) }
            } footer: {
                Text(L("Moderators can do everything in the panel. Only the admin adds or removes moderators.", "Los moderadores pueden hacer todo en el panel. Solo el administrador agrega o quita moderadores."))
            }
            if appState.isOwner {
                Section {
                    Button { adding = true } label: {
                        Label(L("Add moderator", "Agregar moderador"), systemImage: "person.badge.plus")
                    }
                }
            }
        }
        .overlay {
            if team == nil {
                if failed { Text(L("Couldn't load.", "No se pudo cargar.")).foregroundStyle(.secondary) } else { ProgressView() }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $adding) {
            NavigationStack {
                AdminUserListView { u in
                    adding = false
                    // The person's file has the button, with the confirmation.
                    nav.open(.user(u.user_id))
                }
                .navigationTitle(L("Add moderator", "Agregar moderador"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Close", "Cerrar")) { adding = false } } }
            }
            .environmentObject(nav)
        }
        .alert(L("Remove from moderators?", "¿Quitar de los moderadores?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { m in
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
            Button(L("Remove", "Quitar"), role: .destructive) {
                Task {
                    do { try await AdminAPI.setModerator(m.user_id, false) }
                    catch { message = L("Couldn't change it. Try again.", "No se pudo cambiar. Inténtalo de nuevo.") }
                    await load()
                }
            }
        } message: { _ in
            Text(L("They lose access to the panel and become a regular user again.", "La persona pierde el acceso al panel y vuelve a ser un usuario común."))
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
    }

    private func row(_ m: AdminTeamMember) -> some View {
        HStack(spacing: 10) {
            Button { nav.open(.user(m.user_id)) } label: {
                HStack(spacing: 10) {
                    ProfileAvatarView(avatarUrl: m.avatar_url, assetId: m.avatar ?? "bobcat", size: 42)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(m.username ?? "—").fontWeight(.semibold).lineLimit(1)
                        AdminBadge(text: m.is_owner == true ? "ADMIN" : L("MODERATOR", "MODERADOR"), color: m.is_owner == true ? .purple : .indigo)
                        if let e = m.email, !e.isEmpty {
                            Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(Self.city(m.city) + (m.last_sign_in_at.map { " · \(AdminFmt.ago($0))" } ?? ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if appState.isOwner, m.is_owner != true {
                Button { removing = m } label: {
                    Image(systemName: "person.badge.minus").foregroundStyle(.red).frame(width: 44, height: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("Remove from moderators", "Quitar de los moderadores"))
            }
        }
    }

    private static func city(_ c: String?) -> String {
        switch c {
        case "sp": return "BikeMap DC"
        case "dc": return "BikeMap DC"
        default:   return "BikeMap SJC"
        }
    }

    private func load() async {
        do { team = try await AdminAPI.team(); failed = false } catch { failed = team == nil }
    }
}
