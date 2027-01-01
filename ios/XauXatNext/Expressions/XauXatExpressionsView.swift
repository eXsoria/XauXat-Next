// Adapted from eXsoria/XauXat b69f3e3b6 (370). See ios/NOTICE.md.
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import ImageIO
import PhotosUI

/// Stickers send on tap. Sounds have separate preview and selection actions.
@MainActor
struct XauXatExpressionsView: View {
    @ObservedObject var library: XauXatExpressionLibrary
    @Binding var kind: XauXatExpressionKind
    let allowSounds: Bool
    let send: ((XauPickedAttachment) async throws -> Void)?
    let close: () -> Void
    let choose: (XauExpressionSound) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scene
    @State private var pack = "all"
    @State private var query = ""
    @State private var importing = false
    @State private var pickingStickers = false
    @State private var croppingStickers = false
    @State private var pickedPhotos: [NSItemProvider] = []
    @State private var sending = false
    @State private var importTask: Task<Void, Never>?
    @State private var busy = false
    @State private var error: String?
    @State private var player: AVAudioPlayer?
    @State private var previewTask: Task<Void, Never>?
    @State private var playing: UUID?
    @State private var thumbnails: [UUID: UIImage] = [:]

    private var visibleItems: [XauXatExpression] {
        XauXatExpression.visible(library.items, kind: kind, pack: pack, query: query)
    }

