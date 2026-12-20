import SwiftUI

/// First-run introduction: what the app has and how to use it (same screens
/// as the Android app's intro_screen.dart). Shown once per iPhone, before the
/// sign-in screen; Perfil → "Rever a apresentação do app" opens it again.
struct IntroView: View {
    static let seenKey = "introSeenV1"

    /// "Começar" or "Pular".
    let onDone: () -> Void
    @State private var index = 0

    private struct Page {
        let title: String
        let color: Color
        var emoji: String? = nil // nil shows the app logo
        var intro: String? = nil
        var steps: [(String, String)] = []
    }

    private static var pages: [Page] = [
        Page(title: L("Welcome to BikeMap DC", "Bienvenido a BikeMap DC"), color: Color(red: 0.78, green: 0.16, blue: 0.16),
             intro: L("The map for people who ride in the DC area. See in one minute what you can do.", "El mapa de quienes pedalean en el área de DC. Mira en un minuto lo que puedes hacer.")),
        Page(title: L("Everything on the map", "Todo en el mapa"), color: Color(red: 0.08, green: 0.40, blue: 0.75), emoji: "🗺️", steps: [
            ("🚲", L("Bike lanes, bike racks, bike share, air pumps, shops and Metro stations.", "Ciclovías, biciestacionamientos, bicis compartidas, bombas de aire, tiendas y estaciones de Metro.")),
            ("☰", L("In the corner menu, choose what shows on the map.", "En el menú de la esquina, elige qué se muestra en el mapa.")),
            ("👆", L("Tap a place to see the details.", "Toca un lugar para ver los detalles.")),
        ]),
        Page(title: L("Bike racks", "Biciestacionamientos"), color: Color(red: 0.18, green: 0.49, blue: 0.20), emoji: "🚲", steps: [
            ("🔒", L("See if it's secure, covered and usually has space, according to people who've used it.", "Mira si es seguro, techado y si suele haber lugar, según quienes ya lo usaron.")),
            ("⭐", L("Used it? Tap \"Rate now\" and help others.", "¿Ya lo usaste? Toca \"Calificar ahora\" y ayuda a otros.")),
            ("➕", L("Missing one? Tap \"Add bike rack\".", "¿Falta alguno? Toca \"Agregar biciestacionamiento\".")),
        ]),
        Page(title: L("Park where it's safer", "Estaciona donde es más seguro"), color: Color(red: 0.29, green: 0.34, blue: 0.41), emoji: "🔐", steps: [
            ("🔟", L("Every area has a bike theft grade from 0 (safest) to 10 (most dangerous).", "Cada zona tiene una nota de robo de bicis de 0 (más seguro) a 10 (más peligroso).")),
            ("🗺️", L("Turn on \"Theft risk map\" in the corner menu and tap where you want to park.", "Activa \"Mapa de riesgo de robo\" en el menú y toca donde quieres estacionar.")),
            ("🔓", L("The numbers show how many bikes were reported stolen in each area in the past 12 months.", "Los números muestran cuántas bicis se reportaron robadas en cada zona en los últimos 12 meses.")),
        ]),
        Page(title: L("Plan your route", "Planea tu ruta"), color: Color(red: 0.01, green: 0.47, blue: 0.74), emoji: "🧭", steps: [
            ("🔍", L("Tap \"Where to?\" and enter your destination.", "Toca \"¿A dónde?\" y escribe tu destino.")),
            ("🛣️", L("Compare options: distance, time, hills and how much is on bike lanes.", "Compara opciones: distancia, tiempo, subidas y cuánto va por ciclovía.")),
            ("▶️", L("Tap \"Start ride on this route\" to follow the path.", "Toca \"Iniciar paseo en esta ruta\" para seguir el camino.")),
        ]),
        Page(title: L("Record your rides", "Graba tus paseos"), color: Color(red: 0.42, green: 0.11, blue: 0.60), emoji: "🚴", steps: [
            ("▶️", L("In Rides, tap \"Start ride\". You can lock your screen.", "En Paseos, toca \"Iniciar paseo\". Puedes bloquear la pantalla.")),
            ("📊", L("Track distance, time and CO₂ avoided for the month and year.", "Sigue la distancia, el tiempo y el CO₂ evitado del mes y del año.")),
            ("🔐", L("Your rides are saved to your account.", "Tus paseos se guardan en tu cuenta.")),
        ]),
        Page(title: L("Ride with friends", "Pedalea con amigos"), color: Color(red: 0.85, green: 0.38, blue: 0.0), emoji: "👥", steps: [
            ("🔍", L("In Friends, search by username and tap \"Connect\".", "En Amigos, busca por nombre de usuario y toca \"Conectar\".")),
            ("🏆", L("Like your friends' rides and check the leaderboard.", "Dale me gusta a los paseos de tus amigos y mira el ranking.")),
            ("📅", L("In \"Group rides\", plan to ride together.", "En \"Rodadas grupales\", organiza para pedalear juntos.")),
        ]),
        Page(title: L("Ride more safely", "Pedalea con más seguridad"), color: Color(red: 0.78, green: 0.16, blue: 0.16), emoji: "⚠️", steps: [
            ("⚠️", L("The map shows the areas with the most bike crashes. Turn on \"Crash index\" in the corner menu to see a grade from 0 to 10 for each area.", "El mapa muestra las zonas con más accidentes de ciclistas. Activa \"Índice de accidentes\" en el menú para ver una nota de 0 a 10 en cada zona.")),
            ("🔊", L("While you ride, the app alerts you about danger areas and roads closed to bikes.", "Mientras pedaleas, la app te avisa de zonas peligrosas y vías cerradas a bicicletas.")),
            ("🚧", L("Saw a problem on a bike lane or a theft? Let us know in the app.", "¿Viste un problema en la ciclovía o un robo? Avísanos en la app.")),
        ]),
    ]

