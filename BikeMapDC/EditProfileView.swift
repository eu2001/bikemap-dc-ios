import PhotosUI
import SwiftUI

struct EditProfileView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var avatar        = ""
    @State private var selectedBikeId: String? = nil
    @State private var saving        = false
    @State private var errorMsg      = ""

    // Photo upload (Phase 1.2)
    @State private var showPhotoMenu = false
    @State private var photoBusy = false
    @State private var photoErrorMsg = ""


    var body: some View {
        NavigationStack {
            Form {

                // MARK: Foto de perfil (uploaded photo — wins over the asset avatar below)
                Section {
                    HStack(spacing: 14) {
                        // Preview
                        Group {
                            if photoBusy {
                                ProgressView()
                                    .frame(width: 68, height: 68)
                            } else {
                                ProfileAvatarView(
                                    avatarUrl: appState.currentProfile?.avatarUrl,
                                    assetId: avatar.isEmpty ? "bobcat" : avatar,
                                    size: 68
                                )
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                showPhotoMenu = true
                            } label: {
                                Label(appState.currentProfile?.avatarUrl == nil ? L("Add photo", "Agregar foto") : L("Change photo", "Cambiar foto"),
                                      systemImage: "camera.on.rectangle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(photoBusy)
                            if appState.currentProfile?.avatarUrl != nil {
                                Button(role: .destructive) {
                                    Task { await removePhoto() }
                                } label: {
                                    Label(L("Remove photo", "Quitar foto"), systemImage: "trash")
                                        .font(.subheadline)
                                }
                                .disabled(photoBusy)
                            }
                        }
                        Spacer()
                    }
                    if !photoErrorMsg.isEmpty {
                        Label(photoErrorMsg, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                } header: {
                    Text(L("Profile photo", "Foto de perfil"))
                } footer: {
                    Text(appState.currentProfile?.avatarUrl == nil
                         ? L("Take a photo, pick from your library or choose a file. Without a photo, the avatar below is shown.", "Toma una foto, elige de la galería o de un archivo. Sin foto, se muestra el avatar de abajo.")
                         : L("Your photo is being used. The avatar below shows if you remove the photo.", "Se está usando tu foto. El avatar de abajo aparece si quitas la foto."))
                }


                // MARK: Avatar picker
                Section("Avatar") {
                    LazyVGrid(columns: Array(repeating: .init(.flexible()), count: 5), spacing: 12) {
                        ForEach(avatarList, id: \.id) { item in
                            Button {
                                avatar = item.id
                            } label: {
                                AvatarView(id: item.id, size: 52)
                                    .overlay(
                                        Circle()
                                            .stroke(avatar == item.id ? Color.blue : Color.clear, lineWidth: 3)
                                    )
                                    .scaleEffect(avatar == item.id ? 1.08 : 1.0)
                                    .animation(.spring(response: 0.25), value: avatar)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }

                // MARK: Bike principal (only if user has bikes)
                if !appState.bikes.isEmpty {
                    Section {
                        // None option
                        Button {
                            selectedBikeId = nil
                        } label: {
                            HStack {
                                Image(systemName: "bicycle")
                                    .frame(width: 36, height: 36)
                                    .background(Color(.systemGray5), in: RoundedRectangle(cornerRadius: 8))
                                    .foregroundStyle(.secondary)
                                Text(L("None", "Ninguna")).foregroundStyle(.primary)
                                Spacer()
                                if selectedBikeId == nil {
                                    Image(systemName: "checkmark").foregroundStyle(.blue)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        ForEach(appState.bikes) { bike in
                            Button {
                                selectedBikeId = bike.id.uuidString
                            } label: {
                                HStack(spacing: 12) {
                                    Group {
                                        if let urlStr = bike.imageUrl, let url = URL(string: urlStr) {
                                            AsyncImage(url: url) { img in
                                                img.resizable().scaledToFill()
                                            } placeholder: {
                                                Color(.systemGray5)
                                            }
                                        } else {
                                            Color(.systemGray5)
                                                .overlay {
                                                    Image(systemName: "bicycle").foregroundStyle(.secondary)
                                                }
                                        }
                                    }
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(bike.nickname)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        HStack(spacing: 4) {
                                            if !bike.brand.isEmpty { Text(bike.brand).font(.caption).foregroundStyle(.secondary) }
                                            if !bike.color.isEmpty { Text("· \(bike.color)").font(.caption).foregroundStyle(.secondary) }
                                        }
                                    }
                                    Spacer()
                                    if selectedBikeId == bike.id.uuidString {
                                        Image(systemName: "checkmark").foregroundStyle(.blue)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(L("Main bike", "Bici principal"))
                    } footer: {
                        Text(L("Shown with a star in My bikes.", "Aparece con una estrella en Mis bicis."))
                    }
                }

                // MARK: Error
                if !errorMsg.isEmpty {
                    Section {
                        Label(errorMsg, systemImage: "xmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(L("Edit profile", "Editar perfil"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await save() }
                    } label: {
                        if saving {
                            ProgressView()
                        } else {
                            Text(L("Save", "Guardar")).fontWeight(.semibold)
                        }
                    }
                    .disabled(saving)
                }
            }
            .onAppear {
                avatar         = appState.currentProfile?.avatar ?? "bobcat"
                selectedBikeId = appState.selectedBikeId
            }
        }
        // Camera, gallery or Files (see ProfilePhotoPicker.swift). Attached to the
        // whole screen: inside a Form row it would dismiss this sheet instead.
        .profilePhotoPicker(
            isPresented: $showPhotoMenu,
            onRemove: appState.currentProfile?.avatarUrl == nil ? nil : { Task { await removePhoto() } }
        ) { data in
            Task { await uploadPhoto(data) }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func uploadPhoto(_ data: Data) async {
        photoErrorMsg = ""
        photoBusy = true
        defer { photoBusy = false }
        if await appState.uploadAvatarPhoto(data) == nil {
            photoErrorMsg = L("Couldn't upload the photo. Try again.", "No se pudo subir la foto. Inténtalo de nuevo.")
        }
    }

    private func removePhoto() async {
        photoBusy = true
        defer { photoBusy = false }
        await appState.clearAvatarPhoto()
    }

    private func save() async {
        saving = true; errorMsg = ""
        do {
            let currentUsername = appState.currentProfile?.username ?? ""
            try await appState.updateProfile(username: currentUsername, avatar: avatar)
            await MainActor.run { appState.selectedBikeId = selectedBikeId }
            dismiss()
        } catch {
            errorMsg = L("Error saving profile. Try again.", "Error al guardar el perfil. Inténtalo de nuevo.")
        }
        saving = false
    }

}

// MARK: - Change Password Sheet

struct ChangePasswordSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var newPassword     = ""
    @State private var confirmPassword = ""
    @State private var showNew         = false
    @State private var showConfirm     = false
    @State private var loading         = false
    @State private var success         = false
    @State private var errorMsg        = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if success {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.green)
                        Text(L("Password changed!", "¡Contraseña cambiada!"))
                            .font(.title2.weight(.bold))
                        Text(L("Your password was updated successfully.", "Tu contraseña se actualizó correctamente."))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 24)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 48))
                            .foregroundStyle(.blue)
                        Text(L("Change password", "Cambiar contraseña"))
                            .font(.title2.weight(.bold))
                        Text(L("Choose a password with at least 6 characters.", "Elige una contraseña de al menos 6 caracteres."))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 24)

                    VStack(spacing: 0) {
                        // New password
                        HStack {
                            Group {
                                if showNew {
                                    TextField(L("New password", "Nueva contraseña"), text: $newPassword)
                                } else {
                                    SecureField(L("New password", "Nueva contraseña"), text: $newPassword)
                                }
                            }
                            .textContentType(.newPassword)
                            .padding(.leading, 16)
                            .frame(height: 48)
                            Button { showNew.toggle() } label: {
                                Image(systemName: showNew ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 16)
                            }
                        }

                        Divider().padding(.leading, 16)

                        // Confirm password
                        HStack {
                            Group {
                                if showConfirm {
                                    TextField(L("Confirm new password", "Confirmar nueva contraseña"), text: $confirmPassword)
                                } else {
                                    SecureField(L("Confirm new password", "Confirmar nueva contraseña"), text: $confirmPassword)
                                }
                            }
                            .textContentType(.newPassword)
                            .padding(.leading, 16)
                            .frame(height: 48)
                            Button { showConfirm.toggle() } label: {
                                Image(systemName: showConfirm ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                                    .padding(.trailing, 16)
                            }
                        }
                    }
                    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray4), lineWidth: 0.5))
                    .padding(.horizontal, 24)

                    if !errorMsg.isEmpty {
                        Label(errorMsg, systemImage: "xmark.circle.fill")
                            .font(.caption).foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 28)
                    }

                    Button {
                        Task { await changePassword() }
                    } label: {
                        Group {
                            if loading {
                                ProgressView().tint(.white)
                            } else {
                                Text(L("Save new password", "Guardar nueva contraseña")).fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                    }
                    .disabled(newPassword.isEmpty || confirmPassword.isEmpty || loading)
                    .opacity(newPassword.isEmpty || confirmPassword.isEmpty ? 0.5 : 1)
                    .padding(.horizontal, 24)
                }

                Spacer()
            }
            .padding(.top, 32)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func changePassword() async {
        errorMsg = ""
        guard newPassword.count >= 6 else {
            errorMsg = L("The password must have at least 6 characters.", "La contraseña debe tener al menos 6 caracteres."); return
        }
        guard newPassword == confirmPassword else {
            errorMsg = L("Passwords don't match.", "Las contraseñas no coinciden."); return
        }
        loading = true
        defer { loading = false }
        do {
            try await appState.changePassword(newPassword: newPassword)
            success = true
        } catch {
            errorMsg = L("Couldn't change the password. Try again.", "No se pudo cambiar la contraseña. Inténtalo de nuevo.")
        }
    }
}