    private var allowedTypes: [UTType] {
        if kind == .sticker { return [.png, .jpeg] + [UTType(filenameExtension: "webp")].compactMap { $0 } }
        return [.mpeg4Audio, .mp3, .wav, .aiff] + [UTType(filenameExtension: "caf")].compactMap { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        packButton("all", "square.grid.2x2", "Todos")
                        packButton("recent", "clock", "Recentes")
                        packButton("favorites", "star", "Favoritos")
                        packButton("builtin", "face.smiling", "XauXat")
                        packButton("mine", "square.stack", "A minha coleção")
                    }
                }
                Menu {
                    if kind == .sticker {
                        Button("Escolher da fototeca") { stop(); pickingStickers = true }
                    }
                    Button("Escolher dos ficheiros") {
                        stop()
                        importing = true
                    }
                } label: { Image(systemName: "plus.circle").font(.title3) }
                    .accessibilityLabel(kind == .sticker ? "Adicionar autocolantes" : "Importar sons")
                    .disabled(busy || library.items.count >= XauXatExpressionLibrary.maxItems)
                Button(action: close) { Image(systemName: "chevron.down").font(.body.weight(.semibold)) }
                    .accessibilityLabel("Fechar autocolantes e sons")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Pesquisar neste dispositivo", text: $query)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                        .accessibilityLabel("Limpar pesquisa")
                }
            }
            .padding(8).background(Color.secondary.opacity(0.08)).cornerRadius(10)
            .padding(.horizontal, 12).padding(.vertical, 6)
            if send == nil && !sending {
                Text("O envio de anexos está indisponível nesta conversa.")
                    .font(.footnote).foregroundColor(.secondary).padding(.horizontal)
            }
            ScrollView {
                if visibleItems.isEmpty {
                    Text("Sem resultados. Usa + para importar.")
                        .font(.subheadline).foregroundColor(.secondary).padding()
                }
                LazyVGrid(columns: kind == .sound && dynamicTypeSize.isAccessibilitySize
                          ? [GridItem(.flexible())]
                          : [GridItem(.adaptive(minimum: kind == .sticker ? 76 : 120))], spacing: 12) {
                    ForEach(visibleItems) { item in tile(item) }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .accessibilityIdentifier("expression-items")
            if busy { ProgressView("A preparar…").font(.footnote) }
            if sending { ProgressView("A enviar…").font(.footnote) }
            Divider()
            HStack(spacing: 24) {
                kindButton(.sticker, "square.on.square", "Autocolantes")
                if allowSounds { kindButton(.sound, "waveform", "Sons") }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        .padding(.top, 8)
        .disabled(sending)
        .interactiveDismissDisabled(sending)
        .privacySensitive()
        .background(Color(uiColor: .secondarySystemBackground))
        .sheet(isPresented: $pickingStickers, onDismiss: { croppingStickers = !pickedPhotos.isEmpty }) {
            StickerPhotoPicker(limit: max(1, XauXatExpressionLibrary.maxItems - library.items.count)) { providers in
                if !providers.isEmpty, scene == .active {
                    stop()
                    pickedPhotos = providers
                }
                pickingStickers = false
            }
        }
        // Replacing the photo picker inside its own sheet left the editor
        // without safe areas, with its buttons behind the Dynamic Island.
        .fullScreenCover(isPresented: $croppingStickers, onDismiss: { pickedPhotos = [] }) {
            StickerCropSequence(
                providers: pickedPhotos,
                library: library,
                canSave: { scene == .active && UIApplication.shared.applicationState == .active },
                onSaved: {
                    query = ""
                    pack = "mine"
                    refreshThumbnails()
                },
                onDone: { croppingStickers = false }
            )
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: allowedTypes,
                      allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                let importKind = kind
                importMedia {
                    for url in urls {
                        try Task.checkCancellation()
                        try await library.importFile(url, kind: importKind)
                        pack = "mine"
                        query = ""
                    }
                }
            case .failure: self.error = XauXatExpressionError.invalidFile.localizedDescription
            }
        }
        .onAppear {
            do { try library.seedIfNeeded(); refreshThumbnails() }
            catch { self.error = XauXatExpressionError.unavailable.localizedDescription }
        }
        .onChange(of: kind) { _ in stop(); query = "" }
        .onChange(of: pack) { _ in stop() }
        .onDisappear { importTask?.cancel(); stop() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in stop() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in stop() }
        .alert("Autocolantes e sons", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private func importMedia(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        stop()
        importTask = Task {
            defer { busy = false; refreshThumbnails() }
            do { try await work() }
            catch is CancellationError { }
            catch { self.error = ((error as? XauXatExpressionError) ?? .invalidFile).localizedDescription }
        }
    }

    private func packButton(_ value: String, _ icon: String, _ title: LocalizedStringKey) -> some View {
        Button { pack = value } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.body)
                if value == "favorites" { Text(title).font(.subheadline) }
            }
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 36)
                .background(pack == value ? Color.accentColor.opacity(0.14) : .clear)
                .cornerRadius(9)
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(pack == value ? .isSelected : [])
    }

    private func kindButton(_ value: XauXatExpressionKind, _ icon: String, _ title: LocalizedStringKey) -> some View {
        Button { kind = value } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 2) {
                        Image(systemName: icon).font(.body.weight(kind == value ? .semibold : .regular))
                        Text(title).font(.caption.weight(kind == value ? .semibold : .regular))
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    Label(title, systemImage: icon).font(.subheadline.weight(kind == value ? .semibold : .regular))
                }
            }
            .foregroundColor(kind == value ? .accentColor : .secondary)
            .padding(.vertical, 4)
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(kind == value ? .isSelected : [])
        .disabled(busy)
    }

    private func select(_ item: XauXatExpression) {
        guard !busy, !sending, scene == .active, item.kind != .sound || allowSounds, let send else { return }
        stop()
        do {
            let file = try item.attachment(data: library.data(for: item))
            if item.kind == .sound {
                choose(XauExpressionSound(item: item, file: file, library: library))
                return
            }
            sending = true
            Task { @MainActor in
                defer { sending = false }
                do {
                    try await send(file)
                    try? library.markUsed(item)
                    close()
                } catch { self.error = XauXatExpression.sendError(error) }
            }
        } catch { self.error = XauXatExpressionError.unavailable.localizedDescription }
    }

    private func toggleFavorite(_ item: XauXatExpression) {
        guard !busy, !sending else { return }
        do {
            try library.toggleFavorite(item)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch { self.error = XauXatExpressionError.unavailable.localizedDescription }
    }

    private func tile(_ item: XauXatExpression) -> some View {
        VStack(spacing: 6) {
            Button {
                select(item)
            } label: {
                Group {
                    if item.kind == .sticker, let image = thumbnails[item.id] {
                        Image(uiImage: image).resizable().scaledToFit().frame(height: 72)
                    } else if item.kind == .sticker {
                        Image(systemName: "photo").frame(height: 72)
                    } else {
                        HStack(spacing: 8) {
                            Image(systemName: "waveform").font(.title2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                Text("\(item.duration)s").font(.caption).foregroundColor(.secondary)
                            }
                            Image(systemName: "arrow.up.circle.fill").accessibilityHidden(true)
                        }
                        .padding(10).background(Color.secondary.opacity(0.08)).cornerRadius(12)
                    }
                }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.kind == .sticker ? "Enviar autocolante \(item.title)" : "Escolher som \(item.title)")
            .disabled(busy || sending || send == nil)
            .contextMenu {
                Button {
                    toggleFavorite(item)
                } label: { Label(item.favorite ? "Remover dos favoritos" : "Adicionar aos favoritos", systemImage: "star") }
                Button(role: .destructive) {
                    do {
                        if playing == item.id { stop() }
                        try library.remove(item)
                        thumbnails[item.id] = nil
                    } catch { self.error = XauXatExpressionError.unavailable.localizedDescription }
                } label: { Label("Remover da coleção", systemImage: "trash") }
            }
            HStack(spacing: 4) {
                Button { toggleFavorite(item) } label: {
                    Image(systemName: item.favorite ? "star.fill" : "star")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("expression.favorite")
                .accessibilityLabel(item.favorite ? "Remover dos favoritos" : "Adicionar aos favoritos")
                .accessibilityValue(Text(verbatim: item.title))
                .disabled(busy || sending)
                if item.kind == .sound {
                    Button { preview(item) } label: {
                        Label(playing == item.id && player?.isPlaying == true ? "Parar" : "Ouvir",
                              systemImage: playing == item.id && player?.isPlaying == true ? "stop.fill" : "play.fill")
                            .font(.caption).padding(.vertical, 6).frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Ouvir \(item.title)")
                    .disabled(busy || sending)
                }
            }
        }
    }

    private func refreshThumbnails() {
        thumbnails = Dictionary(uniqueKeysWithValues: library.items.compactMap { item in
            guard item.kind == .sticker, let data = try? library.data(for: item),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 192
                  ] as CFDictionary) else { return nil }
            return (item.id, UIImage(cgImage: pixels))
        })
    }

    private func preview(_ item: XauXatExpression) {
        guard scene == .active else { return }
        if playing == item.id && player?.isPlaying == true { stop(); return }
        stop()
        do {
            let data = try library.data(for: item)
            let clip = try AVAudioPlayer(data: data)
            guard clip.duration.isFinite, clip.duration > 0, clip.duration <= 16 else {
                throw XauXatExpressionError.invalidFile
            }
            NotificationCenter.default.post(name: .xauVoiceWillRecord, object: nil)
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
            playing = item.id
            player = clip
            clip.volume = 0.65
            guard clip.play() else { throw XauXatExpressionError.invalidFile }
            let duration = clip.duration
            previewTask = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: UInt64((duration + 0.1) * 1_000_000_000)) }
                catch { return }
                stop()
            }
        } catch { self.error = XauXatExpressionError.unavailable.localizedDescription; stop() }
    }

    private func stop() {
        previewTask?.cancel()
        previewTask = nil
        player?.stop()
        player = nil
        // The microphone or a call may have taken ownership before SwiftUI
        // delivers this tray's disappearance. Never deactivate their session.
        let session = AVAudioSession.sharedInstance()
        if playing != nil && session.category == .playback {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        playing = nil
    }
}

