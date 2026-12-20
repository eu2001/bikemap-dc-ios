import SwiftUI
import MapKit
import Combine
import Supabase

// MARK: - Theft risk (0 to 10) and stolen bikes by area
//
// The server makes one document a month (functions/dc-open-data, table
// theft_risk_maps) with the past 12 months: a 0-10 grade for areas of about
// 400 m and how many bikes were reported stolen in each ZIP code. Bike Index
// only publishes the ZIP code of a theft, so thousands of pins would sit on the
// same few spots: the map shows one summary per ZIP code instead.

struct TheftRiskMap: Decodable {
    struct Zip: Decodable, Identifiable {
        let zip: String
        let n: Int
        let lat, lng: Double
        let block: Bool
        var id: String { zip }
        var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lng) }
    }
    let from, to: String          // "2025-12"
    let minLat, minLng, dLat, dLng: Double
    let zips: [Zip]
    let cells: [[Int]]            // row, column, grade x 10, index in zips

    static func month(_ s: String) -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, let d = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: 1)) else { return s }
        let f = DateFormatter(); f.locale = .app; f.dateFormat = "MMMM yyyy"
        return f.string(from: d)
    }
    /// "December 2025 to December 2026"
    var period: String { L("\(Self.month(from)) to \(Self.month(to))", "\(Self.month(from)) a \(Self.month(to))") }
}

struct TheftRisk: Equatable {
    let score: Double
    let zip: String
    /// Bikes reported stolen in the ZIP code in the period.
    let thefts: Int
    let detailed: Bool

    var label: String {
        switch score {
        case ..<2: return L("Very low", "Muy bajo")
        case ..<4: return L("Low", "Bajo")
        case ..<6: return L("Medium", "Medio")
        case ..<8: return L("High", "Alto")
        default:   return L("Very high", "Muy alto")
        }
    }
    var color: Color { Color(TheftRisk.uiColor(score)) }
    var text: String { String(format: "%.1f", score) }
    var lowConfidence: Bool { thefts < 3 || !detailed }

    /// Green (0) to yellow (5) to red (10).
    static func uiColor(_ score: Double) -> UIColor {
        let t = min(max(score / 10, 0), 1)
        return UIColor(hue: 0.36 * (1 - t), saturation: 0.85, brightness: t < 0.5 ? 0.72 + 0.4 * t : 0.92, alpha: 1)
    }
}

let theftRiskLayerKey = "theft_risk"

@MainActor
final class TheftRiskStore: ObservableObject {
    static let shared = TheftRiskStore()
    @Published private(set) var map: TheftRiskMap?
    private var grid: [Int: (score: Int, zip: Int)] = [:]
    private var loaded = false
    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("theft_risk.json")
    }

    func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        // The copy saved last time, or the one that came with the app.
        if map == nil {
            for url in [Self.cacheURL, Bundle.main.url(forResource: "theft_risk_dc", withExtension: "json")].compactMap({ $0 }) {
                if let d = try? Data(contentsOf: url), let m = try? JSONDecoder().decode(TheftRiskMap.self, from: d) { set(m); break }
            }
        }
        struct Row: Codable { let data: JSONObject }
        do {
            let rows: [Row] = try await supabase.from("theft_risk_maps").select("data").eq("city", value: appCity).execute().value
            guard let r = rows.first else { return }
            let d = try JSONEncoder().encode(r.data)
            set(try JSONDecoder().decode(TheftRiskMap.self, from: d))
            try? d.write(to: Self.cacheURL)
        } catch { loaded = false; print("theft risk error: \(error)") }
    }

    private func set(_ m: TheftRiskMap) {
        grid = Dictionary(m.cells.filter { $0.count == 4 && m.zips.indices.contains($0[3]) }
            .map { ($0[0] * 1000 + $0[1], ($0[2], $0[3])) }, uniquingKeysWith: { a, _ in a })
        map = m
    }

    /// The grade of any place; nil outside the area.
    func risk(at c: CLLocationCoordinate2D) -> TheftRisk? {
        guard let m = map, c.latitude >= m.minLat, c.longitude >= m.minLng else { return nil }
        let r = Int((c.latitude - m.minLat) / m.dLat), k = Int((c.longitude - m.minLng) / m.dLng)
        guard k < 1000, let g = grid[r * 1000 + k] else { return nil }
        let z = m.zips[g.zip]
        return TheftRisk(score: Double(g.score) / 10, zip: z.zip, thefts: z.n, detailed: z.block)
    }
}

