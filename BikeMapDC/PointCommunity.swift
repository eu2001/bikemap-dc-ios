import Combine
import SwiftUI
import Supabase

// Community features on map points: photos anyone can add, reporting a point
// or a photo, and sharing a point. Database: sql/09_reports_and_point_photos.sql.

// MARK: - Models

struct PoiPhoto: Identifiable, Codable, Equatable {
    let id: UUID
    let poiId: String
    let userId: UUID?
    let url: String
    let path: String
    var status: String

    enum CodingKeys: String, CodingKey {
        case id, url, path, status
        case poiId = "poi_id"
        case userId = "user_id"
    }
}

enum ReportReason: String, CaseIterable, Identifiable {
    // point
    case does_not_exist, wrong_location, wrong_info, duplicate, spam_inappropriate
    // photo
    case photo_inappropriate, photo_private, photo_not_this_place
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .does_not_exist:       return L("The place no longer exists", "El lugar ya no existe")
        case .wrong_location:       return L("It's in the wrong spot on the map", "Está en el lugar equivocado del mapa")
        case .wrong_info:           return L("Wrong info (name, description...)", "Información incorrecta (nombre, descripción...)")
        case .duplicate:            return L("Duplicate place", "Lugar repetido")
        case .spam_inappropriate:   return L("Spam or inappropriate content", "Spam o contenido inapropiado")
        case .photo_inappropriate:  return L("Inappropriate or offensive image", "Imagen inapropiada u ofensiva")
        case .photo_private:        return L("Shows people, license plates or personal data", "Muestra personas, placas o datos personales")
        case .photo_not_this_place: return L("The photo isn't of this place", "La foto no es de este lugar")
        case .other:                return L("Other problem", "Otro problema")
        }
    }

    static let forPoint: [ReportReason] = [.does_not_exist, .wrong_location, .wrong_info,
                                           .duplicate, .spam_inappropriate, .other]
    static let forPhoto: [ReportReason] = [.photo_inappropriate, .photo_private,
                                           .photo_not_this_place, .other]
}

extension POIType {
    /// Restrooms, showers and accidents: no photos (privacy / graphic content).
    /// Must match public.poi_type_allows_photos() in the database.
    var allowsPhotos: Bool {
        !["restroom", "acidente_ferido", "acidente_morte"].contains(rawValue)
    }
}

extension POI {
    /// Text for the share sheet: what and where, plus where to get the app.
    var shareText: String {
        let maps = "https://maps.google.com/?q=\(String(format: "%.6f", lat)),\(String(format: "%.6f", lng))"
        return L("""
        \(poiType.emoji) \(poiType.label): \(title)
        📍 \(maps)

        Seen on BikeMap DC 🚲
        iPhone: https://apps.apple.com/us/app/bikemap-dc/id6769118888
        Android: https://play.google.com/store/apps/details?id=com.bikemap.dc
        """, """
        \(poiType.emoji) \(poiType.label): \(title)
        📍 \(maps)

        Visto en BikeMap DC 🚲
        iPhone: https://apps.apple.com/us/app/bikemap-dc/id6769118888
        Android: https://play.google.com/store/apps/details?id=com.bikemap.dc
        """)
    }
}

enum CommunityError: LocalizedError {
    case notLoggedIn, alreadyReported, failed(String)
    var errorDescription: String? {
        switch self {
        case .notLoggedIn:      return L("Sign in to continue.", "Inicia sesión para continuar.")
        case .alreadyReported:  return L("You've already reported this. Thanks, we'll review it!", "Ya reportaste esto. ¡Gracias, lo revisaremos!")
        case .failed(let msg):  return msg
        }
    }
}

// MARK: - Data

extension AppState {
    func fetchPOIPhotos(poiId: String) async -> [PoiPhoto] {
        do {
            return try await supabase.from("poi_photos")
                .select("id,poi_id,user_id,url,path,status")
                .eq("poi_id", value: poiId)
                .eq("status", value: "visible")
                .order("created_at", ascending: true)
                .execute().value
        } catch {
            print("fetchPOIPhotos: \(error)")
            return []
        }
    }

