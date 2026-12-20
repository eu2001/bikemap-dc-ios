import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - "Foto de perfil" menu: camera, gallery or Files

/// Shape of the crop frame shown after a photo is chosen.
enum PhotoCropShape {
    case circle      // profile photos
    case square      // bikes
    case landscape   // points and theft reports (4:3)

    var aspect: CGFloat { self == .landscape ? 4.0 / 3.0 : 1 }
}

/// Shown before anyone posts a photo others will see.
enum CommunityPhotoRules {
    static let text = L("This is a community space. Before uploading, make sure the photo doesn't show other people's faces and is respectful. Illegal or inappropriate content is removed and can get you banned from the app — and anyone can report a photo.", "Este es un espacio colaborativo. Antes de enviar, revisa que la foto no muestre el rostro de otras personas y que sea respetuosa. El contenido ilegal o inapropiado se elimina y puede llevar a la expulsión de la app — y cualquier persona puede denunciar una foto.")
}

extension View {
    /// Shows the standard "add a photo" choices — take a picture, choose from
    /// the gallery, or pick an image file from the Files app — and hands back
    /// a small JPEG (longest side 800 px). `onRemove` adds a "Remover foto" choice.
    /// `title` and `maxDimension` let point photos reuse it (bigger, other title).
    /// Every photo goes through a crop screen (`crop` sets its shape); `rules`
    /// is shown in the menu and on the crop screen for photos others will see.
    func profilePhotoPicker(isPresented: Binding<Bool>,
                            title: String = L("Profile photo", "Foto de perfil"),
                            maxDimension: CGFloat = 800,
                            crop: PhotoCropShape = .circle,
                            rules: String? = nil,
                            onRemove: (() -> Void)? = nil,
                            onPicked: @escaping (Data) -> Void) -> some View {
        modifier(ProfilePhotoPickerModifier(isPresented: isPresented, title: title,
                                            maxDimension: maxDimension, crop: crop, rules: rules,
                                            onRemove: onRemove, onPicked: onPicked))
    }
}

private struct ProfilePhotoPickerModifier: ViewModifier {
    @Binding var isPresented: Bool
    var title: String
    var maxDimension: CGFloat
    var crop: PhotoCropShape
    var rules: String?
    var onRemove: (() -> Void)?
    var onPicked: (Data) -> Void

    private struct CropItem: Identifiable { let id = UUID(); let image: UIImage }
    @State private var cropping: CropItem?

    /// Every source ends here: open the crop screen once the picker has closed.
    private func toCrop(_ image: UIImage) {
        let small = downscaledForCrop(image)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { cropping = CropItem(image: small) }
    }

    @State private var showCamera = false
    @State private var showLibrary = false
    @State private var showFiles = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var errorMsg: String?

