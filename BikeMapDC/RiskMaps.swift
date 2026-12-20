import SwiftUI
import MapKit
import Combine
import Supabase

// MARK: - Risk maps (0 to 10) by area
//
// The server makes one document a month per city (crash_risk_maps and
// theft_risk_maps) with the past 12 months: a 0-10 grade for areas of about
// 400 m. The grade compares the areas of the city with each other.

private func tr(_ pt: String, _ en: String, _ es: String) -> String { L(en, es) }
private var riskLocale: Locale { .app }

enum RiskKind: String, CaseIterable, Identifiable {
    case crash, theft
    var id: String { rawValue }
    static let shown: [RiskKind] = [.crash]   // thefts: TheftRisk.swift
    var layerKey: String { rawValue + "_risk" }
    var table: String { rawValue + "_risk_maps" }
    var icon: String { self == .crash ? "🚦" : "🔐" }

    var layerTitle: String {
        self == .crash ? tr("Índice de acidentes (0 a 10)", "Crash index (0 to 10)", "Índice de accidentes (0 a 10)")
                       : tr("Índice de furto (0 a 10)", "Theft index (0 to 10)", "Índice de robo (0 a 10)")
    }
    var title: String {
        self == .crash ? tr("Risco de acidente", "Crash risk", "Riesgo de accidente")
                       : tr("Risco de furto de bicicleta", "Bike theft risk", "Riesgo de robo de bicis")
    }
    var legend: String {
        self == .crash ? tr("Acidentes com ciclistas · toque num lugar para ver a nota", "Cyclist crashes · tap a place to see its grade", "Accidentes de ciclistas · toca un lugar para ver su nota")
                       : tr("Furto de bicicletas · toque num lugar para ver a nota", "Bike theft · tap a place to see its grade", "Robo de bicis · toca un lugar para ver su nota")
    }
    var how: String {
        let base = tr("Como funciona: 0 é o mais seguro e 10 o mais perigoso. Um 8 quer dizer que a área tem mais registros por perto do que cerca de 80% das áreas com registros. ",
                      "How it works: 0 is the safest and 10 the most dangerous. An 8 means there are more reports near this area than near about 80% of the areas with reports. ",
                      "Cómo funciona: 0 es lo más seguro y 10 lo más peligroso. Un 8 significa que hay más reportes cerca de esta zona que cerca del 80% de las zonas con reportes. ")
        let src = self == .crash
            ? tr("Usa os acidentes com ciclistas do Infosiga-SP (Detran-SP) dos últimos 12 meses; feridos graves e mortes pesam mais. ",
                 "It uses the crashes that injured cyclists in DC's official data (Vision Zero) over the past 12 months; serious injuries and deaths count more. ",
                 "Usa los accidentes con ciclistas heridos de los datos oficiales de DC (Vision Zero) de los últimos 12 meses; los heridos graves y las muertes pesan más. ")
            : tr("Usa os furtos e roubos de bicicleta dos boletins de ocorrência (SSP-SP) dos últimos 12 meses. ",
                 "It uses the bike thefts reported in the past 12 months. ", "Usa los robos de bicis reportados en los últimos 12 meses. ")
        return base + src + tr("É atualizado todo mês. Lugares com muito movimento de bicicleta tendem a ter mais registros, e nem todo caso é registrado: é uma estimativa, não uma estatística oficial.",
                               "It is updated every month. Places with many riders tend to have more reports, and not every case is reported: it is an estimate, not an official statistic.",
                               "Se actualiza cada mes. Los lugares con muchos ciclistas suelen tener más reportes, y no todos los casos se reportan: es una estimación, no una estadística oficial.")
    }
}

struct RiskDoc: Decodable {
    let from, to: String          // "2025-11"
    let minLat, minLng, dLat, dLng: Double
    /// Areas without a cell: 0 (nothing happened near) or outside the data.
    let restIsZero: Bool?
    let cells: [[Int]]            // row, column, grade x 10, reports within 400 m, (crashes) deaths

    static func month(_ s: String) -> String {
        let p = s.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, let d = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: 1)) else { return s }
        let f = DateFormatter(); f.locale = riskLocale; f.dateFormat = tr("MMMM 'de' yyyy", "MMMM yyyy", "MMMM yyyy")
        return f.string(from: d)
    }
    var period: String { tr("\(Self.month(from)) a \(Self.month(to))", "\(Self.month(from)) to \(Self.month(to))", "\(Self.month(from)) a \(Self.month(to))") }
}

