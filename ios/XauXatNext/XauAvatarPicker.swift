// Adaptado do XauXat b69f3e3b (build 370), Views/Helpers/XauXatAvatarEditor.swift
// e Views/UserSettings/UserProfile.swift. Ver ios/NOTICE.md e LICENSE.reference.
// 2026-12-23 · Seleção limitada, sem acesso geral à fototeca ou ao modelo antigo.
import AVFoundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct XauAccountImage: View {
    let photo: ProfilePhoto?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let photo {
                Image(decorative: photo.thumbnail, scale: 1)
                    .renderingMode(.original).resizable().scaledToFill()
                    .modifier(XauProfileImageFrame(size: size, fallback: 50))
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit().foregroundStyle(XauXatPalette(scheme).raised)
            }
        }
        .frame(width: size, height: size)
        .privacySensitive()
        .accessibilityHidden(true)
    }
}

@MainActor
struct XauAvatarPicker: View {
    @Binding var photo: ProfilePhoto?
    var size: CGFloat = 160
    var processing: (Bool) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var menu = false
    @State private var problem: String?
    @State private var camera: Ticket?
    @State private var library: Ticket?
    @State private var selectedProvider: NSItemProvider?
    @State private var pendingImage: UIImage?
    @State private var progress: Progress?
    @State private var generation = UUID()
    @State private var editor: Edit?

    private struct Ticket: Identifiable { let id = UUID() }
    private struct Edit: Identifiable {
        let id = UUID()
        let image: UIImage
    }
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var selecting: Bool {
        camera != nil || library != nil || selectedProvider != nil || pendingImage != nil ||
        progress != nil || editor != nil
    }

    private func overlayButton(_ symbol: String, atTop: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 12)
                .foregroundColor(palette.ivory)
                .padding(6)
                .frame(width: 36, height: 36, alignment: .center)
                .clipShape(Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .frame(width: size, height: size, alignment: atTop ? .topTrailing : .bottomTrailing)
        .offset(x: 12, y: atTop ? -12 : 12)
        .disabled(progress != nil)
    }