// XauXat 8d263036 · Chat/ComposeMessage/XauXatExpressionsView.swift
private struct StickerCropSequence: View {
    let providers: [NSItemProvider]
    let library: XauXatExpressionLibrary
    let canSave: () -> Bool
    let onSaved: () -> Void
    let onDone: () -> Void

    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?
    @State private var index = 0
    @State private var image: UIImage?
    @State private var error: String?

    var body: some View {
        ZStack {
            if let image {
                XauXatStickerEditor(image: image, onCancel: advance) { cropped in
                    guard canSave() else { onDone(); return }
                    guard !saving, let data = cropped.pngData() else { return }
                    saving = true
                    saveTask = Task { @MainActor in
                        defer { saving = false }
                        guard !Task.isCancelled, canSave() else { return }
                        do {
                            try await library.importSticker(data)
                            guard !Task.isCancelled, canSave() else { return }
                            onSaved()
                            advance()
                        } catch is CancellationError {
                        } catch { self.error = XauXatExpressionError.invalidFile.localizedDescription }
                    }
                }
                .id(index)
                .disabled(saving)
            } else {
                VStack(spacing: 20) {
                    ProgressView("A preparar o conteúdo…")
                    Button("Cancelar", action: onDone)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
                .preferredColorScheme(.dark)
            }
        }
        .onDisappear { saveTask?.cancel() }
        .task(id: index) {
            guard providers.indices.contains(index), canSave() else { onDone(); return }
            do {
                let data = try await Self.loadStickerPhoto(providers[index])
                let pixels = try await Task.detached(priority: .userInitiated) {
                    try XauXatExpressionLibrary.stickerPhotoPixels(data, maxPixelSize: 2048)
                }.value
                try Task.checkCancellation()
                guard canSave() else { onDone(); return }
                image = UIImage(cgImage: pixels)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = XauXatExpressionError.invalidFile.localizedDescription }
            }
        }
        .alert("Não foi possível preparar o conteúdo", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { advance() }
        } message: { Text(error ?? "") }
    }

    private func advance() {
        if index + 1 == providers.count {
            onDone()
        } else {
            image = nil
            index += 1
        }
    }

    private static func loadStickerPhoto(_ provider: NSItemProvider) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                continuation.resume(with: Result {
                    if let error { throw error }
                    guard let url else { throw XauXatExpressionError.invalidFile }
                    let maxBytes = XauXatExpressionLibrary.maxInputBytes
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    guard let data = try file.read(upToCount: maxBytes + 1), !data.isEmpty else {
                        throw XauXatExpressionError.invalidFile
                    }
                    guard data.count <= maxBytes else { throw XauXatExpressionError.tooLarge }
                    return data
                })
            }
        }
    }

}

private struct StickerPhotoPicker: UIViewControllerRepresentable {
    let limit: Int
    let onPicked: ([NSItemProvider]) -> Void

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([NSItemProvider]) -> Void
        init(_ onPicked: @escaping ([NSItemProvider]) -> Void) { self.onPicked = onPicked }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPicked(results.map(\.itemProvider))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPicked) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = limit
        configuration.selection = .ordered
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        picker.view.accessibilityIdentifier = "sticker-photo-picker"
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {}
}