// MARK: - Coloured areas on the map

final class TheftRiskOverlay: NSObject, MKOverlay {
    struct Cell { let rect: MKMapRect; let color: CGColor }
    let cells: [Cell]
    let boundingMapRect: MKMapRect
    let coordinate = DCBounds.center

    init(_ m: TheftRiskMap) {
        var all = MKMapRect.null
        cells = m.cells.filter { $0.count == 4 }.map { c in
            let a = MKMapPoint(.init(latitude: m.minLat + Double(c[0] + 1) * m.dLat, longitude: m.minLng + Double(c[1]) * m.dLng))
            let b = MKMapPoint(.init(latitude: m.minLat + Double(c[0]) * m.dLat, longitude: m.minLng + Double(c[1] + 1) * m.dLng))
            let r = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            all = all.union(r)
            return Cell(rect: r, color: TheftRisk.uiColor(Double(c[2]) / 10).withAlphaComponent(0.38).cgColor)
        }
        boundingMapRect = all
    }
}

final class TheftRiskRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let o = overlay as? TheftRiskOverlay else { return }
        ctx.setShouldAntialias(false)
        // Whole pixels, so there is no thin line between two areas.
        for c in o.cells where c.rect.intersects(mapRect) {
            let d = ctx.convertToDeviceSpace(rect(for: c.rect))
            let x = d.minX.rounded(), y = d.minY.rounded()
            ctx.setFillColor(c.color)
            ctx.fill(ctx.convertToUserSpace(CGRect(x: x, y: y, width: d.maxX.rounded() - x, height: d.maxY.rounded() - y)))
        }
    }
}

/// "26" on a lock: bikes reported stolen in a ZIP code.
final class TheftAreaAnnotation: NSObject, MKAnnotation {
    let zip: TheftRiskMap.Zip
    var coordinate: CLLocationCoordinate2D { zip.coordinate }
    var title: String? { L("\(zip.n) bikes stolen in \(zip.zip)", "\(zip.n) bicis robadas en \(zip.zip)") }
    init(_ z: TheftRiskMap.Zip) { zip = z }

    var image: UIImage {
        let text = "🔓 \(zip.n)" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14, weight: .bold), .foregroundColor: UIColor.white]
        let s = text.size(withAttributes: attrs), size = CGSize(width: s.width + 18, height: 28)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), cornerRadius: 13)
            UIColor(red: 0.29, green: 0.34, blue: 0.41, alpha: 1).setFill(); p.fill()
            UIColor.white.setStroke(); p.lineWidth = 2; p.stroke()
            text.draw(at: CGPoint(x: 9, y: (size.height - s.height) / 2), withAttributes: attrs)
        }
    }
}

// MARK: - Cards

