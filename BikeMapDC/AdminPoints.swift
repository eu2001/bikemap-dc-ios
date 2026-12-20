import SwiftUI

// Painel do administrador → Pontos (admin_points): every point, any status.

struct AdminPointsView: View {
    @ObservedObject var appState: AppState
    @EnvironmentObject private var nav: AdminNav

    @State private var query = ""
    @State private var status = ""
    @State private var type = ""
    @State private var period = "always"
    @State private var rows: [AdminPointRow] = []
    @State private var loading = false
    @State private var hasMore = false
    @State private var error: String?
    @State private var editingPOI: POI?
    @State private var deleting: AdminPointRow?
    private let pageSize = 100

    private static let statuses: [(String, String)] = [
        ("", L("All", "Todos")), ("approved", L("Approved", "Aprobados")), ("pending", L("Pending", "Pendientes")), ("rejected", L("Rejected", "Rechazados")),
    ]
    private static let periods: [(String, String)] = [("always", L("Always", "Siempre")), ("7d", L("7 days", "7 días")), ("30d", L("30 days", "30 días"))]

    private var since: Date? {
        switch period {
        case "7d":  return Date().addingTimeInterval(-7 * 86_400)
        case "30d": return Date().addingTimeInterval(-30 * 86_400)
        default:    return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L("Title, author or code", "Título, autor o código"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                Menu {
                    Picker(L("Type", "Tipo"), selection: $type) {
                        Text(L("All types", "Todos los tipos")).tag("")
                        ForEach(POIType.allCases, id: \.self) { t in Text("\(t.emoji) \(t.label)").tag(t.rawValue) }
                    }
                    Picker(L("Period", "Período"), selection: $period) {
                        ForEach(Self.periods, id: \.0) { Text($0.1).tag($0.0) }
                    }
                } label: {
                    Image(systemName: type.isEmpty && period == "always"
                          ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(L("Filter by type and period", "Filtrar por tipo y período"))
            }
            .padding(.horizontal).padding(.top, 10)
            AdminChipRow(options: Self.statuses, selection: $status)
                .padding(.vertical, 8)
            if !type.isEmpty || period != "always" {
                HStack(spacing: 6) {
                    if let t = POIType(rawValue: type) { AdminBadge(text: "\(t.emoji) \(t.label)", color: .blue) }
                    if period != "always" { AdminBadge(text: Self.periods.first { $0.0 == period }?.1 ?? "", color: .blue) }
                    Spacer()
                    Button(L("Clear", "Borrar")) { type = ""; period = "always" }.font(.caption)
                }
                .padding(.horizontal).padding(.bottom, 6)
            }

            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty && error == nil {
                    Text(L("No points found.", "No se encontraron puntos.")).foregroundStyle(.secondary)
                }
                ForEach(rows) { r in
                    row(r)
                        .swipeActions {
                            Button(L("Delete", "Eliminar"), role: .destructive) { deleting = r }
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
            }
            .listStyle(.plain)
            .refreshable { await load(reset: true) }
        }
        .task(id: "\(query)|\(status)|\(type)|\(period)") {
            if !query.isEmpty { try? await Task.sleep(nanoseconds: 400_000_000) }
            if Task.isCancelled { return }
            await load(reset: true)
        }
        .sheet(item: $editingPOI) { poi in
            AdminEditPOISheet(appState: appState, poi: poi) { _ in Task { await load(reset: true) } }
        }
        .confirmationDialog(L("Delete this point?", "¿Eliminar este punto?"),
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { r in
            Button(L("Delete point", "Eliminar punto"), role: .destructive) { delete(r) }
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
        } message: { r in
            Text(L("\"\(r.title ?? "")\" will be removed from the map for all users. This can't be undone.", "\"\(r.title ?? "")\" se quitará del mapa para todos los usuarios. No se puede deshacer."))
        }
    }

    private func row(_ r: AdminPointRow) -> some View {
        let t = POIType(rawValue: r.type ?? "") ?? .secure_parking
        let st = AdminFmt.pointStatus(r.status)
        return Button {
            Task { editingPOI = await AdminAPI.poi(r.id) }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(t.emoji)
                    .font(.title3)
                    .frame(width: 38, height: 38)
                    .background(Color(t.uiColor).opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(r.title ?? "—").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Spacer()
                        AdminBadge(text: st.0, color: st.1)
                    }
                    HStack(spacing: 4) {
                        if let aid = r.author_id {
                            Button {
                                nav.open(.user(aid))
                            } label: {
                                Text(r.author_username ?? "—").font(.caption.weight(.semibold)).foregroundStyle(.blue)
                            }
                            .buttonStyle(.borderless)
                        } else {
                            Text(r.author_username ?? "—").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("· \(AdminFmt.date(r.created_at))").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("📷\(r.photos ?? 0) ♥\(r.favorites ?? 0) 🚩\(r.open_reports ?? 0)")
                        .font(.caption2)
                        .foregroundStyle((r.open_reports ?? 0) > 0 ? .red : .secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(L("Edit point", "Editar punto"), systemImage: "pencil") { Task { editingPOI = await AdminAPI.poi(r.id) } }
            if let lat = r.lat, let lng = r.lng {
                Button(L("View on map", "Ver en el mapa"), systemImage: "map") { showOnMap(r, lat, lng) }
            }
            if let aid = r.author_id {
                Button(L("Message the author", "Enviar mensaje al autor"), systemImage: "envelope") {
                    nav.open(.chat(AdminChatTarget(userId: aid, username: r.author_username ?? L("user", "usuario"),
                                                   context: L("Place: \(r.title ?? "")", "Lugar: \(r.title ?? "")"))))
                }
            }
            Button(L("Delete point", "Eliminar punto"), systemImage: "trash", role: .destructive) { deleting = r }
        }
    }

    private func showOnMap(_ r: AdminPointRow, _ lat: Double, _ lng: Double) {
        nav.close()
        appState.selectedTab = .map
        appState.centerOnCoordinate = .init(latitude: lat, longitude: lng)
        if let poi = appState.pois.first(where: { $0.id == r.id }) { appState.selectedPOI = poi }
    }

    private func delete(_ r: AdminPointRow) {
        Task {
            let poi = await AdminAPI.poi(r.id)
                ?? POI(id: r.id, type: r.type ?? "", lat: r.lat ?? 0, lng: r.lng ?? 0,
                       title: r.title ?? "", description: "", author: r.author_username ?? "", createdAt: r.created_at)
            do {
                try await appState.adminDeletePOI(poi)
                rows.removeAll { $0.id == r.id }
                await appState.refreshPendingCount()
            } catch {
                appState.showToast(L("❌ Couldn't delete.", "❌ No se pudo eliminar."))
            }
        }
    }

    private func load(reset: Bool) async {
        loading = true
        do {
            let page = try await AdminAPI.points(status: status.isEmpty ? nil : status, type: type.isEmpty ? nil : type,
                                                 query: query.trimmingCharacters(in: .whitespaces), since: since,
                                                 limit: pageSize, offset: reset ? 0 : rows.count)
            rows = reset ? page : rows + page
            hasMore = page.count == pageSize
            error = nil
        } catch {
            if !Task.isCancelled { self.error = L("Couldn't load the points.", "No se pudieron cargar los puntos.") }
        }
        loading = false
    }
}
