import SwiftUI
import MapKit
import Supabase

// MARK: - Painel do Administrador
//
// Lista pontos com status="pending" submetidos pelos usuários. Cada cartão
// mostra os detalhes do ponto e dois botões: Aprovar (publica o ponto no mapa)
// e Rejeitar (com confirmação — exclui permanentemente).

struct AdminView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var pendingPOIs: [POI] = []
    @State private var loading      = true
    @State private var processingId: String? = nil
    @State private var processingKind: ProcessKind? = nil
    @State private var rejectingPOI: POI? = nil
    @State private var editingPOI: POI? = nil
    /// author_id per pending point (for "Enviar mensagem ao autor").
    @State private var authorIds: [String: UUID] = [:]
    @State private var messaging: AdminChatTarget? = nil

    private enum ProcessKind { case approve, reject }

    // Photos in a community-alert submission are embedded in the description
    // as a "🖼️ <url>" line. These helpers pull the URL out and strip it from
    // the text so it doesn't show as raw text alongside the rendered image.
    private static let photoRegex = try! NSRegularExpression(pattern: "🖼️\\s*(https?://\\S+)")
    private static func extractPhotoURL(_ text: String) -> URL? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = photoRegex.firstMatch(in: text, range: range),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return URL(string: String(text[r]))
    }
    private static func stripPhotoURL(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return photoRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView(L("Loading pending points...", "Cargando puntos pendientes..."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if pendingPOIs.isEmpty {
                    emptyState
                } else {
                    List {
                        Section(L("\(pendingPOIs.count) point(s) awaiting review", "\(pendingPOIs.count) punto(s) esperando revisión")) {
                            ForEach(pendingPOIs) { poi in
                                poiCard(poi)
                            }
                        }
                    }
                }
            }
            .navigationTitle(L("Admin panel", "Panel de admin"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(loading || processingId != nil)
                }
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        AdminReportsView(appState: appState)
                    } label: {
                        Label(L("Reports", "Denuncias"), systemImage: "flag")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
            .navigationDestination(item: $messaging) { AdminChatView(target: $0) }
            .sheet(item: $editingPOI) { poi in
                AdminEditPOISheet(appState: appState, poi: poi) { updated in
                    if let idx = pendingPOIs.firstIndex(where: { $0.id == updated.id }) {
                        pendingPOIs[idx] = updated
                    }
                }
            }
            .task { await reload() }
            .confirmationDialog(
                L("Reject this point?", "¿Rechazar este punto?"),
                isPresented: Binding(
                    get: { rejectingPOI != nil },
                    set: { if !$0 { rejectingPOI = nil } }
                ),
                titleVisibility: .visible,
                presenting: rejectingPOI
            ) { poi in
                Button(L("Reject and delete", "Rechazar y eliminar"), role: .destructive) {
                    rejectingPOI = nil
                    Task { await reject(poi) }
                }
                Button(L("Cancel", "Cancelar"), role: .cancel) {
                    rejectingPOI = nil
                }
            } message: { _ in
                Text(L("Permanently removes the point. It won't show on the map or count toward the user's leaderboard.", "Elimina el punto de forma permanente. No aparecerá en el mapa ni contará para el ranking del usuario."))
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56))
                .foregroundStyle(.green)
            Text(L("No pending points", "Sin puntos pendientes"))
                .font(.headline)
            Text(L("All points have been reviewed.", "Todos los puntos fueron revisados."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - POI card

    @ViewBuilder
    private func poiCard(_ poi: POI) -> some View {
        VStack(alignment: .leading, spacing: 10) {

            // Header — type icon + title + date
            HStack(spacing: 10) {
                Text(poi.poiType.emoji)
                    .font(.title2)
                    .frame(width: 40, height: 40)
                    .background(Color(poi.poiType.uiColor).opacity(0.15),
                                in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 2) {
                    Text(poi.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(poi.poiType.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let date = poi.createdAt {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: .app)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
            }

            // Mini map showing exactly where the point was placed. Admin can
            // pan/zoom freely; the marker stays anchored to the submitted
            // coordinate (it's a static annotation, not a draggable pin).
            Map(initialPosition: .region(MKCoordinateRegion(
                center: poi.coordinate,
                latitudinalMeters: 100, longitudinalMeters: 100
            ))) {
                Marker(poi.title, coordinate: poi.coordinate)
                    .tint(Color(poi.poiType.uiColor))
            }
            .mapStyle(.standard(elevation: .flat))
            .frame(height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            // Photo preview (community-alert submissions embed a 🖼️ URL line)
            if let photoURL = Self.extractPhotoURL(poi.description) {
                AsyncImage(url: photoURL) { phase in
                    switch phase {
                    case .empty:
                        ZStack {
                            Color(.systemGray6)
                            ProgressView()
                        }
                    case .success(let img):
                        img.resizable().scaledToFill()
                    case .failure:
                        ZStack {
                            Color(.systemGray6)
                            Image(systemName: "photo.badge.exclamationmark")
                                .foregroundStyle(.secondary)
                        }
                    @unknown default:
                        EmptyView()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            PendingPhotos(appState: appState, poiId: poi.id)

            // Description (with photo URL stripped so it doesn't show twice)
            let descText = Self.stripPhotoURL(poi.description)
            if !descText.isEmpty {
                Text(descText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Author + coordinates
            HStack(spacing: 4) {
                Text(L("Submitted by: \(poi.author)", "Enviado por: \(poi.author)"))
                Spacer()
                Text(String(format: "%.5f, %.5f", poi.lat, poi.lng))
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)

            if let authorId = authorIds[poi.id] {
                Button {
                    messaging = AdminChatTarget(userId: authorId, username: poi.author, context: L("Place: \(poi.title)", "Lugar: \(poi.title)"))
                } label: {
                    Label(L("Message the author", "Enviar mensaje al autor"), systemImage: "envelope")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .disabled(processingId != nil)
            }

            // Edit button (full width, above approve/reject)
            Button {
                editingPOI = poi
            } label: {
                Label(L("Edit before approving", "Editar antes de aprobar"), systemImage: "pencil.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.blue)
            }
            .buttonStyle(.borderless)
            .disabled(processingId != nil)

            // Action buttons — `.borderless` so SwiftUI treats each Button as
            // its own tap target. Without this, a List row with multiple
            // Buttons routes any tap to the first one (Rejeitar).
            HStack(spacing: 10) {
                Button {
                    rejectingPOI = poi
                } label: {
                    if processingId == poi.id && processingKind == .reject {
                        ProgressView()
                            .tint(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Label(L("Reject", "Rechazar"), systemImage: "xmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.red)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(processingId != nil)

                Button {
                    Task { await approve(poi) }
                } label: {
                    if processingId == poi.id && processingKind == .approve {
                        ProgressView()
                            .tint(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
                    } else {
                        Label(L("Approve", "Aprobar"), systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(processingId != nil)
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Actions

    private func reload() async {
        loading = true
        let rows = await appState.fetchPendingPOIs()
        struct AuthorRow: Decodable { let id: String; let author_id: UUID? }
        let authors: [AuthorRow] = (try? await supabase.from("pois").select("id,author_id")
            .eq("status", value: "pending").execute().value) ?? []
        await MainActor.run {
            self.pendingPOIs = rows
            self.authorIds = Dictionary(authors.compactMap { r in r.author_id.map { (r.id, $0) } },
                                        uniquingKeysWith: { a, _ in a })
            self.loading = false
        }
    }

    private func approve(_ poi: POI) async {
        processingId = poi.id
        processingKind = .approve
        do {
            try await appState.approvePOI(poi)
            await MainActor.run {
                pendingPOIs.removeAll { $0.id == poi.id }
            }
        } catch {
            appState.showToast(L("❌ Error approving. Try again.", "❌ Error al aprobar. Inténtalo de nuevo."))
        }
        processingId = nil
        processingKind = nil
    }

    private func reject(_ poi: POI) async {
        processingId = poi.id
        processingKind = .reject
        do {
            try await appState.rejectPOI(poi)
            await MainActor.run {
                pendingPOIs.removeAll { $0.id == poi.id }
            }
        } catch {
            appState.showToast(L("❌ Error rejecting. Try again.", "❌ Error al rechazar. Inténtalo de nuevo."))
        }
        processingId = nil
        processingKind = nil
    }
}

/// Photos sent with a point that is waiting for approval (poi_photos).
private struct PendingPhotos: View {
    @ObservedObject var appState: AppState
    let poiId: String
    @State private var photos: [PoiPhoto] = []

    var body: some View {
        VStack(spacing: 8) {
            ForEach(photos) { p in
                AsyncImage(url: URL(string: p.url)) { $0.resizable().scaledToFit() }
                    placeholder: { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(L("Photo uploaded", "Foto subida"))
            }
        }
        .task { photos = await appState.fetchPOIPhotos(poiId: poiId) }
    }
}