    private var isLast: Bool { index == Self.pages.count - 1 }

    var body: some View {
        let color = Self.pages[index].color
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(L("Skip", "Omitir"), action: onDone)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .opacity(isLast ? 0 : 1)
                    .disabled(isLast)
                    .accessibilityHidden(isLast)
            }
            .frame(height: 44)

            TabView(selection: $index) {
                ForEach(Self.pages.indices, id: \.self) { i in
                    pageView(Self.pages[i]).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(Self.pages.indices, id: \.self) { i in
                    Capsule()
                        .fill(i == index ? color : Color(.systemGray4))
                        .frame(width: i == index ? 22 : 8, height: 8)
                }
            }
            .animation(.easeOut(duration: 0.2), value: index)
            .accessibilityElement()
            .accessibilityLabel(L("Screen \(index + 1) of \(Self.pages.count)", "Pantalla \(index + 1) de \(Self.pages.count)"))

            Button {
                if isLast { onDone() } else { withAnimation { index += 1 } }
            } label: {
                Text(isLast ? L("Get started", "Comenzar") : L("Next", "Siguiente"))
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(color, in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .background(Color(.systemBackground).ignoresSafeArea())
    }

    /// Scrolls on small phones or with large text; centered otherwise.
    private func pageView(_ page: Page) -> some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 18) {
                    if let emoji = page.emoji {
                        Text(emoji)
                            .font(.system(size: 58))
                            .frame(width: 120, height: 120)
                            .background(page.color.opacity(0.14), in: Circle())
                            .accessibilityHidden(true)
                    } else {
                        Image("launch_logo")
                            .resizable().scaledToFit()
                            .frame(width: 190, height: 190)
                            .clipShape(Circle()) // the image has a white background
                            .accessibilityHidden(true)
                    }
                    Text(page.title)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    if let intro = page.intro {
                        Text(intro)
                            .font(.body)
                            .multilineTextAlignment(.center)
                    }
                    ForEach(page.steps.indices, id: \.self) { i in
                        HStack(alignment: .top, spacing: 12) {
                            Text(page.steps[i].0)
                                .font(.title2)
                                .frame(width: 34)
                                .accessibilityHidden(true)
                            Text(page.steps[i].1)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
    }
}

/// Perfil row that opens the introduction again.
struct IntroRow: View {
    @State private var show = false
    var body: some View {
        Button { show = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles.rectangle.stack")
                    .foregroundStyle(.blue)
                    .frame(width: 28)
                Text(L("Replay the app intro", "Ver de nuevo la introducción")).foregroundStyle(Color(.label))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .fullScreenCover(isPresented: $show) { IntroView { show = false } }
    }
}
