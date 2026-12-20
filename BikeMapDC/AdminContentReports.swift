import SwiftUI

// Painel do administrador → Denúncias: "Usuários" (existing AdminUsersView),
// "Pontos e fotos" (existing AdminReportsView) and "Conteúdo" (admin_content_reports).

struct AdminReportsHub: View {
    @ObservedObject var appState: AppState
    @EnvironmentObject private var nav: AdminNav

    var body: some View {
        VStack(spacing: 0) {
            Picker(L("Reports", "Denuncias"), selection: $nav.reportsSub) {
                ForEach(AdminReportsSub.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 10)
            switch nav.reportsSub {
            case .users:   AdminUsersView()
            case .points:  AdminReportsView(appState: appState)
            case .content: AdminContentReportsView()
            }
        }
    }
}

struct AdminContentReportsView: View {
    @EnvironmentObject private var nav: AdminNav
    @State private var openOnly = true
    @State private var rows: [AdminContentReport] = []
    @State private var loading = true
    @State private var busy: UUID?
    @State private var removing: AdminContentReport?
    @State private var error: String?

    static func typeLabel(_ t: String?) -> String {
        switch t {
        case "group_ride":         return L("Group ride", "Rodada grupal")
        case "group_ride_comment": return L("Comment", "Comentario")
        case "road_issue":         return L("Bike lane issue", "Problema en la ciclovía")
        default:                   return t ?? L("Content", "Contenido")
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $openOnly) {
                Text(L("Open", "Abiertas")).tag(true)
                Text(L("All", "Todas")).tag(false)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.bottom, 8)
            List {
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty && error == nil {
                    ContentUnavailableView(L("No reports", "Sin denuncias"), systemImage: "checkmark.seal",
                                           description: Text(L("All good here.", "Todo en orden por aquí.")))
                }
                ForEach(rows) { r in card(r) }
            }
            .refreshable { await load() }
        }
        .task(id: openOnly) { await load() }
        .confirmationDialog(L("Delete this content?", "¿Eliminar este contenido?"),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { r in
            Button(L("Delete", "Eliminar"), role: .destructive) { act(r, "remove") }
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
        } message: { _ in
            Text(L("Removes it for all users. This can't be undone.", "Se elimina para todos los usuarios. No se puede deshacer."))
        }
    }

    private func card(_ r: AdminContentReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AdminBadge(text: Self.typeLabel(r.content_type), color: .blue)
                if r.is_hidden == true {
                    AdminBadge(text: L("Automatically hidden", "Oculto automáticamente"), color: .red)
                }
                if r.resolved == true { AdminBadge(text: L("Resolved", "Resuelta"), color: .green) }
                Spacer()
                if busy == r.id { ProgressView() }
            }
            Text("“\(r.content_text ?? "")”")
                .font(.subheadline)
                .italic()
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            let n = r.reports ?? 0
            Text(L("\(n) report\(n == 1 ? "" : "s"): \(AdminFmt.reasons(r.reasons))", "\(n) denuncia\(n == 1 ? "" : "s"): \(AdminFmt.reasons(r.reasons))"))
                .font(.caption).foregroundStyle(.orange)
            HStack(spacing: 4) {
                Text(L("Author:", "Autor:")).font(.caption).foregroundStyle(.secondary)
                if let aid = r.author_id {
                    Button(r.author_username ?? "—") { nav.open(.user(aid)) }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                } else {
                    Text(r.author_username ?? "—").font(.caption)
                }
                Spacer()
                Text(AdminFmt.ago(r.last_report_at)).font(.caption2).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button(L("Keep", "Mantener")) { act(r, "dismiss") }
                    .buttonStyle(.bordered)
                Button(L("Hide", "Ocultar")) { act(r, "hide") }
                    .buttonStyle(.bordered).tint(.orange)
                Button(L("Delete", "Eliminar"), role: .destructive) { removing = r }
                    .buttonStyle(.borderedProminent).tint(.red)
            }
            .controlSize(.small)
            .disabled(busy != nil)
            if let aid = r.author_id {
                Button {
                    let text = (r.content_text ?? "").prefix(80)
                    nav.open(.chat(AdminChatTarget(userId: aid, username: r.author_username ?? L("user", "usuario"),
                                                   context: "\(Self.typeLabel(r.content_type)): \(text)")))
                } label: {
                    Label(L("Message to author", "Mensaje al autor"), systemImage: "envelope")
                }
                .font(.subheadline)
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private func act(_ r: AdminContentReport, _ action: String) {
        guard let type = r.content_type else { return }
        Task {
            busy = r.id
            do {
                try await AdminAPI.resolveContent(type: type, id: r.content_id, action: action)
                await load()
            } catch {
                self.error = L("Couldn't finish. Try again.", "No se pudo completar. Inténtalo de nuevo.")
            }
            busy = nil
        }
    }

    private func load() async {
        do { rows = try await AdminAPI.contentReports(open: openOnly); error = nil }
        catch { if !Task.isCancelled { self.error = L("Couldn't load the reports.", "No se pudieron cargar las denuncias.") } }
        loading = false
    }
}
