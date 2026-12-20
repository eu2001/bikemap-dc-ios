import SwiftUI

struct LayersPanelView: View {
    @ObservedObject var appState: AppState
    @State private var showFurtoAlert    = false
    @State private var showTypePicker    = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // MARK: Header
            HStack {
                Label(L("Bike map", "Mapa ciclista"), systemImage: "bicycle")
                    .font(.headline).fontWeight(.bold)
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        appState.showSidebar = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(7)
                        .background(Color(.systemGray5), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .padding(.top, 8)

            Divider()

            // MARK: Layer list
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {

                    sectionLabel(L("Safety", "Seguridad"), icon: "shield.lefthalf.filled")

                    // Crash index from 0 to 10 (RiskMaps.swift).
                    ForEach(RiskKind.shown) { kind in
                        layerRow(key: kind.layerKey, label: kind.layerTitle, tint: .green) {
                            Text(kind.icon).frame(width: 28)
                        }
                    }

                    // Theft risk from 0 to 10 (TheftRisk.swift).
                    layerRow(key: theftRiskLayerKey, label: L("Theft risk map (0 to 10)", "Mapa de riesgo de robo (0 a 10)"),
                             tint: .green) {
                        Text("🔐").frame(width: 28)
                    }

                    Divider().padding(.top, 4)
                    sectionLabel(L("Bike infrastructure", "Infraestructura ciclista"), icon: "road.lanes")

                    ForEach(InfraType.allCases, id: \.rawValue) { type in
                        layerRow(key: type.rawValue, label: type.label,
                                 tint: type.color) {
                            legendLine(color: type.color, dashed: type.dashPattern != nil)
                                .frame(width: 28)
                        }
                    }

                    Divider().padding(.top, 4)
                    sectionLabel(L("Points of interest", "Puntos de interés"), icon: "mappin.and.ellipse")

                    if appState.currentUserId != nil {
                        Button {
                            appState.onlyFavorites.toggle()
                            if appState.onlyFavorites && appState.favoriteIds.isEmpty {
                                appState.showToast(L("You don't have favorites yet. Open a place and tap ♥︎.", "Aún no tienes favoritos. Abre un lugar y toca ♥︎."))
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: appState.onlyFavorites ? "heart.fill" : "heart")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.pink)
                                    .frame(width: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(L("Only my favorites", "Solo mis favoritos"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Color.primary)
                                    Text(appState.favoriteIds.isEmpty
                                         ? L("Tap ♥︎ on a place to save it", "Toca ♥︎ en un lugar para guardarlo")
                                         : L("\(appState.favoriteIds.count) favorite\(appState.favoriteIds.count == 1 ? "" : "s")", "\(appState.favoriteIds.count) favorito\(appState.favoriteIds.count == 1 ? "" : "s")"))
                                        .font(.caption)
                                        .foregroundStyle(Color(.secondaryLabel))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                Toggle("", isOn: $appState.onlyFavorites)
                                    .labelsHidden()
                                    .tint(.pink)
                                    .allowsHitTesting(false)
                            }
                            .contentShape(Rectangle())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { Divider().padding(.leading, 50) }
                    }

                    ForEach(POIType.allCases, id: \.rawValue) { type in
                        layerRow(key: type.rawValue, label: type.label,
                                 tint: type.color) {
                            Text(type.emoji).frame(width: 28)
                        }
                    }

                    // Road problems (buraco, obra…) — on unless turned off.
                    layerRow(key: roadIssuesLayerKey, label: L("Bike lane problems", "Problemas en la ciclovía"),
                             tint: .orange, defaultOn: true) {
                        Text("🚧").frame(width: 28)
                    }

                    // Critical areas: where most cyclists were hurt or killed
                    // (Infosiga-SP). Riders are warned when passing near them.
                    layerRow(key: criticalAreasLayerKey, label: L("Danger areas (most crashes)", "Zonas peligrosas (más accidentes)"),
                             tint: .red, defaultOn: true) {
                        Text("⚠️").frame(width: 28)
                    }

                    Divider().padding(.vertical, 8)

                    // Quick actions
                    HStack(spacing: 0) {
                        actionRow(L("Show all", "Mostrar todo"), icon: "eye.fill", tint: .primary) { setAllLayers(true) }
                        actionRow(L("Clear map", "Limpiar mapa"), icon: "xmark.circle.fill", tint: .red) { setAllLayers(false) }
                    }

                    if appState.currentUserName != nil {
                        Divider().padding(.vertical, 8)

                        // Adicionar ponto — light blue button
                        Button {
                            guard appState.canContributeHere() else { return }
                            showTypePicker = true
                        } label: {
                            Label(L("Add place", "Agregar lugar"), systemImage: "plus.circle.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.blue.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        }
                        .sheet(isPresented: $showTypePicker) {
                            POITypePickerSheet(onSelect: { type in
                                showTypePicker = false
                                appState.pendingPOIType = type
                                appState.pendingRoadIssue = false
                                withAnimation(.spring(response: 0.35)) { appState.showSidebar = false }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    appState.mapPickingMode = .addPoint
                                }
                            }, onRoadIssue: {
                                showTypePicker = false
                                appState.pendingPOIType = nil
                                appState.pendingRoadIssue = true
                                withAnimation(.spring(response: 0.35)) { appState.showSidebar = false }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                    appState.mapPickingMode = .addPoint
                                }
                            })
                        }
                    }

                    Spacer(minLength: 40)
                }
                .padding(.top, 4)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.18), radius: 12, x: 4, y: 0)
    }

    // MARK: - Helpers

    private func layerRow<Icon: View>(key: String, label: String, tint: Color,
                                      defaultOn: Bool = false,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        let isOn = appState.layerVisibility[key] ?? defaultOn
        return Button {
            appState.setLayer(key, !isOn)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isOn ? tint : Color(.systemGray3))
                icon()
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .opacity(isOn ? 1.0 : 0.45)
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Divider().padding(.leading, 50)
        }
    }

    private func sectionLabel(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 6)
    }

    private func setAllLayers(_ on: Bool) {
        InfraType.allCases.forEach { appState.layerVisibility[$0.rawValue] = on }
        POIType.allCases.forEach   { appState.layerVisibility[$0.rawValue] = on }
        // The risk map covers everything, so "Show all" leaves it as it is.
        if !on {
            appState.layerVisibility[theftRiskLayerKey] = false
            RiskKind.shown.forEach { appState.layerVisibility[$0.layerKey] = false }
        }
        appState.layerVisibility[roadIssuesLayerKey] = on
        appState.layerVisibility[criticalAreasLayerKey] = on
    }

    private func actionRow(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
        }
    }

    private func legendLine(color: Color, dashed: Bool) -> some View {
        Canvas { ctx, size in
            var path = Path()
            path.move(to:    .init(x: 0,          y: size.height / 2))
            path.addLine(to: .init(x: size.width, y: size.height / 2))
            ctx.stroke(path, with: .color(color),
                       style: .init(lineWidth: 3, dash: dashed ? [6, 4] : []))
        }
        .frame(width: 28, height: 14)
    }
}

