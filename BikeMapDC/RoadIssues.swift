import SwiftUI
import MapKit
import Supabase

// MARK: - Problemas na ciclovia (sql/22_community_features.sql, section C)
//
// Anyone signed in can warn about a problem on a bike lane (buraco, obra…).
// The warning disappears by itself after a few days; "Ainda está lá" keeps it,
// two "Já foi resolvido" votes remove it. Every warning can be reported.

enum RoadIssueKind: String, CaseIterable, Identifiable {
    case buraco, obra, carro, alagamento, vidro, outro
    var id: String { rawValue }

    var label: String {
        switch self {
        case .buraco:     return L("Pothole", "Bache")
        case .obra:       return L("Construction", "Obra")
        case .carro:      return L("Car in bike lane", "Auto en la ciclovía")
        case .alagamento: return L("Flooding", "Inundación")
        case .vidro:      return L("Glass or debris", "Vidrio o escombros")
        case .outro:      return L("Other problem", "Otro problema")
        }
    }

    var emoji: String {
        switch self {
        case .buraco:     return "🕳️"
        case .obra:       return "🚧"
        case .carro:      return "🚗"
        case .alagamento: return "🌊"
        case .vidro:      return "🔨"
        case .outro:      return "⚠️"
        }
    }

    /// How long the warning stays on the map (set by the server).
    var lifetime: String {
        switch self {
        case .carro:      return L("1 day", "1 día")
        case .alagamento: return L("2 days", "2 días")
        case .vidro:      return L("3 days", "3 días")
        case .buraco:     return L("21 days", "21 días")
        case .obra:       return L("30 days", "30 días")
        case .outro:      return L("7 days", "7 días")
        }
    }
}

struct RoadIssue: Decodable, Identifiable, Equatable {
    let id: UUID
    let kind: String
    let lat: Double
    let lng: Double
    let note: String?
    let created_at: Date
    let expires_at: Date
    let is_mine: Bool?
    let username: String?
    let still_there_votes: Int?
    let my_vote: Bool?
    /// Who posted it (for "Denunciar usuário" / "Bloquear usuário").
    let author_id: UUID?

    var kindValue: RoadIssueKind { RoadIssueKind(rawValue: kind) ?? .outro }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    var isMine: Bool { is_mine ?? false }
}

/// Layer key used in `AppState.layerVisibility` (missing = on).
let roadIssuesLayerKey = "road_issues"

enum RoadIssueAPI {
    struct NewIssue: Encodable { let p_kind: String; let p_lat: Double; let p_lng: Double; let p_note: String }
    struct Vote: Encodable { let p_id: UUID; let p_still_there: Bool }

    static func active() async throws -> [RoadIssue] {
        try await supabase.rpc("road_issues_active").execute().value
    }
    static func report(kind: RoadIssueKind, at c: CLLocationCoordinate2D, note: String) async throws {
        try await supabase.rpc("report_road_issue",
                               params: NewIssue(p_kind: kind.rawValue, p_lat: c.latitude,
                                                p_lng: c.longitude, p_note: note)).execute()
    }
    static func vote(_ id: UUID, stillThere: Bool) async throws {
        try await supabase.rpc("vote_road_issue", params: Vote(p_id: id, p_still_there: stillThere)).execute()
    }
}

extension AppState {
    func fetchRoadIssues() async {
        do {
            let rows = try await RoadIssueAPI.active()
            await MainActor.run { self.roadIssues = rows }
        } catch {
            print("fetchRoadIssues error: \(error)")
        }
    }

    var showRoadIssuesLayer: Bool { layerVisibility[roadIssuesLayerKey] ?? true }
}

// MARK: - "Problemas na ciclovia" reporting reasons (report_content)

enum ContentReportReasonRI: String, CaseIterable, Identifiable {
    case harassment, inappropriate, spam, fake, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .harassment:    return L("Harassment or abuse", "Acoso u ofensa")
        case .inappropriate: return L("Inappropriate content", "Contenido inapropiado")
        case .spam:          return L("Spam or advertising", "Spam o publicidad")
        case .fake:          return L("False information", "Información falsa")
        case .other:         return L("Other reason", "Otro motivo")
        }
    }
}