struct AreaRisk {
    let score: Double
    let reports, deaths: Int
    var text: String { String(format: "%.1f", locale: riskLocale, score) }
    var label: String {
        switch score {
        case ..<2: return tr("Muito baixo", "Very low", "Muy bajo")
        case ..<4: return tr("Baixo", "Low", "Bajo")
        case ..<6: return tr("Médio", "Medium", "Medio")
        case ..<8: return tr("Alto", "High", "Alto")
        default:   return tr("Muito alto", "Very high", "Muy alto")
        }
    }
    /// Green (0) to yellow (5) to red (10).
    static func color(_ score: Double) -> UIColor {
        let t = min(max(score / 10, 0), 1)
        return UIColor(hue: 0.36 * (1 - t), saturation: 0.85, brightness: t < 0.5 ? 0.72 + 0.4 * t : 0.92, alpha: 1)
    }
    static var gradient: LinearGradient {
        LinearGradient(colors: stride(from: 0.0, through: 10, by: 2.5).map { Color(color($0)) }, startPoint: .leading, endPoint: .trailing)
    }
}

@MainActor
final class RiskStore: ObservableObject {
    static let crash = RiskStore(.crash), theft = RiskStore(.theft)
    static func of(_ k: RiskKind) -> RiskStore { k == .crash ? crash : theft }
    let kind: RiskKind
    @Published private(set) var doc: RiskDoc?
    private var grid: [Int: [Int]] = [:]
    private var rows = 0, cols = 0, loaded = false
    private init(_ k: RiskKind) { kind = k }
    private var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(kind.table + ".json")
    }

    func loadIfNeeded() async {
        guard !loaded else { return }
        loaded = true
        if doc == nil, let d = try? Data(contentsOf: cacheURL), let m = try? JSONDecoder().decode(RiskDoc.self, from: d) { set(m) }
        struct Row: Codable { let data: JSONObject }
        do {
            let r: [Row] = try await supabase.from(kind.table).select("data").eq("city", value: appCity).execute().value
            guard let r = r.first else { return }
            let d = try JSONEncoder().encode(r.data)
            set(try JSONDecoder().decode(RiskDoc.self, from: d))
            try? d.write(to: cacheURL)
        } catch { loaded = false; print("risk map error: \(error)") }
    }

    private func set(_ m: RiskDoc) {
        let ok = m.cells.filter { $0.count >= 4 }
        grid = Dictionary(ok.map { ($0[0] * 10_000 + $0[1], $0) }, uniquingKeysWith: { a, _ in a })
        rows = (ok.map { $0[0] }.max() ?? 0) + 1; cols = (ok.map { $0[1] }.max() ?? 0) + 1
        doc = m
    }

    /// The grade of any place; nil outside the data.
    func risk(at c: CLLocationCoordinate2D) -> AreaRisk? {
        guard let m = doc, c.latitude >= m.minLat, c.longitude >= m.minLng else { return nil }
        let r = Int((c.latitude - m.minLat) / m.dLat), k = Int((c.longitude - m.minLng) / m.dLng)
        if let g = grid[r * 10_000 + k], k < 10_000 { return AreaRisk(score: Double(g[2]) / 10, reports: g[3], deaths: g.count > 4 ? g[4] : 0) }
        return m.restIsZero == true && r < rows && k < cols ? AreaRisk(score: 0, reports: 0, deaths: 0) : nil
    }
}

// MARK: - Coloured areas

final class AreaRiskOverlay: NSObject, MKOverlay {
    let cells: [(rect: MKMapRect, color: CGColor)]
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(_ m: RiskDoc) {
        var all = MKMapRect.null
        cells = m.cells.filter { $0.count >= 4 }.map { c in
            let a = MKMapPoint(.init(latitude: m.minLat + Double(c[0] + 1) * m.dLat, longitude: m.minLng + Double(c[1]) * m.dLng))
            let b = MKMapPoint(.init(latitude: m.minLat + Double(c[0]) * m.dLat, longitude: m.minLng + Double(c[1] + 1) * m.dLng))
            let r = MKMapRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            all = all.union(r)
            return (r, AreaRisk.color(Double(c[2]) / 10).withAlphaComponent(0.38).cgColor)
        }
        boundingMapRect = all
        coordinate = MKMapPoint(x: all.midX, y: all.midY).coordinate
    }
}

