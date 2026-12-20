import SwiftUI
import Combine

// MARK: - Clima (Open-Meteo, fixed São Paulo center — never the user's location)

struct WeatherData: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let weather_code: Int
        let wind_speed_10m: Double
    }
    struct Hourly: Decodable {
        let time: [String]
        let temperature_2m: [Double?]
        let precipitation_probability: [Int?]
        let weather_code: [Int?]
    }
    let current: Current
    let hourly: Hourly

    struct Hour: Identifiable {
        let id: Int
        let label: String
        let temp: Double
        let rain: Int
        let code: Int
    }

    var hours: [Hour] {
        hourly.time.indices.prefix(6).map { i in
            let t = hourly.time[i]
            let hh = t.split(separator: "T").last.map { String($0.prefix(2)) } ?? t
            return Hour(id: i, label: { let n = Int(hh) ?? 0; return "\(n % 12 == 0 ? 12 : n % 12) \(n < 12 ? "AM" : "PM")" }(),
                        temp: hourly.temperature_2m[safe: i].flatMap { $0 } ?? current.temperature_2m,
                        rain: hourly.precipitation_probability[safe: i].flatMap { $0 } ?? 0,
                        code: hourly.weather_code[safe: i].flatMap { $0 } ?? current.weather_code)
        }
    }

    /// Chance of rain shown on the chip (this hour).
    var rainNow: Int { hours.first?.rain ?? 0 }
    /// ≥ 60% in the next 3 hours.
    var bringRaincoat: Bool { hours.prefix(3).contains { $0.rain >= 60 } }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

enum WeatherIcon {
    /// WMO weather code → SF Symbol.
    static func symbol(_ code: Int) -> String {
        switch code {
        case 0:          return "sun.max.fill"
        case 1, 2:       return "cloud.sun.fill"
        case 3:          return "cloud.fill"
        case 45, 48:     return "cloud.fog.fill"
        case 51...57:    return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86:  return "cloud.snow.fill"
        case 95...99:    return "cloud.bolt.rain.fill"
        default:         return "cloud.fill"
        }
    }
}

@MainActor
final class WeatherStore: ObservableObject {
    static let shared = WeatherStore()

    @Published private(set) var data: WeatherData?
    private var lastFetch: Date?
    private var loading = false

    private let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=38.91&longitude=-77.04&temperature_unit=fahrenheit&wind_speed_unit=mph&current=temperature_2m,weather_code,wind_speed_10m&hourly=temperature_2m,precipitation_probability,weather_code&forecast_hours=6&timezone=America%2FNew_York")!

    /// Fetches at most every 30 minutes; hides the chip (data = nil) on failure.
    func refreshIfNeeded() async {
        if loading { return }
        if let t = lastFetch, Date().timeIntervalSince(t) < 30 * 60 { return }
        loading = true
        defer { loading = false }
        lastFetch = Date()
        do {
            let (d, resp) = try await URLSession.shared.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            data = try JSONDecoder().decode(WeatherData.self, from: d)
        } catch {
            data = nil
        }
    }
}

/// Small chip on the map: "27° · chuva 10%".
struct WeatherChip: View {
    @ObservedObject private var store = WeatherStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showDetail = false

    var body: some View {
        // ZStack (not Group) so .task runs even while the chip is hidden.
        ZStack {
            if let w = store.data {
                Button { showDetail = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: WeatherIcon.symbol(w.current.weather_code))
                            .symbolRenderingMode(.multicolor)
                        Text(L("\(Int(w.current.temperature_2m.rounded()))° · rain \(w.rainNow)%", "\(Int(w.current.temperature_2m.rounded()))° · lluvia \(w.rainNow)%"))
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color(.label))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Weather in Washington, DC", "Clima en Washington, DC"))
                .sheet(isPresented: $showDetail) { WeatherSheet(data: w) }
            }
        }
        .task { await store.refreshIfNeeded() }
        .onChange(of: scenePhase) { _, p in
            if p == .active { Task { await store.refreshIfNeeded() } }
        }
    }
}

struct WeatherSheet: View {
    let data: WeatherData
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if data.bringRaincoat {
                    Text(L("Bring a rain jacket 🌧️", "Lleva impermeable 🌧️"))
                        .font(.headline)
                        .foregroundStyle(.blue)
                }
                Section {
                    ForEach(data.hours) { h in
                        HStack(spacing: 12) {
                            Text(h.label).monospacedDigit().frame(width: 58, alignment: .leading)
                            Image(systemName: WeatherIcon.symbol(h.code))
                                .symbolRenderingMode(.multicolor)
                                .frame(width: 28)
                            Text("\(Int(h.temp.rounded()))°").fontWeight(.semibold).monospacedDigit()
                            Spacer()
                            Label("\(h.rain)%", systemImage: "drop.fill")
                                .font(.subheadline).monospacedDigit()
                                .foregroundStyle(h.rain >= 60 ? .blue : .secondary)
                        }
                    }
                }
                Section {
                    Label(L("Wind: \(Int(data.current.wind_speed_10m.rounded())) mph", "Viento: \(Int(data.current.wind_speed_10m.rounded())) mph"), systemImage: "wind")
                }
            }
            .navigationTitle(L("Weather in Washington, DC", "Clima en Washington, DC"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Close", "Cerrar")) { dismiss() } }
            }
        }
        .presentationDetents([.medium])
    }
}