    /// Uploads to poi-photos/<user id>/<point id>_<time>.jpg and links it to the point.
    func addPOIPhoto(poiId: String, data: Data) async throws -> PoiPhoto {
        guard let userId = currentUserId else { throw CommunityError.notLoggedIn }
        let safeId = poiId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        let path = "\(userId.uuidString.lowercased())/\(safeId)_\(Int(Date().timeIntervalSince1970)).jpg"
        let bucket = supabase.storage.from("poi-photos")
        _ = try await bucket.upload(path, data: data,
                                    options: .init(contentType: "image/jpeg", upsert: false))
        let url = try bucket.getPublicURL(path: path).absoluteString
        struct Row: Encodable { let poi_id, user_id, url, path: String }
        do {
            return try await supabase.from("poi_photos")
                .insert(Row(poi_id: poiId, user_id: userId.uuidString.lowercased(), url: url, path: path),
                        returning: .representation)
                .select("id,poi_id,user_id,url,path,status")
                .single()
                .execute().value
        } catch {
            _ = try? await bucket.remove(paths: [path])   // don't leave an orphan file
            throw error
        }
    }

    /// Own photo, or any photo for admins. The file goes too.
    func deletePOIPhoto(_ photo: PoiPhoto) async throws {
        try await supabase.from("poi_photos").delete().eq("id", value: photo.id).execute()
        _ = try? await supabase.storage.from("poi-photos").remove(paths: [photo.path])
    }

    func reportPOI(poiId: String, photoId: UUID?, reason: ReportReason, details: String) async throws {
        guard let userId = currentUserId else { throw CommunityError.notLoggedIn }
        struct Row: Encodable {
            let poi_id: String
            let photo_id: UUID?
            let reporter_id: UUID
            let reason: String
            let details: String?
        }
        let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await supabase.from("poi_reports")
                .insert(Row(poi_id: poiId, photo_id: photoId, reporter_id: userId,
                            reason: reason.rawValue, details: trimmed.isEmpty ? nil : trimmed))
                .execute()
        } catch let error as PostgrestError where error.code == "23505" {
            throw CommunityError.alreadyReported
        }
    }
}

// MARK: - Report form

struct ReportSheet: View {
    let poi: POI
    var photo: PoiPhoto? = nil
    /// Photo kept inside the description (older theft reports): reported as
    /// a photo problem on the point.
    var legacyPhotoURL: String? = nil
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var reason: ReportReason?
    @State private var details = ""
    @State private var sending = false
    @State private var errorMsg: String?
    /// Shown in the form before it closes: a toast would sit behind the point sheet.
    @State private var doneMessage: String?