    var body: some View {
        ZStack {
            // Profile image controls from UserProfile.swift, XauXat 0.0.1 8d263036.
            Button { menu = true } label: {
                XauAccountImage(photo: photo, size: size)
                    .overlay {
                        if photo == nil {
                            Image(systemName: "camera")
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: min(size * 0.3, 48))
                                .foregroundColor(palette.ivory)
                        }
                    }
            }
            .accessibilityLabel("Imagem de perfil")
            .accessibilityIdentifier("account.photo")
            .disabled(progress != nil)
            if photo != nil {
                overlayButton("multiply", atTop: true) { photo = nil }
                    .accessibilityLabel("Remover fotografia")
                    .accessibilityIdentifier("account.removePhoto")
                overlayButton("camera", atTop: false) { menu = true }
                    .accessibilityLabel("Alterar fotografia")
                    .accessibilityIdentifier("account.changePhoto")
            }
            if progress != nil {
                ProgressView().padding(12).background(.regularMaterial, in: Circle())
            }
        }
        .buttonStyle(.plain)
        .onChange(of: selecting, perform: processing)
        .confirmationDialog("Imagem de perfil", isPresented: $menu, titleVisibility: .visible) {
            Button("Tirar fotografia") { takePhoto() }
            Button("Escolher da fototeca") { library = Ticket() }
            if UIPasteboard.general.hasImages {
                Button("Colar imagem") { select(UIPasteboard.general.image) }
            }
        }
        .sheet(item: $library, onDismiss: loadSelection) { ticket in
            XauSinglePhotoPicker { provider in
                guard library?.id == ticket.id else { return }
                selectedProvider = provider
                library = nil
            }
        }
        .fullScreenCover(item: $camera, onDismiss: presentEditor) { ticket in
            XauPhotoCamera { result in
                guard camera?.id == ticket.id else { return }
                if let result {
                    pendingImage = Self.prepared(result)
                    if pendingImage == nil { selectionFailed() }
                }
                camera = nil
            }.ignoresSafeArea()
        }
        .fullScreenCover(item: $editor) { selected in
            XauXatAvatarEditor(image: selected.image, onCancel: { editor = nil }) { cropped in
                guard editor?.id == selected.id, scene == .active else { return }
                editor = nil
                if let encoded = ProfilePhoto.encode(cropped) { photo = encoded }
                else { selectionFailed() }
            }
            .privacySensitive()
            .overlay { if scene != .active { Color.black.ignoresSafeArea() } }
        }
        .onChange(of: scene) { phase in
            if phase == .active { loadSelection(); presentEditor() }
            if phase == .background { cancel() }
        }
        .alert("Imagem de perfil", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(problem ?? "") }
    }

    private func takePhoto() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              status == .authorized || status == .notDetermined else {
            problem = "A câmara está indisponível. Verifica as permissões ou escolhe uma fotografia."
            return
        }
        camera = Ticket()
    }

    private func cancel() {
        generation = UUID()
        progress?.cancel()
        progress = nil
        camera = nil
        library = nil
        selectedProvider = nil
        pendingImage = nil
        editor = nil
        menu = false
    }

    private func selectionFailed() {
        problem = "Não foi possível ler a fotografia. Escolhe outra imagem."
    }

    private func loadSelection() {
        guard scene == .active, library == nil, let selectedProvider else { return }
        self.selectedProvider = nil
        let request = UUID()
        generation = request
        progress = Self.load(selectedProvider) { result in
            guard generation == request else { return }
            progress = nil
            guard let result else { selectionFailed(); return }
            pendingImage = UIImage(cgImage: result)
            presentEditor()
        }
    }

    private func select(_ image: UIImage?) {
        guard let image, let prepared = Self.prepared(image) else { selectionFailed(); return }
        pendingImage = prepared
        presentEditor()
    }

    private func presentEditor() {
        guard scene == .active, camera == nil, library == nil, let pendingImage else { return }
        editor = Edit(image: pendingImage)
        self.pendingImage = nil
    }

    // Load only the selected representation and downsample in the provider
    // callback, while its URL still exists. Do not retain the original.
    nonisolated static func load(
        _ provider: NSItemProvider, completion: @escaping @MainActor @Sendable (CGImage?) -> Void
    ) -> Progress {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            let image = url.flatMap(Self.thumbnail)
            DispatchQueue.main.async { completion(image) }
        }
    }

    nonisolated static func thumbnail(_ url: URL) -> CGImage? {
        guard url.isFileURL,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1...52_428_800).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(from: source)
    }

    nonisolated static func thumbnail(bytes: Data) -> CGImage? {
        guard (1...XauPickedAttachment.maxBytes).contains(bytes.count),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return thumbnail(from: source)
    }

    nonisolated private static func thumbnail(from source: CGImageSource) -> CGImage? {
        guard CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, (1...32_768).contains(w),
              let h = props[kCGImagePropertyPixelHeight] as? Int, (1...32_768).contains(h),
              w * h <= 80_000_000 else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1536,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    static func prepared(_ image: UIImage) -> UIImage? {
        let w = image.size.width * image.scale, h = image.size.height * image.scale
        guard (1...32_768).contains(w), (1...32_768).contains(h), w * h <= 80_000_000 else { return nil }
        let factor = min(1, 1536 / max(w, h))
        let size = CGSize(width: max(1, (w * factor).rounded()), height: max(1, (h * factor).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

struct XauPhotoCamera: UIViewControllerRepresentable {
    let pick: (UIImage?) -> Void

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let pick: (UIImage?) -> Void
        init(_ pick: @escaping (UIImage?) -> Void) { self.pick = pick }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { pick(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            pick(info[.originalImage] as? UIImage)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIImagePickerController, coordinator: Coordinator) {
        controller.delegate = nil
    }
}
