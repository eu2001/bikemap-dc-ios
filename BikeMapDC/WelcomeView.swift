import SwiftUI
import AuthenticationServices
import CryptoKit

struct WelcomeView: View {
    @ObservedObject var appState: AppState
    @StateObject private var network = NetworkMonitor()

    @State private var tab: WelcomeTab = .login

    enum WelcomeTab { case login, register }

    var body: some View {
        ZStack {
            // Background
            Color(red: 0.85, green: 0.93, blue: 1.0)
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {

                    // MARK: Branding
                    Image("logo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 180, height: 180)
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.22), radius: 16, x: 0, y: 6)
                        .padding(.top, 56)
                        .padding(.bottom, 16)

                    VStack(spacing: 4) {
                        Text("BikeMap DC")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(.primary)
                        Text(L("Washington, DC Bike Map", "Mapa ciclista de Washington, DC"))
                            .font(.system(size: 14, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 28)

                    // MARK: Google / Apple (one tap, account saved on the phone)
                    SocialSignInButtons(appState: appState)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)

                    // MARK: Auth card
                    VStack(spacing: 0) {
                        // Tab picker
                        Picker("", selection: $tab) {
                            Text(L("Sign in", "Iniciar sesión")).tag(WelcomeTab.login)
                            Text(L("Create account", "Crear cuenta")).tag(WelcomeTab.register)
                        }
                        .pickerStyle(.segmented)
                        .padding(16)

                        Divider()

                        if tab == .login {
                            WelcomeLoginForm(appState: appState)
                        } else {
                            WelcomeRegisterForm(appState: appState)
                        }
                    }
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    .padding(.horizontal, 20)

                    // MARK: Continuar como visitante (App Store 5.1.1(v))
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            appState.guestAccess = true
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "map")
                            Text(L("Continue as guest", "Continuar como invitado"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.blue)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 20)

                    Text(L("You can sign in later to add places, alert the community or register your bikes.", "Puedes iniciar sesión después para agregar lugares, avisar a la comunidad o registrar tus bicis."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, -4)

                }
                .padding(.bottom, 40)
            }

            // Offline banner
            if !network.isConnected {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "wifi.slash")
                            .font(.subheadline.weight(.semibold))
                        Text(L("No internet connection", "Sin conexión a internet"))
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(Color.orange, ignoresSafeAreaEdges: [])
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .animation(.spring(response: 0.35), value: network.isConnected)
            }
        }
    }
}

// MARK: - Login Form

private struct WelcomeLoginForm: View {
    @ObservedObject var appState: AppState

    @State private var email    = ""
    @State private var password = ""
    @State private var error    = ""
    @State private var loading  = false
    @State private var showPw   = false

    // Forgot password
    @State private var showForgot      = false
    @State private var forgotEmail     = ""
    @State private var forgotLoading   = false
    @State private var forgotSent      = false
    @State private var forgotError     = ""

