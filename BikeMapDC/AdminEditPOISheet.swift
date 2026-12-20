import SwiftUI
import Supabase
import MapKit

//
// Permite que o admin corrija título / descrição e arraste o mapa pra
// realocar o pino antes de aprovar.

struct AdminEditPOISheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    let poi: POI
    let onSaved: (POI) -> Void

    @State private var title:       String
    @State private var description: String
    @State private var coord:       CLLocationCoordinate2D
    @State private var mapPosition: MapCameraPosition
    @State private var saving       = false
    @State private var errorMsg     = ""

    init(appState: AppState, poi: POI, onSaved: @escaping (POI) -> Void) {
        self.appState = appState
        self.poi = poi
        self.onSaved = onSaved
        _title       = State(initialValue: poi.title)
        _description = State(initialValue: poi.description)
        _coord       = State(initialValue: poi.coordinate)
        _mapPosition = State(initialValue: .region(MKCoordinateRegion(
            center: poi.coordinate,
            span: .init(latitudeDelta: 0.004, longitudeDelta: 0.004)
        )))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: "mappin.circle.fill").foregroundStyle(.red)
                        Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ZStack {
                        Map(position: $mapPosition)
                            .onMapCameraChange(frequency: .continuous) { context in
                                coord = context.region.center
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
                    .frame(height: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowInsets(.init(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .padding(.horizontal, -4)

                    Text(L("Drag the map to adjust the pin position.", "Arrastra el mapa para ajustar la posición del pin."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text(L("Location", "Ubicación"))
                }

                Section(L("Place type", "Tipo de lugar")) {
                    Label {
                        Text(poi.poiType.label).foregroundStyle(.primary)
                    } icon: {
                        Text(poi.poiType.emoji)
                    }
                }

                Section(L("Info", "Información")) {
                    TextField(L("Title", "Título"), text: $title)
                    TextField(L("Description", "Descripción"), text: $description, axis: .vertical)
                        .lineLimit(3...8)
                }

                if !errorMsg.isEmpty {
                    Section {
                        Label(errorMsg, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(L("Edit point", "Editar punto"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving { ProgressView() } else {
                            Text(L("Save", "Guardar")).fontWeight(.semibold)
                        }
                    }
                    .disabled(saving || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func save() async {
        let trimmedTitle = title.trimmingCharacters(in: .whitespaces)
        guard !trimmedTitle.isEmpty else {
            errorMsg = L("Title can't be empty.", "El título no puede estar vacío.")
            return
        }
        saving = true; errorMsg = ""
        do {
            try await appState.updatePOIContent(
                poi,
                title: trimmedTitle,
                description: description,
                lat: coord.latitude,
                lng: coord.longitude
            )
            let updated = POI(
                id: poi.id, type: poi.type,
                lat: coord.latitude, lng: coord.longitude,
                title: trimmedTitle, description: description,
                author: poi.author, createdAt: poi.createdAt
            )
            onSaved(updated)
            dismiss()
        } catch {
            errorMsg = L("Couldn't save. Try again.", "No se pudo guardar. Inténtalo de nuevo.")
        }
        saving = false
    }
}
