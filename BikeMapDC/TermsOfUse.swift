import SwiftUI
import Combine
import Supabase

// MARK: - Termos de uso e regras da comunidade (App Store 1.2 / Google Play UGC)
//
// DB: my_terms_version() → int (0 = never accepted); accept_terms(p_version int).
// The gate is inserted in BikeMapSJCApp: after sign-in (and after profile
// setup for new accounts) the user must accept version `currentVersion`.

enum TermsOfUse {
    static let currentTermsVersion = 1
    static let privacyPolicyURL = URL(string: "https://sites.google.com/view/bikemapdc-privacypolicy/in%C3%ADcio")!

    static let text = L("""
TERMS OF USE AND COMMUNITY RULES – BikeMap
Version 1 – December 2026

1. What BikeMap is
BikeMap is a collaborative map made by cyclists for cyclists. Places, alerts, photos, comments, group rides and other content are submitted by the users themselves. By using the app you agree to these terms.

2. Zero tolerance for offensive content and abuse
You may not post or send offensive, discriminatory or hateful content, harassment, threats, violence, nudity or sexual content, spam, advertising, deliberately false information, other people's personal data, or any illegal content. Impersonating another person is also not allowed. There is no tolerance for this kind of content or behavior: the content is removed and the account may be suspended or banned without prior notice.

3. Reporting and blocking
Every interaction between users can be reported: places, photos, comments, group rides, alerts and profiles. You can also block any user; after a block, you no longer see each other's content. Reports are reviewed by the BikeMap team within 24 hours, and content that violates these rules is removed and its author is warned, suspended or banned.

4. Map information
Map information is collaborative and may be wrong or out of date. Crash data comes from public sources (DC Open Data (Vision Zero)). Routes are suggestions: always obey signs and traffic laws and use safety equipment. BikeMap is not responsible for crashes, losses or damages that occur while using it.

5. Your account
You are responsible for what you post. Keep your login details safe. You can delete your account at any time in Profile → Edit profile → Delete account; your personal data is erased and the places you created stay on the map anonymously.

6. Privacy
The use of your data follows the BikeMap Privacy Policy. Your rides and your location are only shared according to the privacy options you choose in the app.

7. Team messages
The BikeMap team may send you messages inside the app, for example to confirm information about a place. Users cannot send direct messages to each other.

8. Changes to these terms
These terms may be updated. When there are important changes, we will ask you to accept the new version.

Contact: bikemap.dc@gmail.com
""", """
TÉRMINOS DE USO Y REGLAS DE LA COMUNIDAD – BikeMap
Versión 1 – diciembre de 2026

1. Qué es BikeMap
BikeMap es un mapa colaborativo hecho por ciclistas para ciclistas. Los lugares, avisos, fotos, comentarios, rodadas grupales y demás contenidos los envían los propios usuarios. Al usar la app aceptas estos términos.

2. Tolerancia cero con el contenido ofensivo y el abuso
No está permitido publicar ni enviar contenido ofensivo, discriminatorio, de odio, acoso, amenazas, violencia, desnudez o contenido sexual, spam, publicidad, información falsa a propósito, datos personales de otras personas ni ningún contenido ilegal. Tampoco está permitido hacerse pasar por otra persona. No hay tolerancia para este tipo de contenido o comportamiento: el contenido se elimina y la cuenta puede ser suspendida o baneada sin previo aviso.

3. Denunciar y bloquear
Toda interacción entre usuarios se puede denunciar: lugares, fotos, comentarios, rodadas grupales, avisos y perfiles. También puedes bloquear a cualquier usuario; después del bloqueo dejan de ver el contenido del otro. El equipo de BikeMap revisa las denuncias en un máximo de 24 horas, y el contenido que infrinja estas reglas se elimina y su autor recibe una advertencia, una suspensión o un baneo.

4. Información del mapa
La información del mapa es colaborativa y puede ser errónea o estar desactualizada. Los datos de accidentes provienen de fuentes públicas (DC Open Data (Vision Zero)). Las rutas son sugerencias: respeta siempre la señalización y las leyes de tránsito, y usa equipo de seguridad. BikeMap no se hace responsable de accidentes, pérdidas o daños ocurridos durante el uso.

5. Tu cuenta
Eres responsable de lo que publicas. Mantén seguros tus datos de acceso. Puedes eliminar tu cuenta en cualquier momento en Perfil → Editar perfil → Eliminar cuenta; tus datos personales se borran y los lugares que creaste quedan en el mapa de forma anónima.

6. Privacidad
El uso de tus datos sigue la Política de privacidad de BikeMap. Tus paseos y tu ubicación solo se comparten según las opciones de privacidad que elijas en la app.

7. Mensajes del equipo
El equipo de BikeMap puede enviarte mensajes dentro de la app, por ejemplo para confirmar información de un lugar. Los usuarios no pueden enviarse mensajes directos entre sí.

8. Cambios en estos términos
Estos términos pueden actualizarse. Cuando haya cambios importantes, te pediremos que aceptes la nueva versión.

Contacto: bikemap.dc@gmail.com
""")
}

// MARK: - Acceptance state (RPC + local cache per user id)

@MainActor
final class TermsStore: ObservableObject {
    static let shared = TermsStore()

    enum Status { case unknown, accepted, needed }

    /// Status per user id for the current process.
    @Published private(set) var status: [UUID: Status] = [:]