    var body: some View {
        VStack(spacing: 14) {
            fieldGroup {
                styledField("E-mail", text: $email, content: .emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                Divider().padding(.leading, 16)
                HStack {
                    Group {
                        if showPw {
                            TextField(L("Password", "Contraseña"), text: $password)
                        } else {
                            SecureField(L("Password", "Contraseña"), text: $password)
                        }
                    }
                    .textContentType(.password)
                    .padding(.leading, 16)
                    .frame(height: 44)
                    Button { showPw.toggle() } label: {
                        Image(systemName: showPw ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 16)
                    }
                }
            }

            // Forgot password link
            Button {
                forgotEmail = email
                forgotSent  = false
                forgotError = ""
                showForgot  = true
            } label: {
                Text(L("Forgot my password", "Olvidé mi contraseña"))
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 4)
            .padding(.top, -4)

            if !error.isEmpty {
                Label(error, systemImage: "xmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }

            Button {
                Task { await submit() }
            } label: {
                Group {
                    if loading {
                        ProgressView().tint(.white)
                    } else {
                        Text(L("Sign in", "Iniciar sesión")).fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Color.green, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
            }
            .disabled(email.isEmpty || password.isEmpty || loading)
            .opacity(email.isEmpty || password.isEmpty ? 0.5 : 1)
        }
        .padding(16)
        .sheet(isPresented: $showForgot) {
            ForgotPasswordSheet(
                email: $forgotEmail,
                loading: $forgotLoading,
                sent: $forgotSent,
                errorMsg: $forgotError,
                appState: appState
            )
        }
    }

    private func submit() async {
        error = ""; loading = true
        defer { loading = false }
        do {
            try await appState.signIn(email: email.lowercased().trimmingCharacters(in: .whitespaces),
                                      password: password)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Forgot Password Sheet

private struct ForgotPasswordSheet: View {
    @Binding var email:    String
    @Binding var loading:  Bool
    @Binding var sent:     Bool
    @Binding var errorMsg: String
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                if sent {
                    // Success state
                    VStack(spacing: 16) {
                        Image(systemName: "envelope.badge.checkmark.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.green)
                        Text(L("Email sent!", "¡Correo enviado!"))
                            .font(.title2.weight(.bold))
                        Text(L("We sent a link to **\(email)**.", "Enviamos un enlace a **\(email)**."))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                        VStack(alignment: .leading, spacing: 6) {
                            Label(L("Click the link in the email (valid for 1h).", "Haz clic en el enlace del correo (válido por 1 h)."),
                                  systemImage: "1.circle.fill")
                            Label(L("Enter the new password on the page that opens.", "Escribe la nueva contraseña en la página que se abra."),
                                  systemImage: "2.circle.fill")
                            Label(L("Come back here and sign in with the new password.", "Vuelve aquí e inicia sesión con la nueva contraseña."),
                                  systemImage: "3.circle.fill")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                        Text(L("Didn't get it? Check your spam folder.", "¿No llegó? Revisa la carpeta de spam."))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                    .padding(.horizontal, 24)
                } else {
                    // Input state
                    VStack(spacing: 8) {
                        Image(systemName: "lock.rotation")
                            .font(.system(size: 48))
                            .foregroundStyle(.blue)
                        Text(L("Reset password", "Restablecer contraseña"))
                            .font(.title2.weight(.bold))
                        Text(L("Enter your email and we'll send you a link to create a new password.", "Escribe tu correo y te enviaremos un enlace para crear una nueva contraseña."))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    }
                    .padding(.horizontal, 24)

                    VStack(spacing: 0) {
                        TextField("E-mail", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(.horizontal, 16)
                            .frame(height: 48)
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
                        Task { await sendReset() }
                    } label: {
                        Group {
                            if loading {
                                ProgressView().tint(.white)
                            } else {
                                Text(L("Send link", "Enviar enlace")).fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.white)
                    }
                    .disabled(email.trimmingCharacters(in: .whitespaces).isEmpty || loading)
                    .opacity(email.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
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

    private func sendReset() async {
        errorMsg = ""; loading = true
        defer { loading = false }
        do {
            try await appState.resetPassword(email: email.lowercased().trimmingCharacters(in: .whitespaces))
            sent = true
        } catch {
            errorMsg = L("Couldn't send. Check the email and try again.", "No se pudo enviar. Revisa el correo e inténtalo de nuevo.")
        }
    }
}

// MARK: - Register Form

private struct WelcomeRegisterForm: View {
    @ObservedObject var appState: AppState

    @State private var username    = ""
    @State private var email       = ""
    @State private var password    = ""
    @State private var confirm     = ""
    @State private var avatar      = "bobcat"
    @State private var photo: Data? = nil        // Optional personal photo, uploaded after signup.
    @State private var showPhotoMenu = false
    @State private var error       = ""
    @State private var loading     = false
    @State private var showPw      = false
    @State private var showConfirm = false

    var body: some View {
        VStack(spacing: 14) {
            // Personal photo first; the avatars below are the alternative.
            ProfilePhotoButton(photo: photo) { showPhotoMenu = true }
                .disabled(loading)
                .profilePhotoPicker(isPresented: $showPhotoMenu,
                                    onRemove: photo == nil ? nil : { photo = nil }) { photo = $0 }
                .padding(.bottom, 2)

            fieldGroup {
                styledField(L("Username", "Nombre de usuario"), text: $username, content: .username)
                Divider().padding(.leading, 16)
                styledField("E-mail", text: $email, content: .emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                Divider().padding(.leading, 16)
                HStack {
                    Group {
                        if showPw {
                            TextField(L("Password (min. 6 characters)", "Contraseña (mín. 6 caracteres)"), text: $password)
                        } else {
                            SecureField(L("Password (min. 6 characters)", "Contraseña (mín. 6 caracteres)"), text: $password)
                        }
                    }
                    .textContentType(.newPassword)
                    .padding(.leading, 16)
                    .frame(height: 44)
                    Button { showPw.toggle() } label: {
                        Image(systemName: showPw ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 16)
                    }
                }
                Divider().padding(.leading, 16)
                HStack {
                    Group {
                        if showConfirm {
                            TextField(L("Confirm password", "Confirmar contraseña"), text: $confirm)
                        } else {
                            SecureField(L("Confirm password", "Confirmar contraseña"), text: $confirm)
                        }
                    }
                    .textContentType(.newPassword)
                    .padding(.leading, 16)
                    .frame(height: 44)
                    Button { showConfirm.toggle() } label: {
                        Image(systemName: showConfirm ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                            .padding(.trailing, 16)
                    }
                }
            }

            // Avatar picker
            VStack(alignment: .leading, spacing: 8) {
                Text(photo == nil ? L("Or choose an avatar", "O elige un avatar") : L("Avatar (shown if you remove your photo)", "Avatar (aparece si quitas tu foto)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                    spacing: 12
                ) {
                    ForEach(avatarList, id: \.id) { av in
                        Button { avatar = av.id } label: {
                            VStack(spacing: 3) {
                                AvatarView(id: av.id, size: 48)
                                    .overlay(Circle().stroke(avatar == av.id ? Color.green : Color.clear, lineWidth: 3))
                                Text(av.name)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !error.isEmpty {
                Label(error, systemImage: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }

            Button {
                Task { await submit() }
            } label: {
                Group {
                    if loading {
                        ProgressView().tint(.white)
                    } else {
                        Text(L("Create account", "Crear cuenta")).fontWeight(.semibold)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
            }
            .disabled(username.isEmpty || email.isEmpty || password.isEmpty || confirm.isEmpty || loading)
            .opacity(username.isEmpty || email.isEmpty || password.isEmpty || confirm.isEmpty ? 0.5 : 1)

            SignupTermsNote()
        }
        .padding(16)
    }

    private func submit() async {
        error = ""; loading = true
        defer { loading = false }
        let name = username.trimmingCharacters(in: .whitespaces)
        guard name.count >= 3 else { error = L("Username must be at least 3 characters.", "El nombre debe tener al menos 3 caracteres."); return }
        guard email.contains("@") && email.contains(".") else { error = L("Invalid email.", "Correo no válido."); return }
        guard password.count >= 6 else { error = L("Password must be at least 6 characters.", "La contraseña debe tener al menos 6 caracteres."); return }
        guard password == confirm else { error = L("Passwords don't match.", "Las contraseñas no coinciden."); return }
        do {
            try await appState.register(email: email.lowercased().trimmingCharacters(in: .whitespaces),
                                         password: password, username: name, avatar: avatar)
            if let photo, await appState.uploadAvatarPhoto(photo) == nil {
                await MainActor.run {
                    appState.showToast(L("Account created, but the photo wasn't uploaded. Try again in Edit profile.", "Cuenta creada, pero la foto no se subió. Inténtalo de nuevo en Editar perfil."))
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Helpers

private func fieldGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(spacing: 0) {
        content()
    }
    .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray4), lineWidth: 0.5))
}

private func styledField(_ placeholder: String, text: Binding<String>, content: UITextContentType) -> some View {
    TextField(placeholder, text: text)
        .textContentType(content)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .padding(.horizontal, 16)
        .frame(height: 44)
}

// MARK: - Google / Apple buttons

private struct SocialSignInButtons: View {
    @ObservedObject var appState: AppState
    @State private var rawNonce = ""
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        VStack(spacing: 10) {
            if appleSignInEnabled {
            SignInWithAppleButton(.continue) { request in
                rawNonce = Self.randomNonce()
                request.requestedScopes = [.email, .fullName]
                request.nonce = Self.sha256(rawNonce)
            } onCompletion: { result in
                Task { await handleApple(result) }
            }
            .signInWithAppleButtonStyle(.black)
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .disabled(busy)
            }

            if googleSignInEnabled {
                Button {
                    Task { await handleGoogle() }
                } label: {
                    HStack(spacing: 10) {
                        Text("G")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.96))
                        Text(L("Continue with Google", "Continuar con Google"))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.85))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(.systemGray4)))
                }
                .disabled(busy)
            }

            if busy { ProgressView().padding(.top, 2) }

            if !error.isEmpty {
                Label(error, systemImage: "xmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }

            if appleSignInEnabled || googleSignInEnabled {
            HStack(spacing: 10) {
                Rectangle().fill(Color(.systemGray4)).frame(height: 1)
                Text(L("or use your email", "o usa tu correo")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize()
                Rectangle().fill(Color(.systemGray4)).frame(height: 1)
            }
            .padding(.top, 6)
            }
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) async {
        error = ""
        switch result {
        case .failure(let e):
            if (e as? ASAuthorizationError)?.code == .canceled { return }
            print("Apple sign-in error: \(e)")
            error = L("Couldn't sign in with Apple. Try again.", "No se pudo iniciar sesión con Apple. Inténtalo de nuevo.")
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else {
                error = L("Apple didn't return the sign-in. Try again.", "Apple no devolvió el inicio de sesión. Inténtalo de nuevo.")
                return
            }
            busy = true
            defer { busy = false }
            do {
                try await appState.signInWithApple(idToken: idToken, rawNonce: rawNonce)
            } catch {
                print("Apple sign-in (Supabase) error: \(error)")
                self.error = L("Couldn't sign in with Apple. Try again.", "No se pudo iniciar sesión con Apple. Inténtalo de nuevo.")
            }
        }
    }

    private func handleGoogle() async {
        error = ""; busy = true
        defer { busy = false }
        do {
            _ = try await appState.signInWithGoogle()
        } catch {
            print("Google sign-in error: \(error)")
            self.error = L("Couldn't sign in with Google. Try again.", "No se pudo iniciar sesión con Google. Inténtalo de nuevo.")
        }
    }

    private static func randomNonce(length: Int = 32) -> String {
        let chars = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - One-time setup for Google / Apple accounts

/// Shown once after the first Google/Apple sign-in: the user picks the
/// username shown in the ranking. Saving also sets the account's city to SP.
struct ProfileSetupView: View {
    @ObservedObject var appState: AppState
    @State private var username = ""
    @State private var photo: Data? = nil
    @State private var showPhotoMenu = false
    @State private var error = ""
    @State private var loading = false

    var body: some View {
        VStack(spacing: 16) {
            ProfilePhotoButton(photo: photo, size: 90) { showPhotoMenu = true }
                .disabled(loading)
                .profilePhotoPicker(isPresented: $showPhotoMenu,
                                    onRemove: photo == nil ? nil : { photo = nil }) { photo = $0 }
                .padding(.top, 32)
            Text(L("Welcome to BikeMap DC!", "¡Bienvenido(a) a BikeMap DC!"))
                .font(.title2.bold())
            Text(L("Add a photo (optional) and choose the name shown on the leaderboard and your places.", "Agrega una foto (opcional) y elige el nombre que aparece en el ranking y en tus lugares."))
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            fieldGroup {
                styledField(L("Username", "Nombre de usuario"), text: $username, content: .username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if !error.isEmpty {
                Label(error, systemImage: "xmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
            }

            Button {
                Task { await save() }
            } label: {
                Group {
                    if loading { ProgressView().tint(.white) }
                    else { Text(L("Continue", "Continuar")).fontWeight(.semibold) }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Color.green, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.white)
            }
            .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || loading)

            Spacer()
        }
        .padding(.horizontal, 24)
        .onAppear { username = appState.currentProfile?.username ?? "" }
    }

    private func save() async {
        let name = username.trimmingCharacters(in: .whitespaces)
        guard name.range(of: "^[A-Za-z0-9_.]{3,20}$", options: .regularExpression) != nil else {
            error = L("Use 3 to 20 letters, numbers, _ or a period.", "Usa de 3 a 20 letras, números, _ o punto.")
            return
        }
        error = ""; loading = true
        defer { loading = false }
        do {
            try await appState.completeSetup(username: name)
            if let photo, await appState.uploadAvatarPhoto(photo) == nil {
                await MainActor.run { appState.showToast(L("The photo wasn't uploaded. Try again in Edit profile.", "La foto no se subió. Inténtalo de nuevo en Editar perfil.")) }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