    private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// Opening the next window while the menu is still closing can fail or
    /// close the screen underneath, so wait for the menu's animation.
    /// Photos other people will see first show the community rules, then open.
    private func afterMenuCloses(_ open: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if rules != nil {
                pendingOpen = open
                showRules = true
            } else {
                open()
            }
        }
    }

    private struct PendingOpen { let run: () -> Void }
    @State private var pendingOpenBox: PendingOpen?
    private var pendingOpen: (() -> Void)? {
        get { pendingOpenBox?.run }
        nonmutating set { pendingOpenBox = newValue.map(PendingOpen.init) }
    }
    @State private var showRules = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog(title, isPresented: $isPresented, titleVisibility: .visible) {
                if cameraAvailable {
                    Button(L("Take photo", "Tomar foto")) { afterMenuCloses { showCamera = true } }
                }
                Button(L("Choose from library", "Elegir de la galería")) { afterMenuCloses { showLibrary = true } }
                Button(L("Choose file", "Elegir archivo")) { afterMenuCloses { showFiles = true } }
                if let onRemove {
                    Button(L("Remove photo", "Quitar foto"), role: .destructive) { onRemove() }
                }
                Button(L("Cancel", "Cancelar"), role: .cancel) {}
            }
            .alert(L("Community space", "Espacio colaborativo"), isPresented: $showRules) {
                Button(L("Cancel", "Cancelar"), role: .cancel) { pendingOpen = nil }
                Button(L("Got it", "Entendido")) {
                    let open = pendingOpen
                    pendingOpen = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { open?() }
                }
            } message: {
                Text(rules ?? "")
            }
            // Each window hangs off its own invisible view: stacked on one view,
            // SwiftUI lets only one of them open (the Files picker stayed shut).
            .background {
                Color.clear
                    .fullScreenCover(isPresented: $showCamera) {
                        CameraPicker(front: crop == .circle) { image in toCrop(image) }
                        .ignoresSafeArea()
                    }
            }
            .background {
                Color.clear
                    .photosPicker(isPresented: $showLibrary, selection: $libraryItem,
                                  matching: .images, photoLibrary: .shared())
            }
            .background {
                Color.clear
                    .sheet(isPresented: $showFiles) {
                        FilesPicker { url in
                            // Files from iCloud Drive / other apps are only readable inside this scope.
                            let scoped = url.startAccessingSecurityScopedResource()
                            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                                toCrop(image)
                            } else {
                                errorMsg = L("Couldn't open that file. Choose an image.", "No se pudo abrir ese archivo. Elige una imagen.")
                            }
                        }
                        .ignoresSafeArea()
                    }
            }
            .background {
                Color.clear
                    .fullScreenCover(item: $cropping) { item in
                        PhotoCropView(image: item.image, shape: crop, rules: rules) { cropped in
                            cropping = nil
                            if let data = profilePhotoJPEG(from: cropped, maxDimension: maxDimension) { onPicked(data) }
                        } onCancel: { cropping = nil }
                    }
            }
            .onChange(of: libraryItem) { _, item in
                guard let item else { return }
                Task {
                    defer { libraryItem = nil }
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        toCrop(image)
                    } else {
                        errorMsg = L("Couldn't load the photo.", "No se pudo cargar la foto.")
                    }
                }
            }
            .alert(title, isPresented: Binding(get: { errorMsg != nil },
                                                          set: { if !$0 { errorMsg = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMsg ?? "")
            }
    }
}

// MARK: - Shrinking

/// Downscales to `maxDimension` (longest side) and re-encodes as JPEG, so
/// uploads stay small even from 4K or HEIC photos. Nil if it isn't an image.
func profilePhotoJPEG(from data: Data, maxDimension: CGFloat = 800, quality: CGFloat = 0.82) -> Data? {
    guard let image = UIImage(data: data) else { return nil }
    return profilePhotoJPEG(from: image, maxDimension: maxDimension, quality: quality)
}

func profilePhotoJPEG(from image: UIImage, maxDimension: CGFloat = 800, quality: CGFloat = 0.82) -> Data? {
    let size = image.size
    let scale = min(1.0, maxDimension / max(size.width, size.height))
    let newSize = CGSize(width: size.width * scale, height: size.height * scale)
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    // Redrawing also applies the photo's orientation (camera photos are often rotated).
    let resized = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: newSize))
    }
    return resized.jpegData(compressionQuality: quality)
}

// MARK: - Crop

/// Applies orientation and shrinks big photos so cropping stays fast.
private func downscaledForCrop(_ image: UIImage, maxDimension: CGFloat = 2400) -> UIImage {
    let size = image.size
    let scale = min(1.0, maxDimension / max(size.width, size.height))
    let newSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
        image.draw(in: CGRect(origin: .zero, size: newSize))
    }
}

/// Move and pinch the photo inside the frame, then "Usar foto".
struct PhotoCropView: View {
    let image: UIImage          // already oriented, scale 1
    let shape: PhotoCropShape
    let rules: String?
    let onDone: (UIImage) -> Void
    let onCancel: () -> Void

    @State private var zoom: CGFloat = 1
    @State private var lastZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let cropW = geo.size.width - 32
            let cropH = cropW / shape.aspect
            let base = max(cropW / image.size.width, cropH / image.size.height)
            let k = base * zoom
            let dispW = image.size.width * k, dispH = image.size.height * k

            ZStack {
                Color.black.ignoresSafeArea()

                Image(uiImage: image)
                    .resizable()
                    .frame(width: dispW, height: dispH)
                    .offset(offset)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)

