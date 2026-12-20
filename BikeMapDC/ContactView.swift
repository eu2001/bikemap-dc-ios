import SwiftUI

struct ContactView: View {
    @Environment(\.dismiss) private var dismiss

    private let adminEmail = "bikemap.dc@gmail.com"

    /// Public user guide hosted on Google Sites. Replace with the final URL
    /// once published.
    private let guideURL = URL(string: "https://sites.google.com/view/bikemapdc-user-guide/in%C3%ADcio")!

    var body: some View {
        NavigationStack {
            List {

                // MARK: About
                Section {
                    HStack(spacing: 14) {
                        Image("logo")
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 12))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("BikeMap DC")
                                .font(.headline)
                            Text(L("Washington, DC Bike Map", "Mapa ciclista de Washington, DC"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                // MARK: User guide
                Section(L("User guide", "Guía del usuario")) {
                    Button {
                        UIApplication.shared.open(guideURL)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("How to use BikeMap DC", "Cómo usar BikeMap DC"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.blue)
                                Text(L("Opens in browser", "Se abre en el navegador"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "book.fill")
                                .foregroundStyle(.blue)
                        }
                    }

                    Text(L("Explains each map layer, the data sources (DC Open Data (Vision Zero) for crashes, DC bike network data, OSM and the community for places) and how to contribute.", "Explica cada capa del mapa, las fuentes de datos (DC Open Data (Vision Zero) para accidentes, datos de la red ciclista de DC, OSM y la comunidad para los lugares) y cómo contribuir."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // MARK: Contact
                Section(L("Contact the admins", "Contacta a la administración")) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("E-mail")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(adminEmail)
                                .font(.subheadline)
                                .foregroundStyle(.blue)
                        }
                    } icon: {
                        Image(systemName: "envelope.fill")
                            .foregroundStyle(.blue)
                    }
                    .onTapGesture { openMail(subject: L("Contact - BikeMap DC", "Contacto - BikeMap DC"), body: "") }

                    Text(L("Questions, suggestions or info about the DC bike map? Get in touch with the team.", "¿Dudas, sugerencias o información sobre el mapa ciclista de DC? Contacta al equipo."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // MARK: Report error
                Section(L("Report a problem", "Reportar un problema")) {
                    Button {
                        openMail(
                            subject: L("Report an error - BikeMap DC", "Reportar error - BikeMap DC"),
                            body: L("Describe the problem you found on the map:\n\n", "Describe el problema que encontraste en el mapa:\n\n")
                        )
                    } label: {
                        Label(L("Report a map error", "Reportar error en el mapa"), systemImage: "exclamationmark.bubble.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(.init(top: 4, leading: 12, bottom: 4, trailing: 12))

                    Text(L("Found an error or outdated info on the map? Use the button above to let us know by email.", "¿Encontraste un error o información desactualizada en el mapa? Usa el botón de arriba para avisarnos por correo."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            }
            .navigationTitle(L("About the app", "Acerca de la app"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L("Close", "Cerrar")) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func openMail(subject: String, body: String) {
        let encoded = "mailto:\(adminEmail)?subject=\(subject)&body=\(body)"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let url = URL(string: encoded) {
            UIApplication.shared.open(url)
        }
    }
}
