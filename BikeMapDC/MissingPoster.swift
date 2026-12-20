import SwiftUI

// MARK: - Minhas bikes → "Criar cartaz"
// Only builds an image on the phone: nothing is sent to the server and nobody is alerted.

struct MissingPosterSheet: View {
    let bike: BikeRow
    @Environment(\.dismiss) private var dismiss
    @State private var whereWhen = ""
    @State private var contact = ""
    @State private var photo: UIImage?
    @State private var sharing: SharedImage?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("Where and when it went missing", "Dónde y cuándo desapareció"), text: $whereWhen, axis: .vertical)
                        .lineLimit(1...3)
                    TextField(L("Contact for the poster", "Contacto para el cartel"), text: $contact)
                } footer: {
                    Text(L("Only what you want to show", "Solo lo que quieras mostrar"))
                }

                Section {
                    MissingPosterView(bike: bike, photo: photo, whereWhen: whereWhen, contact: contact)
                        .frame(width: 1080, height: 1350)
                        .scaleEffect(posterScale, anchor: .topLeading)
                        .frame(width: 1080 * posterScale, height: 1350 * posterScale, alignment: .topLeading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: .infinity)
                        .listRowInsets(.init(top: 12, leading: 12, bottom: 12, trailing: 12))
                }

                Section {
                    Button {
                        let poster = MissingPosterView(bike: bike, photo: photo, whereWhen: whereWhen, contact: contact)
                        if let img = renderImage(poster, width: 1080, height: 1350) { sharing = SharedImage(image: img) }
                    } label: {
                        Label(L("Share poster", "Compartir cartel"), systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(L("Missing bike poster", "Cartel de bici desaparecida"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(L("Close", "Cerrar")) { dismiss() } }
            }
            .task { await loadPhoto() }
            .sheet(item: $sharing) { ShareImageSheet(image: $0.image) }
        }
    }

    private var posterScale: CGFloat { 280.0 / 1080.0 }

    /// ImageRenderer can't wait for AsyncImage, so the photo is downloaded first.
    private func loadPhoto() async {
        guard photo == nil, let s = bike.imageUrl, let url = URL(string: s),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let img = UIImage(data: data) else { return }
        photo = img
    }
}

/// The 1080×1350 poster.
struct MissingPosterView: View {
    let bike: BikeRow
    let photo: UIImage?
    let whereWhen: String
    let contact: String

    var body: some View {
        VStack(spacing: 0) {
            Text(L("MISSING BIKE", "BICI DESAPARECIDA"))
                .font(.system(size: 92, weight: .black))
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(Color(red: 0.85, green: 0.08, blue: 0.08))

            VStack(alignment: .leading, spacing: 26) {
                Group {
                    if let photo {
                        Image(uiImage: photo).resizable().scaledToFill()
                    } else {
                        Color(white: 0.92).overlay {
                            Image(systemName: "bicycle")
                                .font(.system(size: 200, weight: .light))
                                .foregroundStyle(Color(white: 0.6))
                        }
                    }
                }
                .frame(width: 960, height: photo == nil ? 360 : 500)
                .clipShape(RoundedRectangle(cornerRadius: 24))

                Text(bike.nickname)
                    .font(.system(size: 64, weight: .heavy))
                    .lineLimit(1).minimumScaleFactor(0.5)

                VStack(alignment: .leading, spacing: 10) {
                    field(L("Brand", "Marca"), bike.brand)
                    field("Color", bike.color)
                    field(L("Wheel size", "Rodada"), bike.aro)
                    field(L("Serial no.", "N.º de serie"), bike.serialNumber)
                }

                if !whereWhen.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(whereWhen)
                        .font(.system(size: 38, weight: .semibold))
                        .lineLimit(3)
                }
                if !contact.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(contact)
                        .font(.system(size: 42, weight: .bold))
                        .foregroundStyle(Color(red: 0.85, green: 0.08, blue: 0.08))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 60)
            .padding(.top, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            HStack(spacing: 12) {
                Image(systemName: "bicycle")
                Text("BikeMap DC")
            }
            .font(.system(size: 40, weight: .bold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .background(LinearGradient(colors: [Color(red: 0.10, green: 0.65, blue: 0.35),
                                                Color(red: 0.10, green: 0.45, blue: 0.85)],
                                       startPoint: .leading, endPoint: .trailing))
        }
        .foregroundStyle(.black)
        .background(Color.white)
        .frame(width: 1080, height: 1350)
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder
    private func field(_ label: String, _ value: String) -> some View {
        if !value.trimmingCharacters(in: .whitespaces).isEmpty {
            (Text("\(label): ").font(.system(size: 40, weight: .regular)).foregroundColor(Color(white: 0.35))
             + Text(value).font(.system(size: 40, weight: .bold)))
                .lineLimit(1).minimumScaleFactor(0.6)
        }
    }
}
