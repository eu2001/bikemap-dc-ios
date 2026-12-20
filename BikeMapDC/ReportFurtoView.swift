import SwiftUI
import MapKit

/// Simple theft report: where and when it happened, plus an optional note.
/// It waits for an admin before it shows on the map, and nobody is alerted
/// (2026-12-17; see sql/19_privacy_and_furto_reports.sql).
struct ReportFurtoView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var incidentDate = Date()
    @State private var note         = ""
    @State private var loading      = false
    @State private var outOfBounds  = false
    // Optional photo of the bike (poi_photos): new, or the one in "Minhas bikes".
    @State private var photoData: Data?
    @State private var showPhotoMenu = false
    @State private var loadingBikeId: UUID?
    @State private var photoError    = false

    private var bikesWithPhoto: [BikeRow] { appState.bikes.filter { !($0.imageUrl ?? "").isEmpty } }

    // Live pin coordinate — dragging the mini map updates it.
    @State private var pinCoordinate: CLLocationCoordinate2D
    @State private var mapPosition:    MapCameraPosition

    init(appState: AppState) {
        self.appState = appState
        let initial = appState.pendingAddCoordinate
            ?? DCBounds.center
        _pinCoordinate = State(initialValue: initial)
        _mapPosition   = State(initialValue: .region(MKCoordinateRegion(
            center: initial,
            span: .init(latitudeDelta: 0.004, longitudeDelta: 0.004)
        )))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if outOfBounds {
                        Label(DCBounds.outOfBoundsMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    Text(L("Drag the map to where the bike was last seen", "Arrastra el mapa hasta donde se vio la bici por última vez"))
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)

                    ZStack {
                        Map(position: $mapPosition)
                            .mapStyle(.standard(elevation: .flat))
                            .onMapCameraChange(frequency: .continuous) { context in
                                pinCoordinate = context.region.center
                                outOfBounds   = !DCBounds.contains(pinCoordinate)
                            }
                        VStack(spacing: 0) {
                            Image(systemName: "mappin")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.red)
                                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                            Spacer().frame(height: 30)
                        }
                        .allowsHitTesting(false)
                    }
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(.init(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .padding(.horizontal, -4)
                } header: {
                    Text(L("Where it happened", "Dónde ocurrió"))
                }

                Section(L("When", "Cuándo")) {
                    DatePicker(L("Date and time", "Fecha y hora"),
                               selection: $incidentDate,
                               in: ...Date(),
                               displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.compact)
                }

                Section {
                    TextField(L("E.g., they took the bike locked to a pole, at night.", "Ej.: se llevaron la bici amarrada al poste, de noche."),
                              text: $note, axis: .vertical)
                        .lineLimit(3...6)
                } header: {
                    Text(L("What happened (optional)", "Qué pasó (opcional)"))
                } footer: {
                    Text(L("Don't include phone numbers, addresses or other personal details.", "No incluyas teléfono, dirección ni otros datos personales."))
                }

                photoSection

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        Group {
                            if loading { ProgressView() } else { Text(L("Send report", "Enviar reporte")).fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(loading || outOfBounds)
                } footer: {
                    Text(L("An admin reviews the report and photo before they appear on the map.", "Un administrador revisa el reporte y la foto antes de que aparezcan en el mapa."))
                }
            }
            .navigationTitle(L("Report theft", "Reportar robo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) {
                        appState.pendingAddCoordinate = nil
                        appState.pendingPOIType = nil
                        dismiss()
                    }
                }
            }
        }
        .task { await appState.fetchBikes() }
        .profilePhotoPicker(isPresented: $showPhotoMenu, title: L("Bike photo", "Foto de la bici"), maxDimension: 1600,
                            crop: .landscape, rules: CommunityPhotoRules.text) { photoData = $0 }
        .alert(L("Couldn't load the photo. Try again.", "No se pudo cargar la foto. Inténtalo de nuevo."), isPresented: $photoError) { Button("OK") {} }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var photoSection: some View {
        Section {
            if let data = photoData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(L("Bike photo", "Foto de la bici"))
            }
            HStack {
                Button { showPhotoMenu = true } label: {
                    Label(photoData == nil ? L("Add bike photo", "Agregar foto de la bici") : L("Change photo", "Cambiar foto"),
                          systemImage: "camera.on.rectangle")
                }
                .buttonStyle(.borderless)
                if photoData != nil {
                    Spacer()
                    Button(role: .destructive) { photoData = nil } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L("Remove photo", "Quitar foto"))
                }
            }
            if !bikesWithPhoto.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Or use a photo of one of your bikes:", "O usa la foto de una de tus bicis:")).font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(bikesWithPhoto) { bike in
                                Button { Task { await usePhoto(of: bike) } } label: {
                                    VStack(spacing: 4) {
                                        AsyncImage(url: URL(string: bike.imageUrl ?? "")) { $0.resizable().scaledToFill() }
                                            placeholder: { Color(.systemGray5) }
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay { if loadingBikeId == bike.id { ProgressView() } }
                                        Text(bike.nickname).font(.caption).lineLimit(1).frame(width: 76)
                                            .foregroundStyle(Color(.label))
                                    }
                                }
                                .buttonStyle(.borderless)
                                .disabled(loadingBikeId != nil)
                            }
                        }
                    }
                }
            }
        } header: {
            Text(L("Bike photo (optional)", "Foto de la bici (opcional)"))
        } footer: {
            Text(L("A photo helps other cyclists recognize the bike. Don't show people or personal details.", "La foto ayuda a otros ciclistas a reconocer la bici. No muestres personas ni datos personales."))
        }
    }

    /// Copies the saved bike's photo into the report (max 1600 px, JPEG).
    private func usePhoto(of bike: BikeRow) async {
        guard let url = URL(string: bike.imageUrl ?? "") else { return }
        loadingBikeId = bike.id
        defer { loadingBikeId = nil }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else { photoError = true; return }
        let scale = min(1, 1600 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        photoData = UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .jpegData(compressionQuality: 0.85)
    }

    private func submit() async {
        let coord = pinCoordinate
        guard DCBounds.contains(coord) else { outOfBounds = true; return }
        loading = true
        defer { loading = false }

        let formatter = DateFormatter()
        formatter.locale = Locale.app
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        var text = "📅 \(formatter.string(from: incidentDate))"
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { text += "\n📝 \(trimmed)" }

        appState.addPOI(
            type: .furto,
            coordinate: coord,
            title: L("Missing bike", "Bici desaparecida"),
            description: text,
            incidentAt: incidentDate,
            photo: photoData
        )
        appState.pendingAddCoordinate = nil
        appState.pendingPOIType = nil
        dismiss()
    }
}