    private var isPhoto: Bool { photo != nil || legacyPhotoURL != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(isPhoto ? ReportReason.forPhoto : ReportReason.forPoint) { r in
                        Button {
                            reason = r
                        } label: {
                            HStack {
                                Text(r.label).foregroundStyle(.primary)
                                Spacer()
                                if reason == r {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                } header: {
                    Text(isPhoto ? L("What's wrong with the photo?", "¿Qué tiene de malo la foto?") : L("What's wrong with this place?", "¿Qué tiene de malo este lugar?"))
                } footer: {
                    Text(isPhoto
                         ? L("The team will review it. Photos reported by several people are taken down right away.", "El equipo lo revisará. Las fotos denunciadas por varias personas se retiran de inmediato.")
                         : L("The team will review it and fix the map.", "El equipo lo revisará y corregirá el mapa."))
                }

                Section(reason == .other ? L("Tell us what happened *", "Cuéntanos qué pasó *") : L("Details (optional)", "Detalles (opcional)")) {
                    TextField(isPhoto ? L("E.g., the photo shows a car's license plate", "Ej.: la foto muestra la placa de un auto")
                                      : L("E.g., the bike rack was removed in 2025", "Ej.: el biciestacionamiento fue retirado en 2025"),
                              text: $details, axis: .vertical)
                        .lineLimit(2...5)
                }

                if let errorMsg {
                    Section { Label(errorMsg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                }

                Section {
                    Button {
                        Task { await send() }
                    } label: {
                        HStack {
                            Text(sending ? L("Sending...", "Enviando...") : L("Send", "Enviar")).fontWeight(.semibold)
                            if sending { Spacer(); ProgressView() }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(!canSend)
                }
            }
            .overlay {
                if let doneMessage {
                    VStack(spacing: 14) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 60)).foregroundStyle(.green)
                        Text(doneMessage).font(.headline).multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle(isPhoto ? L("Report photo", "Denunciar foto") : L("Report a problem", "Reportar un problema"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button(L("Cancel", "Cancelar")) { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func finish(_ message: String) async {
        withAnimation { doneMessage = message }
        try? await Task.sleep(for: .seconds(1.8))
        dismiss()
    }

    private var canSend: Bool {
        guard let reason, !sending else { return false }
        return reason != .other || !details.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func send() async {
        guard let reason else { return }
        sending = true
        defer { sending = false }
        var text = details
        if let legacyPhotoURL { text = L("[Photo in description: \(legacyPhotoURL)] ", "[Foto en la descripción: \(legacyPhotoURL)] ") + text }
        do {
            try await appState.reportPOI(poiId: poi.id, photoId: photo?.id, reason: reason, details: text)
            await finish(L("Thanks! Your report was sent.\nThe team will review it.", "¡Gracias! Tu denuncia fue enviada.\nEl equipo la revisará."))
        } catch let e as CommunityError {
            if case .alreadyReported = e { await finish(e.localizedDescription) }
            else { errorMsg = e.localizedDescription }
        } catch {
            print("reportPOI: \(error)")
            errorMsg = L("Couldn't send. Check your internet and try again.", "No se pudo enviar. Revisa tu internet e inténtalo de nuevo.")
        }
    }
}

// MARK: - Photos on a point

/// Photo state for one point. The windows it opens (picker, viewer, report,
/// delete) hang off the whole screen via `.poiPhotoWindows`: opened from
/// inside a list section, SwiftUI closes the point sheet instead.
@MainActor
final class POIPhotosModel: ObservableObject {
    @Published var photos: [PoiPhoto] = []
    @Published var loaded = false
    @Published var showPicker = false
    @Published var uploading = false
    @Published var reporting: PoiPhoto?
    @Published var viewing: PoiPhoto?
    @Published var deleting: PoiPhoto?
    @Published var errorMessage: String?

    func load(poiId: String, appState: AppState) async {
        photos = await appState.fetchPOIPhotos(poiId: poiId)
        loaded = true
    }

    func canDelete(_ photo: PoiPhoto, appState: AppState) -> Bool {
        appState.isAdmin || (photo.userId != nil && photo.userId == appState.currentUserId)
    }

    func upload(_ data: Data, poiId: String, appState: AppState) async {
        uploading = true
        defer { uploading = false }
        do {
            let photo = try await appState.addPOIPhoto(poiId: poiId, data: data)
            photos.append(photo)
        } catch {
            print("addPOIPhoto: \(error)")
            errorMessage = L("Couldn't upload the photo. Check your internet and try again.", "No se pudo subir la foto. Revisa tu internet e inténtalo de nuevo.")
        }
    }

    func delete(_ photo: PoiPhoto, appState: AppState) async {
        do {
            try await appState.deletePOIPhoto(photo)
            photos.removeAll { $0.id == photo.id }
        } catch {
            errorMessage = L("Couldn't delete the photo.", "No se pudo eliminar la foto.")
        }
    }
}

struct POIPhotosSection: View {
    let poi: POI
    @ObservedObject var appState: AppState
    @ObservedObject var model: POIPhotosModel

    var body: some View {
        Section {
            if !model.photos.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(model.photos) { photo in
                            thumbnail(photo)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }
            if poi.poiType.allowsPhotos {
                Button {
                    if appState.currentUserId == nil {
                        model.errorMessage = L("Sign in to add photos.", "Inicia sesión para agregar fotos.")
                    } else {
                        model.showPicker = true
                    }
                } label: {
                    HStack {
                        Label(model.photos.isEmpty ? L("Add the first photo", "Agrega la primera foto") : L("Add photo", "Agregar foto"),
                              systemImage: "camera")
                        if model.uploading { Spacer(); ProgressView() }
                    }
                }
                .disabled(model.uploading)
            }
        } header: {
            Text(L("Photos", "Fotos"))
        } footer: {
            if poi.poiType.allowsPhotos && model.photos.isEmpty && model.loaded {
                Text(L("Help other cyclists recognize the place.", "Ayuda a otros ciclistas a reconocer el lugar."))
            }
        }
    }

    private func thumbnail(_ photo: PoiPhoto) -> some View {
        AsyncImage(url: URL(string: photo.url)) { phase in
            switch phase {
            case .success(let img): img.resizable().scaledToFill()
            case .failure: Image(systemName: "photo").foregroundStyle(.secondary)
            default: ProgressView()
            }
        }
        .frame(width: 200, height: 150)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { model.viewing = photo }
        .overlay(alignment: .topTrailing) {
            Menu {
                Button { model.reporting = photo } label: { Label(L("Report photo", "Denunciar foto"), systemImage: "flag") }
                if model.canDelete(photo, appState: appState) {
                    Button(role: .destructive) { model.deleting = photo } label: { Label(L("Delete photo", "Eliminar foto"), systemImage: "trash") }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(.black.opacity(0.55), in: Circle())
                    .padding(6)
            }
            .accessibilityLabel(L("Photo options", "Opciones de la foto"))
        }
    }
}

extension View {
    /// Attach to the point screen (not to a list row), see POIPhotosModel.
    func poiPhotoWindows(poi: POI, appState: AppState, model: POIPhotosModel) -> some View {
        self
            .task(id: poi.id) { await model.load(poiId: poi.id, appState: appState) }
            .profilePhotoPicker(isPresented: Binding(get: { model.showPicker }, set: { model.showPicker = $0 }),
                                title: L("Place photo", "Foto del lugar"), maxDimension: 1600,
                                crop: .landscape, rules: CommunityPhotoRules.text) { data in
                Task { await model.upload(data, poiId: poi.id, appState: appState) }
            }
            .sheet(item: Binding(get: { model.reporting }, set: { model.reporting = $0 })) { photo in
                ReportSheet(poi: poi, photo: photo, appState: appState)
            }
            .fullScreenCover(item: Binding(get: { model.viewing }, set: { model.viewing = $0 })) { photo in
                PhotoViewer(photo: photo, canDelete: model.canDelete(photo, appState: appState),
                            onReport: {
                                model.viewing = nil
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.reporting = photo }
                            },
                            onDelete: {
                                model.viewing = nil
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.deleting = photo }
                            })
            }
            .confirmationDialog(L("Delete this photo?", "¿Eliminar esta foto?"),
                                isPresented: Binding(get: { model.deleting != nil },
                                                     set: { if !$0 { model.deleting = nil } }),
                                titleVisibility: .visible, presenting: model.deleting) { photo in
                Button(L("Delete photo", "Eliminar foto"), role: .destructive) { Task { await model.delete(photo, appState: appState) } }
                Button(L("Cancel", "Cancelar"), role: .cancel) {}
            }
            .alert(L("Notice", "Aviso"), isPresented: Binding(get: { model.errorMessage != nil },
                                                 set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
    }
}

/// Full-screen photo with report / delete.
private struct PhotoViewer: View {
    let photo: PoiPhoto
    let canDelete: Bool
    var onReport: () -> Void
    var onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            AsyncImage(url: URL(string: photo.url)) { phase in
                if case .success(let img) = phase { img.resizable().scaledToFit() }
                else { ProgressView().tint(.white) }
            }
        }
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.white.opacity(0.15), in: Circle())
                }
                .accessibilityLabel(L("Close", "Cerrar"))
                Spacer()
                Menu {
                    Button { onReport() } label: { Label(L("Report photo", "Denunciar foto"), systemImage: "flag") }
                    if canDelete {
                        Button(role: .destructive) { onDelete() } label: { Label(L("Delete photo", "Eliminar foto"), systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.headline).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(.white.opacity(0.15), in: Circle())
                }
                .accessibilityLabel(L("Photo options", "Opciones de la foto"))
            }
            .padding(.horizontal)
        }
    }
}

// MARK: - Admin: reports

struct AdminReportRow: Decodable, Identifiable {
    struct ReportedPOI: Decodable {
        let id: String
        let title: String
        let type: String
        var author_id: UUID? = nil
        var author_username: String? = nil
    }
    struct ReportedPhoto: Decodable {
        let id: UUID
        let url: String
        let path: String
        let status: String
        let userId: UUID?
        enum CodingKeys: String, CodingKey { case id, url, path, status; case userId = "user_id" }
    }
    let id: UUID
    let reason: String
    let details: String?
    let createdAt: String
    let pois: ReportedPOI
    let poiPhotos: ReportedPhoto?

    enum CodingKeys: String, CodingKey {
        case id, reason, details, pois
        case createdAt = "created_at"
        case poiPhotos = "poi_photos"
    }

    var reasonLabel: String { ReportReason(rawValue: reason)?.label ?? reason }
}

extension AppState {
    func fetchOpenReports() async -> [AdminReportRow] {
        do {
            return try await supabase.from("poi_reports")
                .select("id,reason,details,created_at,pois!poi_reports_poi_id_fkey!inner(id,title,type,author_id,author_username),poi_photos!poi_reports_photo_id_fkey(id,url,path,status,user_id)")
                .filter("resolved_at", operator: "is", value: "null")
                .order("created_at", ascending: false)
                .execute().value
        } catch {
            print("fetchOpenReports: \(error)")
            return []
        }
    }

    /// Closes every open report about the same point (pointOnly) or photo.
    func resolveReports(poiId: String, photoId: UUID?) async throws {
        struct Patch: Encodable { let resolved_at: String; let resolved_by: UUID? }
        var q = try supabase.from("poi_reports")
            .update(Patch(resolved_at: ISO8601DateFormatter().string(from: Date()), resolved_by: currentUserId))
            .eq("poi_id", value: poiId)
            .filter("resolved_at", operator: "is", value: "null")
        if let photoId { q = q.eq("photo_id", value: photoId) }
        else { q = q.filter("photo_id", operator: "is", value: "null") }
        try await q.execute()
    }

    func setPOIPhotoVisible(_ photoId: UUID) async throws {
        try await supabase.from("poi_photos").update(["status": "visible"]).eq("id", value: photoId).execute()
    }
}

struct AdminReportsView: View {
    @ObservedObject var appState: AppState
    @State private var reports: [AdminReportRow] = []
    @State private var loading = true
    @State private var busy: UUID?

    @State private var deletingPoint: AdminReportRow?
    @State private var messaging: AdminChatTarget?

    /// Opened from the admin panel's navigation stack.
    var body: some View {
        Group {
            if loading {
                ProgressView(L("Loading reports...", "Cargando denuncias...")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if reports.isEmpty {
                ContentUnavailableView(L("No reports", "Sin denuncias"), systemImage: "checkmark.seal",
                                       description: Text(L("All good here.", "Todo en orden por aquí.")))
            } else {
                List(reports) { r in row(r) }
            }
        }
        .navigationTitle(L("Reports", "Denuncias"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
        .navigationDestination(item: $messaging) { AdminChatView(target: $0) }
        .confirmationDialog(L("Delete this place from the map?", "¿Eliminar este lugar del mapa?"),
                            isPresented: Binding(get: { deletingPoint != nil }, set: { if !$0 { deletingPoint = nil } }),
                            titleVisibility: .visible, presenting: deletingPoint) { r in
            Button(L("Delete point", "Eliminar punto"), role: .destructive) {
                act(r) {
                    let poi = appState.pois.first(where: { $0.id == r.pois.id })
                        ?? POI(id: r.pois.id, type: r.pois.type, lat: 0, lng: 0,
                               title: r.pois.title, description: "", author: "", createdAt: nil)
                    try await appState.adminDeletePOI(poi)   // its reports go with it
                }
            }
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
        } message: { _ in
            Text(L("Removes the place for all users. This can't be undone.", "Elimina el lugar para todos los usuarios. No se puede deshacer."))
        }
    }

    @ViewBuilder
    private func row(_ r: AdminReportRow) -> some View {
        let type = POIType(rawValue: r.pois.type) ?? .secure_parking
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(type.emoji)
                Text(r.pois.title).font(.headline).lineLimit(2)
            }
            Label(r.poiPhotos == nil ? L("Place: \(r.reasonLabel)", "Lugar: \(r.reasonLabel)") : L("Photo: \(r.reasonLabel)", "Foto: \(r.reasonLabel)"),
                  systemImage: r.poiPhotos == nil ? "mappin.and.ellipse" : "photo")
                .font(.subheadline).foregroundStyle(.orange)
            if let d = r.details, !d.isEmpty {
                Text(d).font(.subheadline).foregroundStyle(.secondary)
            }
            if let photo = r.poiPhotos {
                AsyncImage(url: URL(string: photo.url)) { phase in
                    if case .success(let img) = phase { img.resizable().scaledToFit() } else { ProgressView() }
                }
                .frame(maxHeight: 180)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                if photo.status == "hidden" {
                    Text(L("Automatically hidden (3+ reports)", "Oculto automáticamente (3+ denuncias)")).font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                if let photo = r.poiPhotos {
                    Button(L("Keep photo", "Conservar foto")) {
                        act(r) {
                            try await appState.setPOIPhotoVisible(photo.id)
                            try await appState.resolveReports(poiId: r.pois.id, photoId: photo.id)
                        }
                    }
                    .buttonStyle(.bordered)
                    Button(L("Delete photo", "Eliminar foto"), role: .destructive) {
                        act(r) {
                            try await appState.deletePOIPhoto(PoiPhoto(id: photo.id, poiId: r.pois.id, userId: photo.userId,
                                                                      url: photo.url, path: photo.path, status: photo.status))
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button(L("Resolved", "Resuelta")) {
                        act(r) { try await appState.resolveReports(poiId: r.pois.id, photoId: nil) }
                    }
                    .buttonStyle(.bordered)
                    Button(L("Delete point", "Eliminar punto"), role: .destructive) { deletingPoint = r }
                        .buttonStyle(.borderedProminent).tint(.red)
                }
                if busy == r.id { ProgressView() }
            }
            // Photo report → the photo's author; point report → the point's author.
            if let authorId = r.poiPhotos?.userId ?? (r.poiPhotos == nil ? r.pois.author_id : nil) {
                Button {
                    messaging = AdminChatTarget(userId: authorId,
                                                username: r.poiPhotos == nil ? (r.pois.author_username ?? L("the author", "el autor")) : L("the photo's author", "el autor de la foto"),
                                                context: L("Place: \(r.pois.title)", "Lugar: \(r.pois.title)"))
                } label: {
                    Label(L("Message the author", "Enviar mensaje al autor"), systemImage: "envelope").font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private func act(_ r: AdminReportRow, _ work: @escaping () async throws -> Void) {
        Task {
            busy = r.id
            do { try await work(); await reload() }
            catch { appState.showToast(L("❌ Couldn't finish.", "❌ No se pudo completar.")) }
            busy = nil
        }
    }

    private func reload() async {
        reports = await appState.fetchOpenReports()
        loading = false
    }
}
