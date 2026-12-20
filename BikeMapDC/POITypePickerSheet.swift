import SwiftUI

struct POITypePickerSheet: View {
    let onSelect: (POIType) -> Void
    /// "Avisar problema na ciclovia" (RoadIssues.swift). Hidden when nil.
    var onRoadIssue: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    // Places, then the road-problem warning, then a simple theft report at
    // the end (accidents have their own flow)
    private let places: [POIType] = POIType.allCases.filter {
        $0.canContribute && $0 != .furto && $0 != .acidente_ferido
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(L("Select the type of place you want to add to the map. Then tap the exact location on the map.", "Selecciona el tipo de lugar que quieres agregar al mapa. Luego toca la ubicación exacta en el mapa."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .listRowBackground(Color.clear)
                }

                Section(L("Place type", "Tipo de lugar")) {
                    ForEach(places, id: \.rawValue) { type in
                        row(emoji: type.emoji, color: Color(type.uiColor), title: type.label) {
                            onSelect(type)
                        }
                    }
                    if let onRoadIssue {
                        row(emoji: "🚧", color: .orange, title: L("Report a bike lane problem", "Avisar de un problema en la ciclovía"),
                            subtitle: L("Disappears on its own after a few days", "Desaparece solo después de unos días")) {
                            onRoadIssue()
                        }
                    }
                    row(emoji: POIType.furto.emoji, color: Color(POIType.furto.uiColor),
                        title: L("Report a bike theft", "Reportar robo de bicicleta"),
                        subtitle: L("Shows on the map after an admin approves it", "Aparece en el mapa cuando un administrador lo aprueba")) {
                        onSelect(.furto)
                    }
                }
            }
            .navigationTitle(L("Add place", "Agregar lugar"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L("Cancel", "Cancelar")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func row(emoji: String, color: Color, title: String, subtitle: String? = nil,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(emoji)
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }
}
