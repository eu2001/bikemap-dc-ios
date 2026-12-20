import SwiftUI
import MapKit

struct AddPointView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedType: POIType = .secure_parking

    // Coordenada ao vivo — o usuário pode ajustar arrastando o mini-mapa.
    @State private var pinCoordinate: CLLocationCoordinate2D
    @State private var mapPosition:    MapCameraPosition
    @State private var title       = ""
    @State private var description = ""
    @State private var outOfBounds = false

    // Optional photo: camera, gallery or Files. Saved in poi_photos after the
    // point is created (not on restrooms, showers or accidents).
    @State private var photoData: Data? = nil
    @State private var showPhotoMenu = false
    @State private var photoUploading = false
    @State private var submitting = false

    init(appState: AppState) {
        self.appState = appState
        // Fallback pro centro de São Paulo se nenhuma localização
        // tiver sido pré-selecionada (caso o usuário abra direto pelo menu).
        let initial = appState.pendingAddCoordinate
            ?? DCBounds.center
        _pinCoordinate = State(initialValue: initial)
        _mapPosition   = State(initialValue: .region(MKCoordinateRegion(
            center: initial,
            // Zoom apertado (~100m × 100m) pra precisão na hora de posicionar o pino.
            latitudinalMeters: 100, longitudinalMeters: 100
        )))
        _selectedType  = State(initialValue: appState.pendingPOIType ?? .secure_parking)
    }

    // Type is always pre-selected before AddPointView opens
    private var generalTypes: [POIType] {
        POIType.allCases.filter { $0.canContribute && $0 != .furto && $0 != .acidente_ferido }
    }

    var body: some View {
        NavigationStack {
            Form {

                Section {
                    // Coordenada ao vivo
                    HStack {
                        Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
                        Text(String(format: "%.5f, %.5f", pinCoordinate.latitude, pinCoordinate.longitude))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if outOfBounds {
                        Label(DCBounds.outOfBoundsMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Text(L("Drag the new place to the exact spot", "Arrastra el nuevo lugar a la ubicación exacta"))
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)

                    // Mini-mapa interativo: arraste para posicionar o pino.
                    ZStack {
                        Map(position: $mapPosition)
                            .mapStyle(.standard(elevation: .flat))
                            .onMapCameraChange(frequency: .continuous) { context in
                                pinCoordinate = context.region.center
                                outOfBounds   = !DCBounds.contains(pinCoordinate)
                            }

                        // Pino fixo no centro — a ponta marca o centro do mapa.
                        VStack(spacing: 0) {
                            Image(systemName: "mappin")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.red)
                                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                            // Espaçador abaixo pra ancorar a ponta do pino no centro.
                            Spacer().frame(height: 30)
                        }
                        .allowsHitTesting(false)

                        // Mira sutil pra deixar claro onde a ponta cai.
                        Circle()
                            .stroke(Color.red.opacity(0.4), lineWidth: 1)
                            .frame(width: 6, height: 6)
                            .allowsHitTesting(false)
                    }
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(.init(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .padding(.horizontal, -4)

                } header: {
                    Text(L("Selected location", "Ubicación seleccionada"))
                }

                Section(L("Place type", "Tipo de lugar")) {
                    Label {
                        Text(selectedType.label).foregroundStyle(.primary)
                    } icon: {
                        Text(selectedType.emoji)
                    }
                }

                Section(L("Info", "Información")) {
                    TextField(L("Title *", "Título *"), text: $title)
                    TextField(L("Description (optional)", "Descripción (opcional)"), text: $description, axis: .vertical)
                        .lineLimit(3...6)
                }

                if selectedType.allowsPhotos {
                Section {
                    if let data = photoData, let uiImg = UIImage(data: data) {
                        Image(uiImage: uiImg)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: 180)
                            .clipped()
                            .cornerRadius(8)
                            .listRowInsets(.init(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                    HStack {
                        Button {
                            showPhotoMenu = true
                        } label: {
                            Label(photoData == nil ? L("Add photo", "Agregar foto") : L("Change photo", "Cambiar foto"),
                                  systemImage: "camera.on.rectangle")
                        }
                        .buttonStyle(.borderless)
                        if photoData != nil {
                            Spacer()
                            Button(role: .destructive) {
                                photoData = nil
                            } label: {
                                Label(L("Remove", "Quitar"), systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                        }
                    }
                } header: {
                    Text(L("Photo (optional)", "Foto (opcional)"))
                } footer: {
                    Text(L("A photo helps other riders recognize the spot.", "Una foto ayuda a otros ciclistas a reconocer el lugar."))
                }
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            Text(selectedType.emoji)
                            Text(submitting ? L("Sending...", "Enviando...") : L("Add \(selectedType.label)", "Agregar \(selectedType.label)"))
                                .fontWeight(.semibold)
                            if submitting || photoUploading {
                                Spacer()
                                ProgressView()
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(
                        submitting
                        || title.trimmingCharacters(in: .whitespaces).isEmpty
                        || outOfBounds
                    )
                }
            }
            .profilePhotoPicker(isPresented: $showPhotoMenu, title: L("Place photo", "Foto del lugar"), maxDimension: 1600,
                                crop: .landscape, rules: CommunityPhotoRules.text) { data in
                photoData = data
            }
            .navigationTitle(L("New place", "Nuevo lugar"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func submit() async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespaces)
        guard !trimmedTitle.isEmpty else { return }
        guard DCBounds.contains(pinCoordinate) else { outOfBounds = true; return }

        submitting = true
        defer { submitting = false }

        appState.addPOI(
            type: selectedType,
            coordinate: pinCoordinate,
            title: trimmedTitle,
            description: description.trimmingCharacters(in: .whitespaces),
            photo: selectedType.allowsPhotos ? photoData : nil
        )
        appState.pendingAddCoordinate = nil
        appState.pendingPOIType = nil
        dismiss()
    }
}
