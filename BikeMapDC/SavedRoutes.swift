import SwiftUI
import CoreLocation
import Combine
import Supabase

// MARK: - Rotas salvas (sql/22_community_features.sql, section D)
//
// Plain table `saved_routes` (RLS: own rows only, max 20 per person).
// from_lat/from_lng null = "Minha localização".

struct SavedRoute: Decodable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let from_name: String?
    let from_lat: Double?
    let from_lng: Double?
    let to_name: String
    let to_lat: Double
    let to_lng: Double
    let created_at: Date?

    var fromCoordinate: CLLocationCoordinate2D? {
        guard let from_lat, let from_lng else { return nil }
        return .init(latitude: from_lat, longitude: from_lng)
    }
    var toCoordinate: CLLocationCoordinate2D { .init(latitude: to_lat, longitude: to_lng) }
    var fromLabel: String { fromCoordinate == nil ? L("My location", "Mi ubicación") : (from_name ?? L("My location", "Mi ubicación")) }
    var subtitle: String { "\(fromLabel) → \(to_name)" }
}

final class SavedRoutesStore: ObservableObject {
    static let shared = SavedRoutesStore()
    @Published private(set) var routes: [SavedRoute] = []

    private struct NewRoute: Encodable {
        let name: String
        let from_name: String?
        let from_lat: Double?
        let from_lng: Double?
        let to_name: String
        let to_lat: Double
        let to_lng: Double
    }

    func load() async {
        guard (try? await supabase.auth.session) != nil else { routes = []; return }
        do {
            routes = try await supabase.from("saved_routes").select()
                .order("created_at", ascending: false).execute().value
        } catch {
            print("saved_routes load error: \(error)")
        }
    }

    /// True when this plan (same start and end) is already saved.
    func isSaved(_ plan: RoutePlan) -> Bool {
        let mine = plan.originName == L("My location", "Mi ubicación")
        return routes.contains { r in
            abs(r.to_lat - plan.destination.latitude) < 0.00005
                && abs(r.to_lng - plan.destination.longitude) < 0.00005
                && (mine ? r.fromCoordinate == nil
                         : (r.from_lat.map { abs($0 - plan.origin.latitude) < 0.00005 } ?? false
                            && r.from_lng.map { abs($0 - plan.origin.longitude) < 0.00005 } ?? false))
        }
    }

    /// Returns nil on success, otherwise a message for the person.
    func save(name: String, plan: RoutePlan) async -> String? {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !clean.isEmpty else { return L("Give the route a name.", "Ponle un nombre a la ruta.") }
        let mine = plan.originName == L("My location", "Mi ubicación")
        let row = NewRoute(name: clean,
                           from_name: mine ? nil : plan.originName,
                           from_lat: mine ? nil : plan.origin.latitude,
                           from_lng: mine ? nil : plan.origin.longitude,
                           to_name: plan.destinationName,
                           to_lat: plan.destination.latitude,
                           to_lng: plan.destination.longitude)
        do {
            try await supabase.from("saved_routes").insert(row).execute()
            await load()
            return nil
        } catch {
            if "\(error)".contains("saved_routes_limit") {
                return L("You already have 20 saved routes. Delete one to save another.", "Ya tienes 20 rutas guardadas. Elimina una para guardar otra.")
            }
            return L("Couldn't save the route. Try again.", "No se pudo guardar la ruta. Inténtalo de nuevo.")
        }
    }

    func delete(_ route: SavedRoute) async {
        routes.removeAll { $0.id == route.id }
        do {
            try await supabase.from("saved_routes").delete().eq("id", value: route.id).execute()
        } catch {
            await load()
        }
    }
}

/// "☆ Salvar rota" button for the route panel; asks for "Nome da rota".
struct SaveRouteButton: View {
    @ObservedObject var appState: AppState
    let plan: RoutePlan
    @ObservedObject private var store = SavedRoutesStore.shared
    @State private var asking = false
    @State private var name = ""
    @State private var saving = false

    var body: some View {
        let saved = store.isSaved(plan)
        Button {
            guard appState.currentUserId != nil else {
                appState.showToast(L("Sign in to save routes.", "Inicia sesión para guardar rutas."))
                return
            }
            name = ""
            asking = true
        } label: {
            Text(saved ? L("★ Route saved", "★ Ruta guardada") : L("☆ Save route", "☆ Guardar ruta"))
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .tint(saved ? .yellow : .blue)
        .disabled(saved || saving)
        .task { if store.routes.isEmpty { await store.load() } }
        .alert(L("Route name", "Nombre de la ruta"), isPresented: $asking) {
            TextField(L("Home → Work", "Casa → Trabajo"), text: $name)
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
            Button(L("Save", "Guardar")) {
                saving = true
                Task {
                    let err = await store.save(name: name, plan: plan)
                    saving = false
                    appState.showToast(err ?? L("Route saved.", "Ruta guardada."))
                }
            }
        }
    }
}
