import SwiftUI

// Painel do administrador → Usuários (admin_users). Also used as the user picker
// for a new team message ("+" in Mensagens).

struct AdminUserListView: View {
    /// When set, tapping a row calls this instead of opening the user file.
    var onPick: ((AdminUserRow) -> Void)? = nil

    @State private var query = ""
    @State private var filter: String
    @State private var sort = "newest"
    @State private var rows: [AdminUserRow] = []
    @State private var loading = false
    @State private var hasMore = false
    @State private var error: String?
    private let pageSize = 50

    init(filter: String = "all", onPick: ((AdminUserRow) -> Void)? = nil) {
        _filter = State(initialValue: filter)
        self.onPick = onPick
    }

    private static let filters: [(String, String)] = [
        ("all", L("All", "Todos")), ("new", L("New", "Nuevos")), ("active", L("Active", "Activos")), ("reported", L("Reported", "Denunciados")),
        ("banned", L("Banned", "Baneados")), ("admins", L("Team", "Equipo")), ("demo", "Demo"),
    ]
    private static let sorts: [(String, String)] = [
        ("newest", L("Newest", "Más nuevos")), ("oldest", L("Oldest", "Más antiguos")), ("az", "A–Z"),
        ("points", L("Most points", "Más puntos")), ("km", L("Most miles", "Más millas")), ("last_seen", L("Last active", "Última actividad")),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Name or email", "Nombre o correo"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                Menu {
                    Picker(L("Sort", "Ordenar"), selection: $sort) {
                        ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } label: {
                    Label(Self.sorts.first { $0.0 == sort }?.1 ?? L("Sort", "Ordenar"), systemImage: "arrow.up.arrow.down")
                        .font(.subheadline)
                        .labelStyle(.iconOnly)
                        .frame(width: 36, height: 36)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityLabel(L("Sort", "Ordenar"))
            }
            .padding(.horizontal).padding(.top, 10)
            AdminChipRow(options: Self.filters, selection: $filter)
                .padding(.vertical, 8)

            List {
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty && error == nil {
                    Text(L("No users found.", "No se encontraron usuarios.")).foregroundStyle(.secondary)
                } else {
                    Section {
                        ForEach(rows) { u in
                            if let onPick {
                                Button { onPick(u) } label: { AdminUserRowView(u: u) }
                                    .buttonStyle(.plain)
                            } else {
                                NavigationLink(value: AdminRoute.user(u.user_id)) { AdminUserRowView(u: u) }
                            }
                        }
                        if hasMore {
                            Button {
                                Task { await load(reset: false) }
                            } label: {
                                HStack { Spacer(); if loading { ProgressView() } else { Text(L("Load more", "Cargar más")) }; Spacer() }
                            }
                            .disabled(loading)
                        }
                    } header: {
                        Text(L("Sorted by: \(Self.sorts.first { $0.0 == sort }?.1 ?? "")", "Ordenado por: \(Self.sorts.first { $0.0 == sort }?.1 ?? "")"))
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await load(reset: true) }
        }
        .task(id: "\(query)|\(filter)|\(sort)") {
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 400_000_000) }
            if Task.isCancelled { return }
            await load(reset: true)
        }
    }

    private func load(reset: Bool) async {
        loading = true
        do {
            let page = try await AdminAPI.users(query: query.trimmingCharacters(in: .whitespaces), filter: filter,
                                                sort: sort, limit: pageSize, offset: reset ? 0 : rows.count)
            rows = reset ? page : rows + page
            hasMore = page.count == pageSize
            error = nil
        } catch {
            if !Task.isCancelled { self.error = L("Couldn't load the users.", "No se pudieron cargar los usuarios.") }
        }
        loading = false
    }
}

struct AdminUserRowView: View {
    let u: AdminUserRow

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProfileAvatarView(avatarUrl: u.avatar_url, assetId: u.avatar ?? "bobcat", size: 42)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(u.username ?? "—").fontWeight(.semibold).lineLimit(1)
                    if u.is_admin == true { AdminBadge(text: u.is_owner == true ? "ADMIN" : L("MODERATOR", "MODERADOR"), color: u.is_owner == true ? .purple : .indigo) }
                    if u.is_banned == true { AdminBadge(text: "BANIDO", color: .red) }
                    if u.is_demo == true { AdminBadge(text: "DEMO", color: .gray) }
                    if let n = u.open_reports, n > 0 {
                        AdminBadge(text: L("\(n) report\(n == 1 ? "" : "s")", "\(n) denuncia\(n == 1 ? "" : "s")"), color: .red)
                    }
                }
                if let e = u.email, !e.isEmpty {
                    Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(dates).font(.caption2).foregroundStyle(.secondary)
                Text(L("📍\(u.points ?? 0) · 📷\(u.photos ?? 0) · 🚲\(u.rides ?? 0) rides · \(AdminFmt.km(u.km)) mi · 👥\(u.friends ?? 0)", "📍\(u.points ?? 0) · 📷\(u.photos ?? 0) · 🚲\(u.rides ?? 0) paseos · \(AdminFmt.km(u.km)) mi · 👥\(u.friends ?? 0)"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private var dates: String {
        var s = L("Joined \(AdminFmt.date(u.created_at))", "Se unió el \(AdminFmt.date(u.created_at))")
        if let last = u.last_sign_in_at { s += L(" · Last active \(AdminFmt.ago(last))", " · Última actividad \(AdminFmt.ago(last))") }
        return s
    }
}
