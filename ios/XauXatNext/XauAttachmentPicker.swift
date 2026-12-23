import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// One picker per request. The composer owns the request and remains the
/// only route back to the conversation. Selection never submits a message.
@MainActor
struct XauAttachmentPicker: View {
    enum Source { case camera, library, video, paste, document }
    struct Request: Identifiable {
        let id = UUID()
        let source: Source
    }

    let source: Source
    let finish: (XauPickedAttachment?) -> Void

    private enum Choice {
        case photo(UIImage)
        case provider(NSItemProvider)
        case movie(NSItemProvider)
        case document(URL)
    }

    @Environment(\.scenePhase) private var scene
    @State private var started = false
    @State private var showing = false
    @State private var pending: Choice?
    @State private var progress: Progress?
    @State private var coordinator: NSFileCoordinator?
    @State private var problem: String?
    @State private var finished = false

    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Button("Cancelar") { complete(nil) }
        }
        .padding(12)
        .background(.regularMaterial, in: Capsule())
        .onAppear(perform: begin)
        .sheet(isPresented: $showing, onDismiss: takeSelection) {
            switch source {
            case .camera:
                XauPhotoCamera { select($0.map(Choice.photo)) }.ignoresSafeArea()
            case .library:
                XauSinglePhotoPicker { select($0.map(Choice.provider)) }
            case .video:
                XauSinglePhotoPicker(video: true) { select($0.map(Choice.movie)) }
            case .document:
                XauDocumentPicker { select($0.map(Choice.document)) }
            case .paste:
                EmptyView()
            }
        }
        .onChange(of: scene) { if $0 == .background { complete(nil) } }
        .onDisappear { if !showing { complete(nil) } }
        .alert("Anexar", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { complete(nil) } }
        )) { Button("OK", role: .cancel) { complete(nil) } } message: { Text(problem ?? "") }
    }

    private func begin() {
        guard !started, !finished else { return }
        started = true
        switch source {
        case .camera:
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            guard UIImagePickerController.isSourceTypeAvailable(.camera),
                  status == .authorized || status == .notDetermined else {
                problem = "A câmara está indisponível. Verifica as permissões ou escolhe uma fotografia."
                return
            }
            showing = true
        case .library, .video, .document:
            showing = true
        case .paste:
            // Read only in response to the explicit paste action.
            guard let image = UIPasteboard.general.image else {
                problem = "Não há uma imagem disponível para colar."
                return
            }
            prepare(image)
        }
    }

    private func select(_ result: Choice?) {
        guard showing, !finished else { return }
        pending = result
        showing = false
    }

    private func takeSelection() {
        guard !finished else { return }
        guard let choice = pending, scene == .active else { complete(nil); return }
        pending = nil
        switch choice {
        case .photo(let image):
            prepare(image)
        case .movie(let provider):
            progress = provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                // Photos grants access to this representation for the duration
                // of this callback. Do not retain the library URL.
                let result = XauMovieInput.read(url)
                DispatchQueue.main.async {
                    guard !finished else { return }
                    progress = nil
                    switch result {
                    case let .success(movie):
                        if let file = movie.selected() { complete(file) }
                        else { problem = "Não foi possível preparar a pré-visualização do vídeo." }
                    case .failure(.tooLarge):
                        problem = "Escolhe um vídeo de até 8 MB."
                    case .failure:
                        problem = "Não foi possível abrir o vídeo. Escolhe um ficheiro MP4 ou MOV."
                    }
                }
            }
        case .provider(let provider):
            progress = XauAvatarPicker.load(provider) { image in
                guard !finished else { return }
                progress = nil
                prepare(image.map { UIImage(cgImage: $0) })
            }
        case .document(let url):
            let reader = NSFileCoordinator(filePresenter: nil)
            coordinator = reader
            DispatchQueue.global(qos: .userInitiated).async {
                let result = XauPickedAttachment.read(url, coordinator: reader)
                DispatchQueue.main.async {
                    guard !finished else { return }
                    coordinator = nil
                    switch result {
                    case .success(let file): complete(file)
                    case .failure(let issue): problem = issue.message
                    }
                }
            }
        }
    }

    private func prepare(_ image: UIImage?) {
        guard let image, let photo = XauPickedAttachment.photo(image) else {
            problem = "Não foi possível preparar a fotografia. Escolhe outra imagem."
            return
        }
        complete(photo)
    }

    private func complete(_ item: XauPickedAttachment?) {
        guard !finished else { return }
        stop()
        finish(scene == .active ? item : nil)
    }

    private func stop() {
        finished = true
        progress?.cancel()
        coordinator?.cancel()
        pending = nil
        progress = nil
        coordinator = nil
        problem = nil
        showing = false
    }
}

private struct XauDocumentPicker: UIViewControllerRepresentable {
    let pick: (URL?) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let pick: (URL?) -> Void
        init(_ pick: @escaping (URL?) -> Void) { self.pick = pick }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { pick(nil) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            pick(urls.count == 1 ? urls.first : nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIDocumentPickerViewController, coordinator: Coordinator) {
        controller.delegate = nil
    }
}