                // Dim everything outside the frame.
                Rectangle()
                    .fill(Color.black.opacity(0.6))
                    .mask {
                        Rectangle()
                            .overlay {
                                cropShape(w: cropW, h: cropH)
                                    .frame(width: cropW, height: cropH)
                                    .blendMode(.destinationOut)
                            }
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
                cropShape(w: cropW, h: cropH)
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: cropW, height: cropH)
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
                    .allowsHitTesting(false)

                VStack {
                    Text(L("Adjust photo", "Ajusta la foto"))
                        .font(.headline).foregroundStyle(.white)
                        .padding(.top, 12)
                    Text(L("Drag and pinch to zoom", "Arrastra y usa dos dedos para acercar"))
                        .font(.caption).foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    if let rules {
                        Label(rules, systemImage: "person.2.fill")
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 16)
                    }
                    HStack {
                        Button(L("Cancel", "Cancelar"), action: onCancel)
                            .foregroundStyle(.white)
                        Spacer()
                        Button {
                            onDone(cropped(cropW: cropW, cropH: cropH, k: k))
                        } label: {
                            Text(L("Use photo", "Usar foto")).fontWeight(.semibold)
                                .padding(.horizontal, 20).padding(.vertical, 10)
                                .background(Color.blue, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    MagnifyGesture()
                        .onChanged { v in
                            zoom = min(6, max(1, lastZoom * v.magnification))
                            offset = clamp(offset, cropW: cropW, cropH: cropH, base: base)
                        }
                        .onEnded { _ in lastZoom = zoom; lastOffset = offset },
                    DragGesture()
                        .onChanged { v in
                            offset = clamp(CGSize(width: lastOffset.width + v.translation.width,
                                                  height: lastOffset.height + v.translation.height),
                                           cropW: cropW, cropH: cropH, base: base)
                        }
                        .onEnded { _ in lastOffset = offset }
                )
            )
        }
        .statusBarHidden()
    }

    private func cropShape(w: CGFloat, h: CGFloat) -> some Shape {
        shape == .circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 12))
    }

    /// Keep the photo covering the whole frame.
    private func clamp(_ o: CGSize, cropW: CGFloat, cropH: CGFloat, base: CGFloat) -> CGSize {
        let k = base * zoom
        let maxX = max(0, (image.size.width * k - cropW) / 2)
        let maxY = max(0, (image.size.height * k - cropH) / 2)
        return CGSize(width: min(maxX, max(-maxX, o.width)), height: min(maxY, max(-maxY, o.height)))
    }

    private func cropped(cropW: CGFloat, cropH: CGFloat, k: CGFloat) -> UIImage {
        let w = cropW / k, h = cropH / k
        let x = image.size.width / 2 - offset.width / k - w / 2
        let y = image.size.height / 2 - offset.height / k - h / 2
        let rect = CGRect(x: x, y: y, width: w, height: h).integral
            .intersection(CGRect(origin: .zero, size: image.size))
        guard let cg = image.cgImage?.cropping(to: rect) else { return image }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Camera

/// Wraps the system camera. SwiftUI has no built-in camera view.
private struct CameraPicker: UIViewControllerRepresentable {
    var front: Bool
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = front && UIImagePickerController.isCameraDeviceAvailable(.front) ? .front : .rear
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - Files app

/// Apple's Files picker limited to images. (SwiftUI's .fileImporter would not
/// open from inside the Edit Profile sheet.)
private struct FilesPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FilesPicker
        init(_ parent: FilesPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { parent.onPick(url) }
            parent.dismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.dismiss()
        }
    }
}

// MARK: - Round "Adicionar foto" button (signup and welcome screens)

struct ProfilePhotoButton: View {
    let photo: Data?
    var size: CGFloat = 96
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let photo, let image = UIImage(data: photo) {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "person.fill")
                                .resizable().scaledToFit()
                                .padding(size * 0.24)
                                .foregroundStyle(Color(.systemGray3))
                        }
                    }
                    .frame(width: size, height: size)
                    .background(Color(.systemGray6))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color(.systemGray4), lineWidth: 1))

                    Image(systemName: "camera.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Color.green, in: Circle())
                }
                Text(photo == nil ? L("Add photo", "Agregar foto") : L("Change photo", "Cambiar foto"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
        .buttonStyle(.plain)
    }
}