final class AreaRiskRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        guard let o = overlay as? AreaRiskOverlay else { return }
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

/// Keeps the coloured areas of the map in step with the layers panel.
@MainActor
final class RiskMapSync {
    private var overlays: [RiskKind: AreaRiskOverlay] = [:]
    private var stamps: [RiskKind: String] = [:]
    private var watches: [RiskKind: AnyCancellable] = [:]

    func sync(_ mapView: MKMapView, _ visible: @escaping (RiskKind) -> Bool) {
        for k in RiskKind.shown {
            let store = RiskStore.of(k), on = visible(k)
            if on, watches[k] == nil {
                watches[k] = store.$doc.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak mapView] _ in
                    if let mapView { self?.sync(mapView, visible) }
                }
                Task { await store.loadIfNeeded() }
            }
            let stamp = store.doc.map { "\($0.from)\($0.to)\($0.cells.count)" }
            if let o = overlays[k], !on || stamp != stamps[k] { mapView.removeOverlay(o); overlays[k] = nil }
            if on, overlays[k] == nil, let d = store.doc {
                let o = AreaRiskOverlay(d)
                mapView.insertOverlay(o, at: 0, level: .aboveRoads)
                overlays[k] = o; stamps[k] = stamp
                // MapKit often doesn't draw an area layer added while the map is still: ask for it.
                for s in [0.1, 0.6, 1.5] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak mapView, weak o] in
                        if let mapView, let o { mapView.renderer(for: o)?.setNeedsDisplay() }
                    }
                }
            }
        }
    }
}

extension AppState {
    /// The risk map on screen, if any (one at a time).
    var riskOnMap: RiskKind? { RiskKind.shown.first { layerVisibility[$0.layerKey] ?? false } }
}

// MARK: - Cards

/// How much a risk card shows: one line on the place card, the details in its
/// info button, everything when a place is tapped on the risk map.
enum RiskCardStyle { case line, info, full }

/// "Bike theft risk      6.4/10 · High"
struct RiskLine: View {
    let title, value: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { name; Spacer(minLength: 8); grade }
            VStack(alignment: .leading, spacing: 2) { name; grade }
        }
        .lineLimit(1)
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
    private var name: some View { Text(title) }
    private var grade: some View { Text(value).fontWeight(.semibold).monospacedDigit() }
}

struct AreaRiskCard: View {
    let kind: RiskKind
    let coordinate: CLLocationCoordinate2D
    let style: RiskCardStyle
    @ObservedObject private var store: RiskStore

    init(kind: RiskKind, coordinate: CLLocationCoordinate2D, style: RiskCardStyle = .full) {
        self.kind = kind; self.coordinate = coordinate; self.style = style
        store = RiskStore.of(kind)
    }

    private func count(_ r: AreaRisk, _ period: String) -> String {
        let n = r.reports, s = n == 1 ? "" : "s"
        if kind == .crash {
            let d = r.deaths, ds = d == 1 ? "" : "s"
            let dead = d == 0 ? "" : tr(", \(d) morte\(ds)", ", \(d) death\(ds)", ", \(d) muerte\(ds)")
            return n == 0 ? tr("Nenhum acidente com ciclista registrado a menos de 400 m, \(period).", "No cyclist crashes recorded within a quarter mile, \(period).", "Ningún accidente de ciclista registrado a menos de 400 m, \(period).")
                : tr("\(n) acidente\(s) com ciclista\(s) a menos de 400 m\(dead), \(period).", "\(n) cyclist crash\(n == 1 ? "" : "es") within a quarter mile\(dead), \(period).", "\(n) accidente\(s) de ciclista\(s) a menos de 400 m\(dead), \(period).")
        }
        return n == 0 ? tr("Nenhum furto de bicicleta registrado a menos de 400 m, \(period).", "No bike thefts recorded within a quarter mile, \(period).", "Ningún robo de bici registrado a menos de 400 m, \(period).")
            : tr("\(n) furto\(s) ou roubo\(s) de bicicleta a menos de 400 m, \(period).", "\(n) bike theft\(s) within a quarter mile, \(period).", "\(n) robo\(s) de bici a menos de 400 m, \(period).")
    }
    private var fewReports: String { tr("Poucos registros aqui: é uma estimativa aproximada.", "Few reports here, so this is a rough estimate.", "Hay pocos reportes aquí: es una estimación aproximada.") }
    private func warning(_ r: AreaRisk) -> String? {
        guard r.score >= 6 else { return nil }
        if kind == .crash {
            return r.score >= 8 ? tr("Área perigosa: vá devagar e prefira a ciclovia ou ruas calmas.", "Dangerous area: slow down and use protected lanes or quiet streets.", "Zona peligrosa: ve despacio y usa ciclovías o calles tranquilas.")
                : tr("Risco alto: atenção redobrada nos cruzamentos.", "High risk: take extra care at intersections.", "Riesgo alto: más atención en los cruces.")
        }
        return r.score >= 8 ? tr("Área perigosa: use duas boas trancas e não deixe a bicicleta à noite.", "Danger zone: use two good locks and don't leave the bike overnight.", "Zona peligrosa: usa dos buenos candados y no dejes la bici de noche.")
            : tr("Risco alto: prenda o quadro e uma roda com uma boa tranca.", "High risk: lock the frame and a wheel with a good lock.", "Riesgo alto: asegura el cuadro y una rueda con un buen candado.")
    }