/// 0-10 scale with the grade marked.
struct TheftRiskBar: View {
    let score: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                LinearGradient(colors: stride(from: 0.0, through: 10, by: 2.5).map { Color(TheftRisk.uiColor($0)) },
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(Capsule()).frame(height: 8)
                Circle().fill(.white).overlay(Circle().stroke(Color(.label), lineWidth: 2))
                    .frame(width: 16, height: 16)
                    .offset(x: (g.size.width - 16) * min(max(score / 10, 0), 1))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// The index of a place, for the bike rack card, the route panel and the sheet.
struct TheftRiskCard: View {
    let coordinate: CLLocationCoordinate2D
    var style = RiskCardStyle.full
    @ObservedObject private var store = TheftRiskStore.shared

    private func count(_ r: TheftRisk, _ m: TheftRiskMap) -> String {
        r.thefts == 0
            ? L("No bikes reported stolen in ZIP code \(r.zip), \(m.period).", "Ninguna bici reportada robada en el código postal \(r.zip), \(m.period).")
            : L("\(r.thefts) bike\(r.thefts == 1 ? "" : "s") reported stolen in ZIP code \(r.zip), \(m.period).", "\(r.thefts) bici\(r.thefts == 1 ? "" : "s") reportada\(r.thefts == 1 ? "" : "s") robada\(r.thefts == 1 ? "" : "s") en el código postal \(r.zip), \(m.period).")
    }

    var body: some View {
        // Not a Group: an empty Group never runs .task, so the grade would never load.
        VStack(spacing: 0) {
            if let r = store.risk(at: coordinate), let m = store.map {
                switch style {
                case .line:
                    RiskLine(title: L("Bike theft risk", "Riesgo de robo de bicis"), value: "\(r.text)/10 · \(r.label)")
                case .info:
                    VStack(alignment: .leading, spacing: 4) {
                        Divider().padding(.vertical, 4)
                        Text(L("Bike theft risk: \(r.text)/10", "Riesgo de robo de bicis: \(r.text)/10")).font(.subheadline.weight(.semibold))
                        if r.score >= 8 {
                            Text(L("Danger zone: use two good locks and don't leave the bike overnight.", "Zona peligrosa: usa dos buenos candados y no dejes la bici de noche.")).font(.footnote)
                        } else if r.score >= 6 {
                            Text(L("High risk: lock the frame and a wheel with a good lock.", "Riesgo alto: asegura el cuadro y una rueda con un buen candado.")).font(.footnote)
                        }
                        Text(count(r, m)).font(.footnote).foregroundStyle(.secondary)
                        if r.lowConfidence {
                            Text(L("Few reports here, so this is a rough estimate.", "Hay pocos reportes aquí: es una estimación aproximada."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Text(L("The grade is an estimate: 0 is the safest and 10 the most dangerous.", "La nota es una estimación: 0 es lo más seguro y 10 lo más peligroso."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                case .full:
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(L("Bike theft risk", "Riesgo de robo de bicis")).font(.headline)
                            Spacer()
                            Text(r.text).font(.title2.weight(.bold)).foregroundStyle(r.color).monospacedDigit()
                            Text("/ 10").font(.subheadline).foregroundStyle(.secondary)
                        }
                        TheftRiskBar(score: r.score)
                        if r.score >= 8 {
                            Label(L("Danger zone: use two good locks and don't leave the bike overnight.", "Zona peligrosa: usa dos buenos candados y no dejes la bici de noche."),
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                        } else if r.score >= 6 {
                            Label(L("High risk: lock the frame and a wheel with a good lock.", "Riesgo alto: asegura el cuadro y una rueda con un buen candado."),
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                        } else {
                            Text(r.label).font(.subheadline.weight(.semibold))
                        }
                        Text(count(r, m))
                            .font(.caption).foregroundStyle(.secondary)
                        if r.lowConfidence {
                            Text(L("Few reports here, so this is a rough estimate.", "Hay pocos reportes aquí: es una estimación aproximada."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .task { await store.loadIfNeeded() }
    }
}

struct TheftSpot: Identifiable {
    let coordinate: CLLocationCoordinate2D
    /// Set when a ZIP code summary was tapped: its grade changes from block to block.
    var zip: TheftRiskMap.Zip?
    var id: String { "\(zip?.zip ?? "")\(coordinate.latitude),\(coordinate.longitude)" }
}

/// Opened by tapping a ZIP code summary, or any place while the risk map is on.
struct TheftAreaSheet: View {
    let spot: TheftSpot
    @ObservedObject var appState: AppState
    @ObservedObject private var store = TheftRiskStore.shared
    @Environment(\.dismiss) private var dismiss

    private var zip: String? { spot.zip?.zip ?? store.risk(at: spot.coordinate)?.zip }
    /// Reports of the period in this ZIP code, newest first.
    private var reports: [POI] {
        guard let zip, let from = store.map?.from else { return [] }
        return appState.pois.filter { p in
            guard p.id.hasPrefix("bikeindex:"), p.description.contains(zip), let d = Self.day(p) else { return false }
            return d >= from
        }.sorted { (Self.day($0) ?? "") > (Self.day($1) ?? "") }
    }
    /// "Stolen 2026-11-03 • ..." -> "2026-11-03"
    private static func day(_ p: POI) -> String? {
        p.description.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression).map { String(p.description[$0]) }
    }
    private static func nice(_ iso: String) -> String {
        let i = DateFormatter(); i.locale = Locale(identifier: "en_US_POSIX"); i.dateFormat = "yyyy-MM-dd"
        guard let d = i.date(from: iso) else { return iso }
        return d.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: .app))
    }
    private static func link(_ p: POI) -> URL? { URL(string: "https://bikeindex.org/bikes/" + p.id.dropFirst("bikeindex:".count)) }

    var body: some View {
        NavigationStack {
            List {
                if let z = spot.zip, let m = store.map {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("\(z.n) bike\(z.n == 1 ? "" : "s") reported stolen", "\(z.n) bici\(z.n == 1 ? "" : "s") reportada\(z.n == 1 ? "" : "s") robada\(z.n == 1 ? "" : "s")")).font(.title2.weight(.bold))
                            Text(L("ZIP code \(z.zip) · \(m.period)", "Código postal \(z.zip) · \(m.period)")).foregroundStyle(.secondary)
                        }
                        if !(appState.layerVisibility[theftRiskLayerKey] ?? false) { Button {
                            appState.setLayer(theftRiskLayerKey, true)
                            dismiss()
                        } label: { Label(L("See the safer streets on the risk map", "Ver las calles más seguras en el mapa de riesgo"), systemImage: "map") } }
                    }
                } else {
                    Section {
                        TheftRiskCard(coordinate: spot.coordinate)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                }
                if !reports.isEmpty {
                    Section(L("Latest reports in this ZIP code", "Últimos reportes en este código postal")) {
                        ForEach(reports.prefix(30)) { p in
                            Button { if let u = Self.link(p) { UIApplication.shared.open(u) } } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.title.replacingOccurrences(of: "Stolen: ", with: "")).foregroundStyle(Color(.label))
                                        Text(Self.nice(Self.day(p) ?? "")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right.square").foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
                Section {
                    Text(L("How it works: 0 is the safest and 10 the most dangerous. An 8 means the area has more thefts than about 80% of the parking spots around DC. It uses the bikes reported stolen to Bike Index and, inside DC, the theft reports of the police (MPD) of the past 12 months, and is updated every month. It is an estimate, not an official statistic.",
                           "Cómo funciona: 0 es lo más seguro y 10 lo más peligroso. Un 8 significa que la zona tiene más robos que cerca del 80% de los lugares para estacionar en el área de DC. Usa las bicis reportadas robadas en Bike Index y, dentro de DC, los reportes de robo de la policía (MPD) de los últimos 12 meses, y se actualiza cada mes. Es una estimación, no una estadística oficial."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(spot.zip == nil ? L("Parking here", "Estacionar aquí") : L("Stolen bikes", "Bicis robadas"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("Close", "Cerrar")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Scale shown on the map while the risk map is on.
struct TheftRiskLegend: View {
    @ObservedObject var appState: AppState
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Bike theft risk · tap a place to see its grade", "Riesgo de robo · toca un lugar para ver su nota"))
                    .font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 6) {
                    Text("0").font(.caption2)
                    LinearGradient(colors: stride(from: 0.0, through: 10, by: 2.5).map { Color(TheftRisk.uiColor($0)) },
                                   startPoint: .leading, endPoint: .trailing).frame(height: 7).clipShape(Capsule())
                    Text("10").font(.caption2)
                }
            }
            Button { appState.layerVisibility[theftRiskLayerKey] = false } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
            }
            .accessibilityLabel(L("Hide the risk map", "Ocultar el mapa de riesgo"))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
