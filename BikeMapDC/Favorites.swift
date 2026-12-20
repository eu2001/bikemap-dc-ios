import SwiftUI
import Supabase

/// Favorite places (bicicletário, estação, loja, reparo, bomba, chuveiro).
/// Private to each person; stored in public.poi_favorites.
extension POIType {
    var canBeFavorite: Bool {
        [.secure_parking, .capital_bikeshare, .bike_shop, .fixit_stand, .trail_access, .water_fill, .restroom,
         .metrorail, .commuter_rail, .rec_center, .landmark].contains(self)
    }
}

extension AppState {
    private struct FavRow: Codable { let poi_id: String }
    private struct NewFav: Encodable { let user_id: String; let poi_id: String }

    func loadFavorites() async {
        do {
            let rows: [FavRow] = try await supabase.from("poi_favorites")
                .select("poi_id").execute().value
            await MainActor.run { self.favoriteIds = Set(rows.map(\.poi_id)) }
        } catch {
            print("loadFavorites error: \(error)")
        }
    }

    func isFavorite(_ poi: POI) -> Bool { favoriteIds.contains(poi.id) }

    /// Optimistic toggle; goes back if the server refuses.
    @MainActor func toggleFavorite(_ poi: POI) {
        guard let uid = currentUserId else {
            showToast(L("Sign in to save favorites.", "Inicia sesión para guardar favoritos."))
            return
        }
        let wasFav = favoriteIds.contains(poi.id)
        if wasFav { favoriteIds.remove(poi.id) } else { favoriteIds.insert(poi.id) }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            do {
                if wasFav {
                    try await supabase.from("poi_favorites").delete()
                        .eq("poi_id", value: poi.id).execute()
                } else {
                    try await supabase.from("poi_favorites")
                        .insert(NewFav(user_id: uid.uuidString.lowercased(), poi_id: poi.id)).execute()
                }
            } catch {
                await MainActor.run {
                    if wasFav { self.favoriteIds.insert(poi.id) } else { self.favoriteIds.remove(poi.id) }
                    self.showToast(L("Couldn't save the favorite.", "No se pudo guardar el favorito."))
                }
            }
        }
    }
}

/// Heart button used on the point card.
struct FavoriteButton: View {
    let poi: POI
    @ObservedObject var appState: AppState

    var body: some View {
        let fav = appState.isFavorite(poi)
        Button {
            appState.toggleFavorite(poi)
        } label: {
            Image(systemName: fav ? "heart.fill" : "heart")
                .font(.title2)
                .foregroundStyle(fav ? Color.pink : Color.secondary)
                .frame(width: 52, height: 52)
                .background(Color(.secondarySystemBackground), in: Circle())
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fav ? L("Remove from favorites", "Quitar de favoritos") : L("Add to favorites", "Agregar a favoritos"))
    }
}
