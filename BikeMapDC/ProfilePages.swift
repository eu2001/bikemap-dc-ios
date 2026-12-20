import SwiftUI

// Pages opened from "Meu Perfil" → "Só você vê".

/// "Ver mais (X)" / "Ver menos" under a list longer than `limit` rows.
struct SeeMoreButton: View {
    @Binding var expanded: Bool
    let total: Int
    var limit = 5
    var body: some View {
        if total > limit {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(expanded ? L("Show less", "Ver menos") : L("See more (\(total - limit))", "Ver más (\(total - limit))"))
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.blue)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderless)
        }
    }
}

struct MyBikesPage: View {
    @ObservedObject var appState: AppState
    @State private var showAddBike = false
    @State private var editingBike: BikeRow?
    @State private var posterBike: BikeRow?     // "Criar cartaz" (MissingPoster.swift)
    @State private var deletingBike: BikeRow?

    var body: some View {
        List {
            Section {
                ForEach(appState.bikes) { bikeRow($0) }
                Button { showAddBike = true } label: {
                    Label(appState.bikes.isEmpty ? L("Register your bike", "Registra tu bici") : L("Add new bike", "Agregar bici nueva"),
                          systemImage: "plus.circle.fill").fontWeight(.semibold)
                }
            } footer: {
                Text(L("Save your bike's details. If it's lost or stolen, you'll have everything you need to help recover it and alert the community.", "Guarda los datos de tu bici. Si se pierde o te la roban, tendrás toda la información para recuperarla y avisar a la comunidad."))
            }
        }
        .navigationTitle(L("My bikes", "Mis bicis"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await appState.fetchBikes() }
        .sheet(isPresented: $showAddBike) { BikeFormView(appState: appState) }
        .sheet(item: $editingBike) { BikeFormView(appState: appState, existing: $0) }
        .sheet(item: $posterBike) { MissingPosterSheet(bike: $0) }
        .alert(L("Remove bike?", "¿Quitar bici?"), isPresented: .init(
            get: { deletingBike != nil },
            set: { if !$0 { deletingBike = nil } }
        )) {
            Button(L("Cancel", "Cancelar"), role: .cancel) { deletingBike = nil }
            Button(L("Remove", "Quitar"), role: .destructive) {
                if let bike = deletingBike {
                    Task { try? await appState.deleteBike(bike) }
                    deletingBike = nil
                }
            }
        } message: {
            Text(L("Are you sure you want to remove \"\(deletingBike?.nickname ?? "")\"?", "¿Seguro que quieres quitar \"\(deletingBike?.nickname ?? "")\"?"))
        }
    }

    private func bikeRow(_ bike: BikeRow) -> some View {
        HStack(spacing: 12) {
            // Thumbnail
            Group {
                if let urlStr = bike.imageUrl, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { img in
                        img.resizable().scaledToFill()
                    } placeholder: {
                        Color(.systemGray5)
                    }
                } else {
                    Color(.systemGray5)
                        .overlay {
                            Image(systemName: "bicycle")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            // Info
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(bike.nickname).font(.subheadline.weight(.semibold))
                    if appState.selectedBikeId == bike.id.uuidString {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.orange)
                            .accessibilityLabel(L("Main bike", "Bici principal"))
                    }
                }
                HStack(spacing: 6) {
                    if !bike.brand.isEmpty { Text(bike.brand).font(.caption).foregroundStyle(.secondary) }
                    if !bike.color.isEmpty { Text("· \(bike.color)").font(.caption).foregroundStyle(.secondary) }
                    if !bike.aro.isEmpty   { Text("· \(bike.aro)").font(.caption).foregroundStyle(.secondary) }
                }
                if !bike.serialNumber.isEmpty {
                    Text(L("Serial no.: \(bike.serialNumber)", "N.º de serie: \(bike.serialNumber)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !bike.details.isEmpty {
                    Text(bike.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            // Edit / delete menu
            Menu {
                Button { editingBike = bike } label: {
                    Label(L("Edit", "Editar"), systemImage: "pencil")
                }
                Button { posterBike = bike } label: {
                    Label(L("Create poster", "Crear cartel"), systemImage: "doc.richtext")
                }
                Button(role: .destructive) { deletingBike = bike } label: {
                    Label(L("Remove", "Quitar"), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

struct MyFavoritesPage: View {
    @ObservedObject var appState: AppState

    private var favoritePOIs: [POI] {
        appState.pois
            .filter { appState.favoriteIds.contains($0.id) }
            .sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        List {
            if favoritePOIs.isEmpty {
                Text(L("Tap the ♥︎ on a bike rack, shop, shower or other place to save it here.", "Toca el ♥︎ de un biciestacionamiento, tienda, regadera u otro lugar para guardarlo aquí."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(favoritePOIs) { favoriteRow($0) }
        }
        .navigationTitle(L("My favorites", "Mis favoritos"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func favoriteRow(_ poi: POI) -> some View {
        HStack(spacing: 12) {
            Button {
                // Show it on the map.
                appState.selectedTab = .map
                appState.centerOnCoordinate = poi.coordinate
                appState.selectedPOI = poi
            } label: {
                HStack(spacing: 12) {
                    Text(poi.poiType.emoji)
                        .font(.title3)
                        .frame(width: 36, height: 36)
                        .background(Color(poi.poiType.uiColor).opacity(0.15),
                                    in: RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(poi.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(2)
                            .foregroundStyle(Color(.label))
                        Text(poi.poiType.label)
                            .font(.caption)
                            .foregroundStyle(Color(.secondaryLabel))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)

            Button {
                appState.toggleFavorite(poi)
            } label: {
                Image(systemName: "heart.fill")
                    .foregroundStyle(.pink)
                    .padding(6)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L("Remove from favorites", "Quitar de favoritos"))
        }
        .padding(.vertical, 2)
    }
}

struct MyContributionsPage: View {
    @ObservedObject var appState: AppState

    var body: some View {
        List {
            Section {
                if appState.userPOIs.isEmpty {
                    Text(L("You haven't added any places to the map yet.", "Aún no has agregado lugares al mapa.")).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(appState.userPOIs) { poi in
                    // Only points already on the map can be opened.
                    let onMap = appState.pois.contains { $0.id == poi.id }
                    Button {
                        appState.selectedTab = .map
                        appState.centerOnCoordinate = poi.coordinate
                        appState.selectedPOI = poi
                    } label: {
                        HStack(spacing: 12) {
                            Text(poi.poiType.emoji)
                                .font(.title3)
                                .frame(width: 36, height: 36)
                                .background(Color(poi.poiType.uiColor).opacity(0.15),
                                            in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(poi.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                    .foregroundStyle(Color(.label))
                                Text(onMap ? poi.poiType.label : poi.poiType.label + L(" · pending approval", " · pendiente de aprobación"))
                                    .font(.caption)
                                    .foregroundStyle(onMap ? Color(.secondaryLabel) : .orange)
                                if let date = poi.createdAt {
                                    Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: .app)))
                                        .font(.caption).foregroundStyle(Color(.secondaryLabel))
                                }
                            }
                            Spacer()
                            if onMap { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!onMap)
                }
            }
        }
        .navigationTitle(L("My contributions", "Mis contribuciones"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await appState.fetchUserPOIs() }
    }
}
