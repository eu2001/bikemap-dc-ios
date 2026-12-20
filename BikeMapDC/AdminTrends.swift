import SwiftUI
import Charts
import Supabase

// "Estatísticas": app usage, crashes and stolen bikes per month, shown under the
// stat tiles of the admin "Resumo" tab. Backed by the admin_trends RPC.

// MARK: - API / model

extension AdminAPI {
    struct TrendsArgs: Encodable { let p_city: String; let p_months: Int }

    static func trends(months: Int) async throws -> [AdminTrendRow] {
        try await supabase.rpc("admin_trends", params: TrendsArgs(p_city: appCity, p_months: months))
            .execute().value
    }
}

/// One month of admin_trends. Every field optional so a missing key never breaks decoding.
struct AdminTrendRow: Decodable, Identifiable {
    var month: String?           // "YYYY-MM-DD" (1st of month)
    var crashes, crashes_fatal: Double?
    var crash_data: Bool?
    var thefts: Double?
    var theft_data: Bool?
    var new_users, total_users, active_users, rides, km, points_added: Double?

    var id: String { month ?? UUID().uuidString }

    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    var date: Date? {
        guard let month else { return nil }
        return Self.parser.date(from: String(month.prefix(10)))
    }
    var hasCrashData: Bool { crash_data ?? false }
    var hasTheftData: Bool { theft_data ?? false }
    var stolen: Int { Int((thefts ?? 0).rounded()) }
    var total: Int { Int((crashes ?? 0).rounded()) }
    var fatal: Int { Int((crashes_fatal ?? 0).rounded()) }
    var nonFatal: Int { max(total - fatal, 0) }
}

// MARK: - Card

struct AdminTrendsCard: View {
    @State private var months = 24
    @State private var rows: [AdminTrendRow] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showExtra = false
    @State private var selected: AdminTrendRow?

    private static let noData = L("No data", "Sin datos")
    private static var ptBR: Locale { .app }

    private var dated: [(row: AdminTrendRow, date: Date)] {
        rows.compactMap { r in r.date.map { (r, $0) } }.sorted { $0.date < $1.date }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Statistics", "Estadísticas")).font(.headline)
                Text(L("Washington, DC · crashes: DC Open Data · stolen bikes: Bike Index", "Washington, DC · accidentes: DC Open Data · bicis robadas: Bike Index"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                AdminChip(title: L("12 months", "12 meses"), selected: months == 12) { months = 12 }
                AdminChip(title: L("24 months", "24 meses"), selected: months == 24) { months = 24 }
                Spacer()
                if loading && !rows.isEmpty { ProgressView().controlSize(.small) }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(.orange)
            }

            if rows.isEmpty {
                if loading { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
            } else {
                usersChart
                Toggle(L("Show rides and added places", "Mostrar paseos y lugares agregados"), isOn: $showExtra)
                    .font(.subheadline).tint(.purple)
                Divider()
                crashChart
                Divider()
                theftChart
                Text(L("Tap a month to see all the numbers.", "Toca un mes para ver todos los números."))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .task(id: months) { await load() }
        .sheet(item: $selected) { r in
            AdminTrendMonthDetail(row: r)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: Crashes per month

    private var crashChart: some View {
        let data = dated
        let maxCrash = max(data.filter { $0.row.hasCrashData }.map { $0.row.total }.max() ?? 0, 1)
        let placeholder = Double(maxCrash) * 0.35
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("Crashes per month", "Accidentes por mes")).font(.subheadline.weight(.semibold))
            Chart {
                ForEach(data, id: \.row.id) { item in
                    if item.row.hasCrashData {
                        BarMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                                y: .value(L("Crashes", "Accidentes"), item.row.nonFatal))
                            .foregroundStyle(by: .value(L("Type", "Tipo"), L("Crashes", "Accidentes")))
                        BarMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                                y: .value(L("Crashes", "Accidentes"), item.row.fatal))
                            .foregroundStyle(by: .value(L("Type", "Tipo"), L("Fatal", "Con muerte")))
                    } else {
                        BarMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                                y: .value(L("Crashes", "Accidentes"), placeholder))
                            .foregroundStyle(by: .value(L("Type", "Tipo"), Self.noData))
                            .opacity(0.5)
                    }
                }
            }
            .chartForegroundStyleScale([
                L("Crashes", "Accidentes"): Color.orange,
                L("Fatal", "Con muerte"): Color(red: 0.7, green: 0.05, blue: 0.05),
                Self.noData: Color.gray.opacity(0.35),
            ])
            .chartLegend(position: .bottom, alignment: .leading)
            .chartXAxis { monthAxis }
            .chartOverlay { proxy in tapOverlay(proxy) }
            .frame(height: 180)
        }
    }

    // MARK: Stolen bikes per month

