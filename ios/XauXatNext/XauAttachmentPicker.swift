import AVFoundation
import PhotosUI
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
    private let multiple: Bool
    private let largeDocuments: Bool
    private let finish: ([XauPickedAttachment]) -> Void

    init(source: Source, finish: @escaping (XauPickedAttachment?) -> Void) {
        self.init(source: source, multiple: false) { files in
            finish(files.count == 1 ? files.first : nil)
        }
    }

    init(source: Source, multiple: Bool, largeDocuments: Bool = false,
         finish: @escaping ([XauPickedAttachment]) -> Void) {
        self.source = source
        self.multiple = multiple
        self.largeDocuments = largeDocuments
        self.finish = finish
    }

    private enum Choice {
        case photo(UIImage)
        case provider(NSItemProvider)
        case movie(NSItemProvider)
        case document(URL)
    }

    @Environment(\.scenePhase) private var scene
    @State private var started = false
    @State private var showing = false
    @State private var pending: [Choice] = []
    @State private var batch: XauAttachmentBatch?
    @State private var progress: Progress?
    @State private var coordinator: NSFileCoordinator?
    @State private var problem: String?
    @State private var finished = false

    var body: some View {
        HStack(spacing: 12) {
            if let batch, batch.expected > 1 {
                ProgressView("A preparar \(min(batch.count + 1, batch.expected)) de \(batch.expected)…")
            } else {
                ProgressView()
            }
            Button("Cancelar") { complete([]) }
        }
        .padding(12)
        .background(.regularMaterial, in: Capsule())
        .onAppear(perform: begin)
        .sheet(isPresented: $showing, onDismiss: takeSelection) {
            switch source {
            case .camera:
                XauPhotoCamera { select($0.map { [.photo($0)] } ?? []) }.ignoresSafeArea()
            case .library, .video:
                if multiple {
                    XauOrderedMediaPicker(videoOnly: source == .video) { providers in
                        select(providers.map { provider in
                            let movie = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
                            let livePhoto = provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier)
                            return source == .video || (movie && !livePhoto) ? .movie(provider) : .provider(provider)
                        })
                    }
                } else {
                    XauSinglePhotoPicker(video: source == .video) { item in
                        select(item.map { [source == .video ? .movie($0) : .provider($0)] } ?? [])
                    }
                }
            case .document:
                XauDocumentPicker(multiple: multiple) { select($0.map(Choice.document)) }
            case .paste:
                EmptyView()
            }
        }
        .onChange(of: scene) { if $0 == .background { complete([]) } }
        .onDisappear { if !showing { complete([]) } }
        .alert("Anexar", isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { complete([]) } }
        )) { Button("OK", role: .cancel) { complete([]) } } message: { Text(problem ?? "") }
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
            pending = [.photo(image)]
            takeSelection()
        }
    }

    private func select(_ result: [Choice]) {
        guard showing, !finished else { return }
        pending = result
        showing = false
    }

    private func takeSelection() {
        guard !finished else { return }
        guard !pending.isEmpty, scene == .active else { complete([]); return }
        let limit = multiple ? XauAttachmentBatch.maxItems : 1
        guard pending.count <= limit, let selection = XauAttachmentBatch(count: pending.count) else {
            reject(multiple ? "Escolhe até \(limit) anexos de cada vez." : "Escolhe apenas um anexo.")
            return
        }
        batch = selection
        prepareNext()
    }

    // Load one representation at a time to preserve order, avoid retaining
    // several full-size decoded images and allow immediate cancellation.
    private func prepareNext() {
        guard !finished, scene == .active, !pending.isEmpty else { complete([]); return }
        switch pending.removeFirst() {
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
                        if let file = movie.selected() { append(file) }
                        else { reject("Não foi possível preparar a pré-visualização do vídeo.") }
                    case .failure(.tooLarge):
                        reject("Escolhe um vídeo de até 8 MB.")
                    case .failure:
                        reject("Não foi possível abrir o vídeo. Escolhe um ficheiro MP4 ou MOV.")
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
            let preparation = Progress(totalUnitCount: 1)
            progress = preparation
            let allowLarge = largeDocuments
            DispatchQueue.global(qos: .userInitiated).async {
                let result = XauPickedAttachment.read(url, coordinator: reader, largeDocuments: allowLarge,
                                                      progress: preparation)
                DispatchQueue.main.async {
                    guard !finished else { return }
                    coordinator = nil
                    progress = nil
                    switch result {
                    case .success(let file): append(file)
                    case .failure(let issue): reject(issue.message)
                    }
                }
            }
        }
    }

    private func prepare(_ image: UIImage?) {
        guard let image, let photo = XauPickedAttachment.photo(image) else {
            reject("Não foi possível preparar a fotografia. Escolhe outra imagem.")
            return
        }
        append(photo)
    }

    private func append(_ item: XauPickedAttachment) {
        guard !finished, scene == .active else { complete([]); return }
        guard batch?.append(item) == true else {
            reject(largeDocuments && source == .document
                   ? "Escolhe até 64 MB em documentos, dos quais até 24 MB em ficheiros de 8 MB ou menos."
                   : "Escolhe anexos com um total de até 24 MB.")
            return
        }
        if let result = batch?.result { complete(result) }
        else { prepareNext() }
    }

    private func reject(_ message: String) {
        let expected = batch?.expected ?? 0
        let prefix = expected > 1 ? "Anexo \(expected - pending.count) de \(expected). " : ""
        pending.removeAll()
        batch = nil
        problem = prefix + message
    }

    private func complete(_ items: [XauPickedAttachment]) {
        guard !finished else { return }
        stop()
        finish(scene == .active ? items : [])
    }

    private func stop() {
        finished = true
        progress?.cancel()
        coordinator?.cancel()
        pending.removeAll()
        batch = nil
        progress = nil
        coordinator = nil
        problem = nil
        showing = false
    }
}

// Ordered photo/video selection follows XauXat 370. See ios/NOTICE.md.
private struct XauOrderedMediaPicker: UIViewControllerRepresentable {
    let videoOnly: Bool
    let pick: ([NSItemProvider]) -> Void

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let pick: ([NSItemProvider]) -> Void
        init(_ pick: @escaping ([NSItemProvider]) -> Void) { self.pick = pick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            pick(results.map(\.itemProvider))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = videoOnly ? .videos : .any(of: [.images, .videos])
        config.selection = .ordered
        config.selectionLimit = XauAttachmentBatch.maxItems
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: PHPickerViewController, coordinator: Coordinator) {
        controller.delegate = nil
    }
}

private struct XauDocumentPicker: UIViewControllerRepresentable {
    let multiple: Bool
    let pick: ([URL]) -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let pick: ([URL]) -> Void
        init(_ pick: @escaping ([URL]) -> Void) { self.pick = pick }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { pick([]) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            pick(urls)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)
        picker.allowsMultipleSelection = multiple
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: UIDocumentPickerViewController, coordinator: Coordinator) {
        controller.delegate = nil
    }
}