    private func cacheKey(_ uid: UUID) -> String { "termsAccepted.\(uid.uuidString)" }

    private func cachedVersion(_ uid: UUID) -> Int {
        UserDefaults.standard.integer(forKey: cacheKey(uid))
    }

    func status(for uid: UUID) -> Status {
        if cachedVersion(uid) >= TermsOfUse.currentTermsVersion { return .accepted }
        return status[uid] ?? .unknown
    }

    /// Asks the server once per user id (skipped when already accepted locally).
    func check(userId uid: UUID) async {
        guard status(for: uid) == .unknown else { return }
        do {
            let v: Int = try await supabase.rpc("my_terms_version").execute().value
            if v >= TermsOfUse.currentTermsVersion {
                UserDefaults.standard.set(v, forKey: cacheKey(uid))
                status[uid] = .accepted
            } else {
                status[uid] = .needed
            }
        } catch {
            // Offline and never accepted on this device: show the gate;
            // accepting will retry the server.
            print("my_terms_version error: \(error)")
            status[uid] = .needed
        }
    }

    func accept(userId uid: UUID) async throws {
        struct Args: Encodable { let p_version: Int }
        try await supabase.rpc("accept_terms",
                               params: Args(p_version: TermsOfUse.currentTermsVersion)).execute()
        UserDefaults.standard.set(TermsOfUse.currentTermsVersion, forKey: cacheKey(uid))
        status[uid] = .accepted
    }
}

// MARK: - Text rendering

/// The terms text with headings (title, version, numbered sections) in bold.
struct TermsTextBody: View {
    private var paragraphs: [String] {
        TermsOfUse.text
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func isHeading(_ line: String, index: Int) -> Bool {
        if index < 2 { return true }   // title + version
        return line.range(of: #"^\d+\. "#, options: .regularExpression) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { i, line in
                if isHeading(line, index: i) {
                    Text(line)
                        .font(i == 0 ? .headline : .subheadline.weight(.bold))
                        .foregroundStyle(Color(.label))
                        .padding(.top, (i >= 2) ? 8 : 0)
                } else {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(Color(.label))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

/// Read-only screen (Perfil row and signup link).
struct TermsReaderView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                TermsTextBody().padding(16)
            }
            .background(Color(.systemBackground))
            .navigationTitle(L("Terms of use", "Términos de uso"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
        }
    }
}

/// "Termos de uso e regras da comunidade" row for the Perfil tab.
struct TermsOfUseRow: View {
    @State private var showTerms = false
    var body: some View {
        Button { showTerms = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "doc.text")
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 32)
                Text(L("Terms of use and community rules", "Términos de uso y reglas de la comunidad")).foregroundStyle(Color(.label))
                Spacer()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showTerms) { TermsReaderView() }
    }
}

/// Small note under the "Criar conta" button with both links.
struct SignupTermsNote: View {
    @State private var showTerms = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 2) {
            Text(L("By creating an account you agree to the", "Al crear una cuenta aceptas los"))
                .foregroundStyle(Color(.secondaryLabel))
            HStack(spacing: 4) {
                Button(L("Terms of use", "Términos de uso")) { showTerms = true }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.blue)
                Text(L("and the", "y la")).foregroundStyle(Color(.secondaryLabel))
                Button(L("Privacy policy", "Política de privacidad")) { openURL(TermsOfUse.privacyPolicyURL) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.blue)
            }
        }
        .font(.caption)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $showTerms) { TermsReaderView() }
    }
}

// MARK: - Gate (full screen, non-dismissible)

struct TermsGateView: View {
    @ObservedObject var appState: AppState
    let userId: UUID
    @ObservedObject private var store = TermsStore.shared
    @Environment(\.openURL) private var openURL
    @State private var agreed = false
    @State private var saving = false
    @State private var error = ""

    var body: some View {
        VStack(spacing: 0) {
            Text(L("Terms of use and community rules", "Términos de uso y reglas de la comunidad"))
                .font(.headline)
                .foregroundStyle(Color(.label))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

            Divider()

            ScrollView {
                TermsTextBody().padding(16)
            }

            Divider()

            VStack(spacing: 12) {
                Button { agreed.toggle() } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: agreed ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(agreed ? Color.blue : Color(.secondaryLabel))
                        Text(L("I have read and accept the Terms of use and the Privacy policy", "He leído y acepto los Términos de uso y la Política de privacidad"))
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)

                Button(L("View Privacy policy", "Ver Política de privacidad")) { openURL(TermsOfUse.privacyPolicyURL) }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !error.isEmpty {
                    Label(error, systemImage: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    Task { await accept() }
                } label: {
                    Group {
                        if saving {
                            ProgressView().tint(.white)
                        } else {
                            Text(L("Accept and continue", "Aceptar y continuar")).fontWeight(.semibold)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color.blue, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.borderless)
                .disabled(!agreed || saving)
                .opacity(agreed ? 1 : 0.5)

                Button(L("Exit", "Salir")) { appState.logout() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Color(.secondaryLabel))
                    .disabled(saving)
            }
            .padding(16)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
    }

    private func accept() async {
        error = ""; saving = true
        defer { saving = false }
        do {
            try await store.accept(userId: userId)
        } catch {
            print("accept_terms error: \(error)")
            self.error = L("Couldn't save. Check your connection.", "No se pudo guardar. Revisa tu conexión.")
        }
    }
}