    private var theftChart: some View {
        let data = dated
        let placeholder = Double(max(data.map(\.row.stolen).max() ?? 0, 1)) * 0.35
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("Stolen bikes per month", "Bicis robadas por mes")).font(.subheadline.weight(.semibold))
            Chart {
                ForEach(data, id: \.row.id) { item in
                    BarMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                            y: .value(L("Thefts", "Robos"), item.row.hasTheftData ? Double(item.row.stolen) : placeholder))
                        .foregroundStyle(by: .value(L("Type", "Tipo"), item.row.hasTheftData ? L("Stolen bikes", "Bicis robadas") : Self.noData))
                        .opacity(item.row.hasTheftData ? 1 : 0.5)
                }
            }
            .chartForegroundStyleScale([
                L("Stolen bikes", "Bicis robadas"): Color(red: 0.55, green: 0.30, blue: 0.10),
                Self.noData: Color.gray.opacity(0.35),
            ])
            .chartLegend(position: .bottom, alignment: .leading)
            .chartXAxis { monthAxis }
            .chartOverlay { proxy in tapOverlay(proxy) }
            .frame(height: 180)
        }
    }

    // MARK: Users (and optionally rides / points) per month

    private var usersChart: some View {
        let data = dated
        var series: [(String, KeyPath<AdminTrendRow, Double?>)] = [
            (L("Users (total)", "Usuarios (total)"), \.total_users),
            (L("Active users", "Usuarios activos"), \.active_users),
        ]
        if showExtra {
            series.append((L("Rides", "Paseos"), \.rides))
            series.append((L("Points added", "Puntos agregados"), \.points_added))
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("App usage per month", "Uso de la app por mes")).font(.subheadline.weight(.semibold))
            Chart {
                ForEach(series, id: \.0) { s in
                    ForEach(data, id: \.row.id) { item in
                        LineMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                                 y: .value(L("Value", "Valor"), item.row[keyPath: s.1] ?? 0))
                            .foregroundStyle(by: .value(L("Series", "Serie"), s.0))
                            .interpolationMethod(.monotone)
                        PointMark(x: .value(L("Month", "Mes"), item.date, unit: .month),
                                  y: .value(L("Value", "Valor"), item.row[keyPath: s.1] ?? 0))
                            .foregroundStyle(by: .value(L("Series", "Serie"), s.0))
                            .symbolSize(14)
                    }
                }
            }
            .chartForegroundStyleScale(domain: series.map(\.0),
                                       range: Array([Color.purple, .blue, .green, .teal].prefix(series.count)))
            .chartLegend(position: .bottom, alignment: .leading)
            .chartXAxis { monthAxis }
            .chartOverlay { proxy in tapOverlay(proxy) }
            .frame(height: 180)
        }
    }

    /// "nov/26"
    private static func shortMonth(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = ptBR; f.dateFormat = "MMM/yy"
        return f.string(from: d).replacingOccurrences(of: ".", with: "")
    }

    private var monthAxis: some AxisContent {
        AxisMarks(values: .stride(by: .month, count: months > 12 ? 4 : 2)) { value in
            AxisGridLine()
            AxisTick()
            if let d = value.as(Date.self) { AxisValueLabel { Text(Self.shortMonth(d)).font(.system(size: 9)).fixedSize() } }
        }
    }

    /// Tap a month on either chart → detail popup.
    private func tapOverlay(_ proxy: ChartProxy) -> some View {
        GeometryReader { geo in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture { loc in
                    guard let frame = proxy.plotFrame else { return }
                    let x = loc.x - geo[frame].origin.x
                    guard let date: Date = proxy.value(atX: x) else { return }
                    let cal = Calendar.current
                    selected = dated.first {
                        cal.isDate($0.date, equalTo: date, toGranularity: .month)
                    }?.row
                }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            rows = try await AdminAPI.trends(months: months)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = L("Couldn't load the chart.", "No se pudo cargar el gráfico.")
        }
    }
}

// MARK: - Month detail popup

struct AdminTrendMonthDetail: View {
    let row: AdminTrendRow

    private var title: String {
        guard let d = row.date else { return row.month ?? "—" }
        let f = DateFormatter(); f.locale = Locale.app; f.dateFormat = L("MMMM yyyy", "MMMM 'de' yyyy")
        return f.string(from: d).capitalized(with: Locale.app)
    }

    private func n(_ v: Double?) -> String { "\(Int((v ?? 0).rounded()))" }

    var body: some View {
        NavigationStack {
            List {
                Section("BikeMap") {
                    LabeledContent(L("Users (total)", "Usuarios (total)"), value: n(row.total_users))
                    LabeledContent(L("New users", "Usuarios nuevos"), value: n(row.new_users))
                    LabeledContent(L("Active users", "Usuarios activos"), value: n(row.active_users))
                    LabeledContent(L("Rides", "Paseos"), value: n(row.rides))
                    LabeledContent(L("Miles ridden", "Millas recorridas"), value: AdminFmt.km(row.km))
                    LabeledContent(L("Points added", "Puntos agregados"), value: n(row.points_added))
                }
                Section(L("Crashes involving cyclists", "Accidentes con ciclistas")) {
                    if row.hasCrashData {
                        LabeledContent(L("Crashes", "Accidentes"), value: n(row.crashes))
                        LabeledContent(L("Fatal", "Con muerte"), value: n(row.crashes_fatal))
                    } else {
                        Text(L("No data", "Sin datos")).foregroundStyle(.secondary)
                    }
                }
                Section(L("Bike thefts", "Robos de bicis")) {
                    if row.hasTheftData {
                        LabeledContent(L("Stolen bikes", "Bicis robadas"), value: n(row.thefts))
                    } else {
                        Text(L("No data", "Sin datos")).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
