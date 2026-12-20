import SwiftUI
import PhotosUI

struct BikeFormView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    /// Pass nil for a new bike, or an existing BikeRow to edit
    var existing: BikeRow?

    @State private var nickname     = ""
    @State private var brand        = ""
    @State private var color        = ""
    @State private var aro          = ""
    @State private var serialNumber = ""
    @State private var details      = ""

    @State private var showPhotoMenu = false
    @State private var photoData:     Data?
    @State private var photoImage:    UIImage?

    @State private var loading = false
    @State private var error   = ""

    private var isEditing: Bool { existing != nil }

    // Aro presets
    private let aroOptions = ["20\"", "24\"", "26\"", "27.5\"", "29\"", "700c", L("Other", "Otro")]

    var body: some View {
        NavigationStack {
            Form {

                // MARK: Photo
                Section {
                    HStack {
                        Spacer()
                        ZStack {
                            if let photoImage {
                                Image(uiImage: photoImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 120, height: 120)
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                            } else if let url = existing?.imageUrl.flatMap(URL.init) {
                                AsyncImage(url: url) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    ProgressView()
                                }
                                .frame(width: 120, height: 120)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            } else {
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(Color(.systemGray5))
                                    .frame(width: 120, height: 120)
                                    .overlay {
                                        Image(systemName: "bicycle")
                                            .font(.system(size: 40))
                                            .foregroundStyle(.secondary)
                                    }
                            }

                            Button { showPhotoMenu = true } label: {
                                Image(systemName: "camera.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(8)
                                    .background(Color.blue, in: Circle())
                            }
                            .buttonStyle(.borderless)
                            .offset(x: 44, y: 44)
                        }
                        .padding(.vertical, 8)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }

                // MARK: Basic info
                Section(L("Identification", "Identificación")) {
                    TextField(L("Bike nickname *", "Apodo de la bici *"), text: $nickname)
                    TextField(L("Brand (e.g. Trek, Specialized, Scott…)", "Marca (ej: Trek, Specialized, Scott…)"), text: $brand)
                    TextField("Color", text: $color)
                    Picker(L("Wheel size", "Rodada"), selection: $aro) {
                        Text(L("Select", "Seleccionar")).tag("")
                        ForEach(aroOptions, id: \.self) { Text($0).tag($0) }
                    }
                }

                Section(L("Security", "Seguridad")) {
                    TextField(L("Serial number", "Número de serie"), text: $serialNumber)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                }

                Section(L("Additional details", "Detalles adicionales")) {
                    TextField(L("E.g. marks, stickers, special parts…", "Ej: marcas, calcomanías, componentes especiales…"),
                              text: $details, axis: .vertical)
                        .lineLimit(3...6)
                }

                if !error.isEmpty {
                    Section {
                        Label(error, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }

                Section {
                    Button {
                        Task { await save() }
                    } label: {
                        Group {
                            if loading {
                                ProgressView().tint(.white)
                            } else {
                                Text(isEditing ? L("Save changes", "Guardar cambios") : L("Register bike", "Registrar bici"))
                                    .fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(nickname.trimmingCharacters(in: .whitespaces).isEmpty || loading)
                    .listRowBackground(Color.blue)
                    .foregroundStyle(.white)
                }
            }
            .navigationTitle(isEditing ? L("Edit bike", "Editar bici") : L("New bike", "Nueva bici"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
            }
            .onAppear { prefill() }
            .profilePhotoPicker(isPresented: $showPhotoMenu, title: L("Bike photo", "Foto de la bici"),
                                maxDimension: 1600, crop: .square) { data in
                photoData  = data
                photoImage = UIImage(data: data)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func prefill() {
        guard let b = existing else { return }
        nickname     = b.nickname
        brand        = b.brand
        color        = b.color
        aro          = b.aro
        serialNumber = b.serialNumber
        details      = b.details
    }

    private func save() async {
        let name = nickname.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        error = ""; loading = true
        defer { loading = false }
        do {
            if var b = existing {
                b.nickname     = name
                b.brand        = brand
                b.color        = color
                b.aro          = aro
                b.serialNumber = serialNumber
                b.details      = details
                try await appState.updateBike(b, imageData: photoData)
            } else {
                try await appState.addBike(nickname: name, brand: brand, color: color,
                                           aro: aro, serialNumber: serialNumber,
                                           details: details, imageData: photoData)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