/// "Denunciar" for a road warning → report_content('road_issue', …).
struct RoadIssueReportSheet: View {
    let issueId: UUID
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ContentReportReasonRI = .fake
    @State private var details = ""
    @State private var sending = false
    @State private var error: String?

    private struct Args: Encodable { let p_type: String; let p_id: UUID; let p_reason: String; let p_details: String }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("Reason", "Motivo"), selection: $reason) {
                        ForEach(ContentReportReasonRI.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text(L("What happened?", "¿Qué pasó?")) }
                Section {
                    TextField(L("Tell us more (optional)", "Cuéntanos más (opcional)"), text: $details, axis: .vertical)
                        .lineLimit(3...6)
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
            }
            .navigationTitle(L("Report", "Denunciar"))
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
                try await supabase.rpc("report_content", params: Args(
                    p_type: "road_issue", p_id: issueId, p_reason: reason.rawValue,
                    p_details: String(details.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
                )).execute()
                dismiss()
                onDone(L("Thank you. An administrator will review it.", "Gracias. Un administrador lo revisará."))
            } catch {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
                sending = false
            }
        }
    }
}

// MARK: - Form "Problema na ciclovia" (after picking the spot on the map)

struct RoadIssueFormView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var kind: RoadIssueKind = .buraco
    @State private var note = ""
    @State private var loading = false
    @State private var outOfBounds = false
    @State private var error: String?
    @State private var pinCoordinate: CLLocationCoordinate2D
    @State private var mapPosition: MapCameraPosition

    init(appState: AppState) {
        self.appState = appState
        let initial = appState.pendingAddCoordinate
            ?? DCBounds.center
        _pinCoordinate = State(initialValue: initial)
        _mapPosition = State(initialValue: .region(MKCoordinateRegion(
            center: initial, span: .init(latitudeDelta: 0.003, longitudeDelta: 0.003))))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if outOfBounds {
                        Label(DCBounds.outOfBoundsMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ZStack {
                        Map(position: $mapPosition)
                            .mapStyle(.standard(elevation: .flat))
                            .onMapCameraChange(frequency: .continuous) { context in
                                pinCoordinate = context.region.center
                                outOfBounds = !DCBounds.contains(pinCoordinate)
                            }
                        VStack(spacing: 0) {
                            Text(kind.emoji)
                                .font(.system(size: 20))
                                .frame(width: 34, height: 34)
                                .background(Color.white, in: Circle())
                                .overlay(Circle().stroke(Color.orange, lineWidth: 2.5))
                                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                            Spacer().frame(height: 34)
                        }
                        .allowsHitTesting(false)
                    }
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(.init(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .padding(.horizontal, -4)
                } header: {
                    Text(L("Where the problem is", "Dónde está el problema"))
                } footer: {
                    Text(L("Drag the map to adjust the location.", "Arrastra el mapa para ajustar el lugar."))
                }

                Section(L("What's there?", "¿Qué hay ahí?")) {
                    ForEach(RoadIssueKind.allCases) { k in
                        Button { kind = k } label: {
                            HStack(spacing: 12) {
                                Text(k.emoji).font(.title3)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(k.label).foregroundStyle(.primary)
                                    Text(L("Expires in \(k.lifetime)", "Desaparece en \(k.lifetime)")).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if kind == k {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section {
                    TextField(L("Details (optional)", "Detalles (opcional)"), text: $note, axis: .vertical)
                        .lineLimit(2...4)
                        .onChange(of: note) { if note.count > 140 { note = String(note.prefix(140)) } }
                } footer: {
                    Text(L("\(note.count)/140 · Don't include phone numbers or personal details.", "\(note.count)/140 · No incluyas teléfono ni datos personales."))
                }

                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.caption) }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        Group {
                            if loading { ProgressView() } else { Text(L("Report", "Avisar")).fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(loading || outOfBounds)
                } footer: {
                    Text(L("Disappears on its own after a few days", "Desaparece solo después de unos días"))
                }
            }
            .navigationTitle(L("Bike lane issue", "Problema en la ciclovía"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { finish() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func finish() {
        appState.pendingAddCoordinate = nil
        appState.pendingRoadIssue = false
        dismiss()
    }

    private func submit() async {
        guard appState.currentUserId != nil else {
            error = L("Sign in to report.", "Inicia sesión para avisar.")
            return
        }
        let coord = pinCoordinate
        guard DCBounds.contains(coord) else { outOfBounds = true; return }
        loading = true
        error = nil
        defer { loading = false }
        do {
            try await RoadIssueAPI.report(kind: kind, at: coord,
                                          note: note.trimmingCharacters(in: .whitespacesAndNewlines))
            await appState.fetchRoadIssues()
            appState.layerVisibility[roadIssuesLayerKey] = true
            appState.showToast(L("Thanks! Other cyclists will see the alert.", "¡Gracias! Otros ciclistas verán el aviso."))
            finish()
        } catch {
            if "\(error)".contains("too_many") {
                self.error = L("You've sent a lot of reports today. Try again tomorrow.", "Ya enviaste muchos avisos hoy. Inténtalo mañana.")
            } else {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
            }
        }
    }
}

// MARK: - Sheet when a marker is tapped

struct RoadIssueDetailView: View {
    let issue: RoadIssue
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var voting = false
    @State private var authorId: UUID?
    @State private var reportingIssue = false
    @State private var reportingUser = false
    @State private var confirmBlock = false
    @State private var confirmAdminDelete = false
    @State private var message: String?

    private var current: RoadIssue {
        appState.roadIssues.first(where: { $0.id == issue.id }) ?? issue
    }

    var body: some View {
        let i = current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Text(i.kindValue.emoji)
                            .font(.system(size: 30))
                            .frame(width: 56, height: 56)
                            .background(Color.white, in: Circle())
                            .overlay(Circle().stroke(Color.orange, lineWidth: 3))
                        Text(i.kindValue.label)
                            .font(.title3.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }

                    if let note = i.note, !note.isEmpty {
                        Text(note)
                            .font(.body)
                            .foregroundStyle(Color(.secondaryLabel))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("Reported \(Self.ago(i.created_at)) by \(i.username ?? "a cyclist")", "Avisado \(Self.ago(i.created_at)) por \(i.username ?? "un ciclista")"))
                        if let n = i.still_there_votes, n > 0 {
                            Text(L("Confirmed by \(n) \(n == 1 ? "person" : "people")", "Confirmado por \(n) \(n == 1 ? "persona" : "personas")"))
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        voteButton(L("Still there", "Sigue ahí"), systemImage: "exclamationmark.triangle.fill",
                                   tint: .orange, selected: i.my_vote == true) { vote(true) }
                        voteButton(L("Already fixed", "Ya se resolvió"), systemImage: "checkmark.circle.fill",
                                   tint: .green, selected: i.my_vote == false) { vote(false) }
                    }
                    .disabled(voting)
                    .padding(.top, 4)
                }
                .padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if (!i.isMine && appState.currentUserId != nil) || appState.isAdmin {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            if !i.isMine {
                                Button(L("Report", "Denunciar"), systemImage: "flag") { reportingIssue = true }
                                if authorId != nil {
                                    Button(L("Report user", "Denunciar usuario"), systemImage: "exclamationmark.bubble") { reportingUser = true }
                                    Button(L("Block user", "Bloquear usuario"), systemImage: "hand.raised", role: .destructive) { confirmBlock = true }
                                }
                            }
                            if appState.isAdmin {
                                Button(L("Delete alert", "Eliminar aviso"), systemImage: "trash", role: .destructive) { confirmAdminDelete = true }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel(L("More options", "Más opciones"))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
            .task {
                guard !issue.isMine, appState.currentUserId != nil else { return }
                authorId = issue.author_id
            }
            .sheet(isPresented: $reportingIssue) {
                RoadIssueReportSheet(issueId: issue.id) { message = $0 }
            }
            .sheet(isPresented: $reportingUser) {
                if let uid = authorId {
                    ReportUserSheet(userId: uid, username: issue.username ?? L("user", "usuario")) { _ in
                        message = L("Thank you. An administrator will review it.", "Gracias. Un administrador lo revisará.")
                    }
                }
            }
            .confirmationDialog(L("Block \(issue.username ?? "user")?", "¿Bloquear a \(issue.username ?? "usuario")?"), isPresented: $confirmBlock,
                                titleVisibility: .visible) {
                Button(L("Block", "Bloquear"), role: .destructive) { block() }
            } message: {
                Text(L("You'll stop being friends, won't appear in each other's searches and won't see each other's rides. You can unblock in your profile.", "Dejarán de ser amigos, no aparecerán en las búsquedas del otro y no verán los paseos del otro. Puedes desbloquear en tu perfil."))
            }
            .confirmationDialog(L("Delete this alert?", "¿Eliminar este aviso?"), isPresented: $confirmAdminDelete, titleVisibility: .visible) {
                Button(L("Delete alert", "Eliminar aviso"), role: .destructive) { adminDelete() }
            } message: {
                Text(L("You're deleting as an administrator.", "Estás eliminando como administrador."))
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") {}
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func voteButton(_ title: String, systemImage: String, tint: Color, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(selected ? tint : tint.opacity(0.55))
    }

    private func vote(_ stillThere: Bool) {
        guard appState.currentUserId != nil else {
            message = L("Sign in to vote.", "Inicia sesión para votar.")
            return
        }
        voting = true
        Task {
            do {
                try await RoadIssueAPI.vote(issue.id, stillThere: stillThere)
                await appState.fetchRoadIssues()
                voting = false
                if !appState.roadIssues.contains(where: { $0.id == issue.id }) {
                    appState.showToast(L("Thanks! The alert was removed from the map.", "¡Gracias! El aviso se quitó del mapa."))
                    dismiss()
                } else {
                    message = stillThere ? L("Thanks for confirming!", "¡Gracias por confirmar!") : L("Thanks! If someone else confirms, the alert comes off the map.", "¡Gracias! Si alguien más confirma, el aviso sale del mapa.")
                }
            } catch {
                voting = false
                message = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
            }
        }
    }

    /// Admin: remove the warning for everyone (admin_resolve_content 'remove').
    private func adminDelete() {
        Task {
            do {
                try await AdminAPI.resolveContent(type: "road_issue", id: issue.id, action: "remove")
                appState.roadIssues.removeAll { $0.id == issue.id }
                if appState.selectedRoadIssue?.id == issue.id { appState.selectedRoadIssue = nil }
                appState.showToast(L("Alert deleted.", "Aviso eliminado."))
                dismiss()
            } catch {
                message = L("Couldn't delete. Try again.", "No se pudo eliminar. Inténtalo de nuevo.")
            }
        }
    }

    private func block() {
        guard let uid = authorId else { return }
        Task {
            do {
                try await ModerationAPI.block(uid)
                await appState.fetchRoadIssues()
                appState.showToast(L("\(issue.username ?? "User") was blocked.", "\(issue.username ?? "Usuario") fue bloqueado."))
                dismiss()
            } catch {
                message = L("Couldn't block. Try again.", "No se pudo bloquear. Inténtalo de nuevo.")
            }
        }
    }

    /// "há N horas" / "há N dias".
    static func ago(_ date: Date) -> String {
        let s = max(0, Date().timeIntervalSince(date))
        let hours = Int(s / 3600)
        if hours < 1 { return L("less than 1 hour ago", "hace menos de 1 hora") }
        if hours < 24 { return L("\(hours) hour\(hours == 1 ? "" : "s") ago", "hace \(hours) hora\(hours == 1 ? "" : "s")") }
        let days = hours / 24
        return L("\(days) day\(days == 1 ? "" : "s") ago", "hace \(days) día\(days == 1 ? "" : "s")")
    }
}

// MARK: - Map annotation

final class RoadIssueAnnotation: NSObject, MKAnnotation {
    let issue: RoadIssue
    var coordinate: CLLocationCoordinate2D { issue.coordinate }
    var title: String? { issue.kindValue.label }
    init(issue: RoadIssue) { self.issue = issue }
}
