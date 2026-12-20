import SwiftUI

/// "Configurações": opened with the gear in "Meu Perfil".
struct SettingsView: View {
    @ObservedObject var appState: AppState
    /// Signed out or account deleted: leaves the profile.
    var onSignedOut: () -> Void = {}
    @Environment(\.openURL) private var openURL
    @State private var showEditProfile   = false
    @State private var showChangePw      = false
    @State private var showAdmin         = false
    @State private var showAbout         = false
    @State private var showPending       = false
    @State private var showDeleteConfirm = false
    @State private var deleting          = false
    @State private var deleteFailed      = false

    var body: some View {
        List {
            if appState.isAdmin {
                Section(L("Administration", "Administración")) {
                    Button { showPending = true } label: {
                        HStack {
                            link(L("Approve places and thefts", "Aprobar lugares y robos"), "checkmark.seal")
                            if appState.pendingPOICount > 0 {
                                Text("\(appState.pendingPOICount)")
                                    .font(.caption.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red))
                            }
                        }
                    }
                    Button { showAdmin = true } label: {
                        link(L("Admin panel", "Panel de administrador"), "shield.lefthalf.filled")
                    }
                    NavigationLink { AdminUsersView() } label: {
                        Label(L("Reported and banned users", "Usuarios denunciados y baneados"), systemImage: "person.2.slash")
                    }
                }
            }

            Section(L("Account", "Cuenta")) {
                Button { showEditProfile = true } label: { link(L("Edit profile", "Editar perfil"), "person.crop.circle") }
                Button { showChangePw = true } label: { link(L("Change password", "Cambiar contraseña"), "lock") }
            }

            Section(L("Language and map", "Idioma y mapa")) {
                LanguagePicker()
                NightMapToggle()
                CriticalPointsToggle()
                VoiceAlertsToggle()
            }

            Section(L("Privacy and security", "Privacidad y seguridad")) {
                PrivacyToggles(appState: appState)
                NavigationLink { BlockedUsersView() } label: {
                    Label(L("Blocked users", "Usuarios bloqueados"), systemImage: "hand.raised")
                }
                TermsOfUseRow()
                Button { openURL(TermsOfUse.privacyPolicyURL) } label: {
                    link(L("Privacy policy", "Política de privacidad"), "lock.shield")
                }
            }

            Section {
                TeamMessagesRow(appState: appState)
                IntroRow()
                AboutRow(showAbout: $showAbout)
            } header: { Text(L("Help and contact", "Ayuda y contacto")) } footer: {
                Text(L("To reach the team, tap About BikeMap.", "Para hablar con el equipo, toca Acerca de BikeMap."))
            }

            Section {
                Button(role: .destructive) {
                    appState.logout()
                    onSignedOut()
                } label: {
                    Label(L("Sign out", "Cerrar sesión"), systemImage: "rectangle.portrait.and.arrow.right")
                        .foregroundStyle(.red)
                }
            }

            // App Store guideline 5.1.1(v)
            Section {
                Button(role: .destructive) { showDeleteConfirm = true } label: {
                    HStack {
                        Label(L("Delete account", "Eliminar cuenta"), systemImage: "trash").foregroundStyle(.red)
                        Spacer()
                        if deleting { ProgressView() }
                    }
                }
                .disabled(deleting)
            } footer: {
                Text(L("Your bikes and personal data are deleted forever. Your contributions to the map stay anonymous.", "Tus bicis y datos personales se eliminan para siempre. Tus aportes al mapa quedan de forma anónima."))
            }
        }
        .navigationTitle(L("Settings", "Configuración"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await appState.refreshPendingCount() }
        .sheet(isPresented: $showEditProfile) { EditProfileView(appState: appState) }
        .sheet(isPresented: $showChangePw) { ChangePasswordSheet(appState: appState) }
        .sheet(isPresented: $showAdmin) { AdminPanelView(appState: appState) }
        .sheet(isPresented: $showPending, onDismiss: { Task { await appState.refreshPendingCount() } }) {
            AdminView(appState: appState)
        }
        .sheet(isPresented: $showAbout) { ContactView() }
        .alert(L("Delete your account?", "¿Eliminar tu cuenta?"), isPresented: $showDeleteConfirm) {
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
            Button(L("Delete account", "Eliminar cuenta"), role: .destructive) { Task { await deleteAccount() } }
        } message: {
            Text(L("This action is permanent and can't be undone.\n\nYour profile, registered bikes and photos will be deleted. Your contributions to the map will be kept anonymously.", "Esta acción es permanente y no se puede deshacer.\n\nSe eliminarán tu perfil, tus bicis registradas y tus fotos. Tus aportes al mapa se conservarán de forma anónima."))
        }
        .alert(L("Couldn't delete the account right now. Check your connection and try again.", "No se pudo eliminar la cuenta ahora. Revisa tu conexión e inténtalo de nuevo."),
               isPresented: $deleteFailed) { Button("OK") {} }
    }

    private func link(_ title: String, _ icon: String) -> some View {
        HStack {
            Label { Text(title).foregroundStyle(Color(.label)) } icon: { Image(systemName: icon) }
            Spacer()
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }

    private func deleteAccount() async {
        deleting = true
        do {
            // The server deletes the account and AppState clears the local data.
            try await appState.deleteAccount()
            onSignedOut()
        } catch { deleteFailed = true }
        deleting = false
    }
}
