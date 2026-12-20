import SwiftUI

// MARK: - Pedaladas → "Seu mês de <Mês>"

enum MonthFormat {
    static func monthName(year: Int, month: Int) -> String {
        var c = DateComponents(); c.year = year; c.month = month; c.day = 1
        let d = Calendar.current.date(from: c) ?? Date()
        let f = DateFormatter()
        f.locale = Locale.app
        f.dateFormat = "LLLL"
        return f.string(from: d).capitalized(with: Locale.app)
    }
    static func dec(_ v: Double, _ digits: Int = 1) -> String {
        String(format: "%.\(digits)f", v)
    }
    static func money(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale.app
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return "$" + (f.string(from: NSNumber(value: v)) ?? dec(v, 2))
    }
    static func time(_ minutes: Int) -> String {
        "\(minutes / 60)h \(minutes % 60)min"
    }
}

struct MonthSummaryCard: View {
    /// Changes when a ride is saved, so the card reloads.
    var reloadKey: Int = 0

    @State private var year = Calendar.current.component(.year, from: Date())
    @State private var month = Calendar.current.component(.month, from: Date())
    @State private var stats: MyStats?
    @State private var sharing: SharedImage?

    private var isCurrentMonth: Bool {
        let now = Date()
        return year == Calendar.current.component(.year, from: now)
            && month == Calendar.current.component(.month, from: now)
    }

    private var monthName: String { MonthFormat.monthName(year: year, month: month) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { step(-1) } label: {
                    Image(systemName: "chevron.left").font(.headline)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("Previous month", "Mes anterior"))
                Spacer()
                Text(L("Your \(monthName)", "Tu mes de \(monthName)")).font(.headline)
                Spacer()
                Button { step(1) } label: {
                    Image(systemName: "chevron.right").font(.headline)
                }
                .buttonStyle(.borderless)
                .disabled(isCurrentMonth)
                .accessibilityLabel(L("Next month", "Mes siguiente"))
            }

            let s = stats ?? MyStats()
            HStack(spacing: 0) {
                box(MonthFormat.dec(s.month_km * milesPerKm), L("miles", "millas"))
                box("\(s.month_rides)", L("rides", "paseos"))
                box(MonthFormat.time(s.month_minutes), L("time", "tiempo"))
            }
            .redacted(reason: stats == nil ? .placeholder : [])

            VStack(alignment: .leading, spacing: 6) {
                Label(L("\(MonthFormat.dec(s.month_km * 0.12 * 2.20462)) lb of CO₂", "\(MonthFormat.dec(s.month_km * 0.12 * 2.20462)) lb de CO₂"), systemImage: "leaf.fill")
                    .foregroundStyle(.green)
                Label(L("≈ \(MonthFormat.money(s.month_km * milesPerKm * 0.7)) stayed in your pocket instead of driving", "≈ \(MonthFormat.money(s.month_km * milesPerKm * 0.7)) que se quedaron en tu bolsillo en lugar de ir en auto"),
                      systemImage: "banknote.fill")
                    .foregroundStyle(.blue)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.medium))

            Text(L("Estimate: 0.4 lb of CO₂ and $0.70 per mile by car.", "Estimación: 0.4 lb de CO₂ y $0.70 por milla en auto."))
                .font(.caption2).foregroundStyle(.secondary)

            Button {
                let card = MonthShareImage(monthName: monthName, year: year, stats: s)
                if let img = renderImage(card, width: 1080, height: 1080) { sharing = SharedImage(image: img) }
            } label: {
                Label(L("Share", "Compartir"), systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.green)
            .disabled(stats == nil)
        }
        .task(id: "\(year)-\(month)-\(reloadKey)") { await load() }
        .sheet(item: $sharing) { ShareImageSheet(image: $0.image) }
    }

    private func box(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(Color(.secondaryLabel))
        }
        .frame(maxWidth: .infinity)
    }

    private func step(_ delta: Int) {
        var m = month + delta, y = year
        if m < 1 { m = 12; y -= 1 }
        if m > 12 { m = 1; y += 1 }
        year = y; month = m
        stats = nil
    }

    private func load() async {
        let s = try? await StatsAPI.myStats(year: year, month: month)
        stats = s ?? MyStats()
    }
}

// MARK: - 1080×1080 share image

struct MonthShareImage: View {
    let monthName: String
    let year: Int
    let stats: MyStats

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.65, blue: 0.35),
                                    Color(red: 0.10, green: 0.45, blue: 0.85)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 40) {
                HStack(spacing: 18) {
                    Image(systemName: "bicycle").font(.system(size: 64, weight: .bold))
                    Text("BikeMap DC").font(.system(size: 64, weight: .heavy))
                }
                Text(L("My \(monthName) \(String(year))", "Mi mes de \(monthName) \(String(year))"))
                    .font(.system(size: 48, weight: .semibold))
                    .opacity(0.95)
                Grid(horizontalSpacing: 30, verticalSpacing: 30) {
                    GridRow {
                        tile(MonthFormat.dec(stats.month_km * milesPerKm), L("miles ridden", "millas pedaleadas"))
                        tile("\(stats.month_rides)", L("rides", "paseos"))
                    }
                    GridRow {
                        tile(MonthFormat.time(stats.month_minutes), L("riding", "pedaleando"))
                        tile("\(MonthFormat.dec(stats.month_km * 0.12 * 2.20462)) lb", L("of CO₂ avoided", "de CO₂ evitado"))
                    }
                }
                Text(L("≈ \(MonthFormat.money(stats.month_km * milesPerKm * 0.7)) stayed in your pocket", "≈ \(MonthFormat.money(stats.month_km * milesPerKm * 0.7)) que se quedaron en tu bolsillo"))
                    .font(.system(size: 36, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(70)
        }
        .frame(width: 1080, height: 1080)
        .environment(\.colorScheme, .light)
    }

    private func tile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 8) {
            Text(value).font(.system(size: 76, weight: .heavy)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(label).font(.system(size: 32, weight: .medium)).opacity(0.9)
        }
        .frame(width: 420, height: 230)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 36))
    }
}