    var body: some View {
        // Not a Group: an empty Group never runs .task, so the grade would never load.
        VStack(spacing: 0) {
            if let r = store.risk(at: coordinate), let m = store.doc {
                switch style {
                case .line:
                    RiskLine(title: kind.title, value: "\(r.text)/10 · \(r.label)")
                case .info:
                    VStack(alignment: .leading, spacing: 4) {
                        Divider().padding(.vertical, 4)
                        Text("\(kind.title): \(r.text)/10").font(.subheadline.weight(.semibold))
                        if let w = warning(r) { Text(w).font(.footnote) }
                        Text(count(r, m.period)).font(.footnote).foregroundStyle(.secondary)
                        if r.score > 0, r.reports < 3 { Text(fewReports).font(.footnote).foregroundStyle(.secondary) }
                        Text(tr("A nota é uma estimativa: 0 é o mais seguro e 10 o mais perigoso.", "The grade is an estimate: 0 is the safest and 10 the most dangerous.", "La nota es una estimación: 0 es lo más seguro y 10 lo más peligroso."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                case .full:
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(kind.title).font(.headline)
                            Spacer()
                            Text(r.text).font(.title2.weight(.bold)).foregroundStyle(Color(AreaRisk.color(r.score))).monospacedDigit()
                            Text("/ 10").font(.subheadline).foregroundStyle(.secondary)
                        }
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                AreaRisk.gradient.clipShape(Capsule()).frame(height: 8)
                                Circle().fill(.white).overlay(Circle().stroke(Color(.label), lineWidth: 2)).frame(width: 16, height: 16)
                                    .offset(x: (g.size.width - 16) * min(max(r.score / 10, 0), 1))
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(height: 18).accessibilityHidden(true)
                        if let w = warning(r) {
                            Label(w, systemImage: "exclamationmark.triangle.fill").font(.subheadline.weight(.semibold))
                                .foregroundStyle(r.score >= 8 ? .red : .orange)
                        } else {
                            Text(r.label).font(.subheadline.weight(.semibold))
                        }
                        Text(count(r, m.period)).font(.caption).foregroundStyle(.secondary)
                        if r.score > 0, r.reports < 3 {
                            Text(fewReports)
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

struct RiskSpot: Identifiable {
    let kind: RiskKind
    let coordinate: CLLocationCoordinate2D
    var id: String { "\(kind.rawValue)\(coordinate.latitude),\(coordinate.longitude)" }
}

/// Opened by tapping a place while a risk map is on.
struct RiskSpotSheet: View {
    let spot: RiskSpot
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AreaRiskCard(kind: spot.kind, coordinate: spot.coordinate)
                    Text(spot.kind.how).font(.footnote).foregroundStyle(.secondary)
                }
                .padding()
            }
            .navigationTitle(tr("Este lugar", "This place", "Este lugar"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(tr("Fechar", "Close", "Cerrar")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Scale shown on the map while a risk map is on.
struct RiskLegend: View {
    let kind: RiskKind
    @ObservedObject var appState: AppState
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.legend).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 6) {
                    Text("0").font(.caption2)
                    AreaRisk.gradient.frame(height: 7).clipShape(Capsule())
                    Text("10").font(.caption2)
                }
            }
            Button { appState.layerVisibility[kind.layerKey] = false } label: {
                Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary)
            }
            .accessibilityLabel(tr("Esconder o mapa de risco", "Hide the risk map", "Ocultar el mapa de riesgo"))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
