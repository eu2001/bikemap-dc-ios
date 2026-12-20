import SwiftUI
import Supabase

// MARK: - Avaliar bicicletário (sql/22_community_features.sql, section B)
//
// Quick check of a bike rack / bike-sharing station: is it safe, covered,
// was there space? Summary of the last 180 days in the point card.

struct PoiCheckSummary: Decodable, Equatable {
    let checks: Int
    let safe_yes: Int
    let safe_no: Int
    let covered_yes: Int
    let covered_no: Int
    let space_yes: Int
    let space_no: Int
    let last_check: Date?
    let my_last: Date?
}

enum PoiCheckAPI {
    struct Poi: Encodable { let p_poi: String }
    /// nil = "Não sei"; sent as JSON null so the RPC signature matches.
    struct Check: Encodable {
        let p_poi: String
        let p_safe: Bool?
        let p_covered: Bool?
        let p_space: Bool?
        enum CodingKeys: String, CodingKey { case p_poi, p_safe, p_covered, p_space }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(p_poi, forKey: .p_poi)
            try c.encode(p_safe, forKey: .p_safe)
            try c.encode(p_covered, forKey: .p_covered)
            try c.encode(p_space, forKey: .p_space)
        }
    }

    static func summary(_ poiId: String) async throws -> PoiCheckSummary? {
        let rows: [PoiCheckSummary] = try await supabase.rpc("poi_check_summary", params: Poi(p_poi: poiId))
            .execute().value
        return rows.first
    }
    static func check(_ poiId: String, safe: Bool?, covered: Bool?, space: Bool?) async throws {
        try await supabase.rpc("check_poi", params: Check(p_poi: poiId, p_safe: safe,
                                                          p_covered: covered, p_space: space)).execute()
    }
}

/// Section in the point card: "Como está este bicicletário?"
struct PoiCheckSection: View {
    let poi: POI
    @ObservedObject var appState: AppState
    @State private var summary: PoiCheckSummary?
    @State private var showSheet = false
    @State private var signedOutAlert = false
    @State private var thanks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("How is this bike rack?", "¿Cómo está este biciestacionamiento?"))
                .font(.headline)

            if let s = summary {
                if s.checks == 0 {
                    Text(L("No ratings yet.", "Aún sin calificaciones."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        row(L("🔒 Secure", "🔒 Seguro"), percent(s.safe_yes, s.safe_no))
                        row(L("☂️ Covered", "☂️ Techado"), majority(s.covered_yes, s.covered_no))
                        row(L("🅿️ Usually has space", "🅿️ Suele haber lugar"), percent(s.space_yes, s.space_no))
                    }
                    if let last = s.last_check {
                        Text(L("Last confirmed: \(daysAgo(last)) (by \(s.checks) \(s.checks == 1 ? "person" : "people"))", "Última confirmación: \(daysAgo(last)) (por \(s.checks) persona\(s.checks == 1 ? "" : "s"))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, alignment: .leading)
            }

            if thanks {
                Label(L("Thanks for rating!", "¡Gracias por calificar!"), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                    .transition(.opacity)
            }

            Button {
                if appState.currentUserId == nil { signedOutAlert = true } else { showSheet = true }
            } label: {
                Label(L("Rate now", "Calificar ahora"), systemImage: "checkmark.seal")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .tint(.green)
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        .task(id: poi.id) { await load() }
        .sheet(isPresented: $showSheet) {
            PoiCheckSheet(poiId: poi.id) {
                Task { await load() }
                withAnimation { thanks = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                    withAnimation { thanks = false }
                }
            }
        }
        .alert(L("Sign in to rate.", "Inicia sesión para calificar."), isPresented: $signedOutAlert) {
            Button("OK") {}
        }
    }

    private func load() async {
        if let s = try? await PoiCheckAPI.summary(poi.id) {
            summary = s
        } else if summary == nil {
            summary = PoiCheckSummary(checks: 0, safe_yes: 0, safe_no: 0, covered_yes: 0, covered_no: 0,
                                      space_yes: 0, space_no: 0, last_check: nil, my_last: nil)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            Text(value).font(.subheadline.weight(.semibold))
        }
    }

    private func percent(_ yes: Int, _ no: Int) -> String {
        guard yes + no > 0 else { return "—" }
        return "\(Int((Double(yes) / Double(yes + no) * 100).rounded()))%"
    }

    private func majority(_ yes: Int, _ no: Int) -> String {
        guard yes + no > 0 else { return "—" }
        return yes >= no ? L("Yes", "Sí") : "No"
    }

    private func daysAgo(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day],
                                                   from: Calendar.current.startOfDay(for: date),
                                                   to: Calendar.current.startOfDay(for: Date())).day ?? 0
        if days <= 0 { return L("today", "hoy") }
        return L("\(days) day\(days == 1 ? "" : "s") ago", "hace \(days) día\(days == 1 ? "" : "s")")
    }
}

/// Sheet "Avaliar bicicletário": three questions, each Sim / Não / Não sei.
struct PoiCheckSheet: View {
    let poiId: String
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Answer: Hashable { case yes, no, unknown
        var value: Bool? { self == .yes ? true : self == .no ? false : nil }
    }
    @State private var safe: Answer = .unknown
    @State private var covered: Answer = .unknown
    @State private var space: Answer = .unknown
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                question(L("Is it safe to leave your bike here?", "¿Es seguro dejar la bici aquí?"), $safe)
                question(L("Is it covered?", "¿Está techado?"), $covered)
                question(L("Was there space?", "¿Había lugar?"), $space)
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
                Section {
                    Button {
                        send()
                    } label: {
                        Group {
                            if sending { ProgressView() } else { Text(L("Send", "Enviar")).fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(sending)
                }
            }
            .navigationTitle(L("Rate bike rack", "Calificar biciestacionamiento"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }

    private func question(_ title: String, _ value: Binding<Answer>) -> some View {
        Section(title) {
            Picker(title, selection: value) {
                Text(L("Yes", "Sí")).tag(Answer.yes)
                Text("No").tag(Answer.no)
                Text(L("Not sure", "No sé")).tag(Answer.unknown)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func send() {
        sending = true
        error = nil
        Task {
            do {
                try await PoiCheckAPI.check(poiId, safe: safe.value, covered: covered.value, space: space.value)
                dismiss()
                onDone()
            } catch {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
                sending = false
            }
        }
    }
}
