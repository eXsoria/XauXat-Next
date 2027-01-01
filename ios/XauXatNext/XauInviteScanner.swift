// XauXat 2.0. Layout adapted from XauXat 141caa446,
// apps/ios/Shared/Views/NewChat/NewChatView.swift. See ios/NOTICE.md.
// 2026-12-22 · Native camera, limited photo selection and explicit paste.
import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Present this wrapper as a standalone sheet. A segmented New Chat view
/// can instead use XauInviteReader and handle navigation in its callback.
struct XauInviteScanner: View {
    @Environment(\.dismiss) private var dismiss
    let onRead: (String) -> Void

    var body: some View {
        NavigationView {
            XauInviteReader { link in
                dismiss()
                onRead(link)
            }
            .navigationTitle("Ler código QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

/// Keep the camera suspended until the picker has actually dismissed.
/// A delegate may finish after a cancellation or a different presentation.
struct XauQRPhotoSelection {
    struct Ticket: Identifiable { let id = UUID() }
    var picker: Ticket?
    private var selected: NSItemProvider?
    private var presenting = false
    var pending: Bool { presenting || selected != nil }
    var decoded: Result<String, XauInviteQR.Failure>?

    mutating func takeResult(whenActive active: Bool) -> Result<String, XauInviteQR.Failure>? {
        guard active, let result = decoded else { return nil }
        decoded = nil
        return result
    }

    mutating func begin() -> UUID? {
        guard !pending, decoded == nil else { return nil }
        let next = Ticket()
        presenting = true
        picker = next
        return next.id
    }

    mutating func pick(_ provider: NSItemProvider?, for ticket: UUID) {
        guard picker?.id == ticket else { return }
        selected = provider
        picker = nil
    }

    mutating func dismissed() {
        if picker == nil { presenting = false }
    }

    mutating func takeProvider() -> NSItemProvider? {
        guard !presenting, let provider = selected else { return nil }
        selected = nil
        return provider
    }
}

struct XauInviteReader: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var photo = XauQRPhotoSelection()
    @State private var loading: Progress?
    @State private var problem: XauInviteQR.Failure?
    @State private var generation = UUID()
    @State private var delivered = false
    @State private var visible = false
    @State private var cameraRequested = false
    // "New conversation" opens the reader without starting the camera,
    // even if the user previously granted permission for an explicit scan.
    var startsCamera = true
    var suspended = false
    var purpose: XauInviteQR.Purpose = .invitation
    let onRead: (String) -> Void

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var ready: Bool {
        visible && !suspended && scene == .active && !delivered && loading == nil
    }
    private var active: Bool { ready && !photo.pending && photo.decoded == nil }

    // ConnectView e ScannerInView de NewChatView.swift, eXsoria/XauXat
    // 8d263036 (AGPL-3.0-only). Mantém a aquisição de imagem do Next.
    private var xauXatAccent: Color {
        scheme == .dark
            ? Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255)
            : Color(red: 23 / 255, green: 19 / 255, blue: 14 / 255)
    }

    private var xauXatSecondary: Color {
        scheme == .dark
            ? Color(red: 139 / 255, green: 135 / 255, blue: 127 / 255)
            : Color(red: 105 / 255, green: 97 / 255, blue: 88 / 255)
    }

    private var xauXatBackground: Color {
        scheme == .dark
            ? Color(red: 29 / 255, green: 29 / 255, blue: 30 / 255)
            : Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Lê um código QR ou escolhe uma imagem")
                        .font(.system(size: 13, weight: .regular))
                        .textCase(.uppercase)
                        .foregroundStyle(xauXatSecondary)
                        .padding(.horizontal, 25)

                    scanner
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)

                    if let problem {
                        Text(purpose == .verification && problem == .invalid
                             ? "O código de segurança é inválido." : problem.message)
                            .font(.footnote).foregroundStyle(palette.danger)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 20)
                            .padding(.top, 16)
                    }

                    Spacer(minLength: 24)
                }
                .frame(width: geometry.size.width, alignment: .leading)
                .padding(.top, 25)
            }
            .frame(width: geometry.size.width)
        }
        .background(
            xauXatBackground
                .ignoresSafeArea()
        )
        .tint(xauXatAccent)
        .sheet(item: $photo.picker, onDismiss: {
            photo.dismissed()
            readSelectedImage()
        }) { ticket in
            XauSinglePhotoPicker { provider in
                photo.pick(provider, for: ticket.id)
            }
        }
        .onAppear {
            visible = true
            refreshPermission()
            readSelectedImage()
        }
        .onChange(of: scene) { phase in
            if phase == .active {
                refreshPermission()
                deliverImage()
                readSelectedImage()
            } else if phase == .background {
                cancelRead()
            }
        }
        .onChange(of: suspended) { paused in
            if !paused { deliverImage(); readSelectedImage() }
        }
        .onChange(of: photo.decoded != nil) { hasResult in
            if hasResult { deliverImage() }
        }
        .onDisappear {
            visible = false
            if !photo.pending { cancelRead() }
        }
    }

    private var scanner: some View {
        VStack(spacing: 16) {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { camera }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button {
                guard active, let ticket = photo.begin() else { return }
                generation = ticket
                problem = nil
            } label: {
                Label("Escolher imagem QR da fototeca", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!active)
            .accessibilityIdentifier("invite.photo")

            if loading != nil {
                ProgressView("A ler código QR…")
            }

            Button {
                // Paste remains explicit, even after returning from Photos.
                guard active else { return }
                read([UIPasteboard.general.string ?? ""])
            } label: {
                Label(purpose == .verification ? "Colar código" : "Colar link", systemImage: "doc.on.clipboard")
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(!active)
            .accessibilityIdentifier("invite.paste")
        }
    }

    @ViewBuilder private var camera: some View {
        if active, startsCamera || cameraRequested, permission == .authorized, problem == nil {
            let ticket = generation
            XauInviteCamera(purpose: purpose) { result in
                guard ticket == generation, active else { return }
                finish(result)
            }
            .id(ticket)
            .accessibilityLabel("Câmara para ler código QR")
        } else {
            Button(action: enableCamera) {
                Group {
                    switch permission {
                    case .denied: Label("Ativar acesso à câmara", systemImage: "camera")
                    case .restricted: Text("Câmara indisponível")
                    case .authorized: Label("Toca para ler", systemImage: "qrcode.viewfinder")
                    default: Label("Toca para ler", systemImage: "qrcode")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
            }
            .disabled(!active || permission == .restricted)
            .accessibilityIdentifier("invite.camera")
        }
    }

    private func enableCamera() {
        cameraRequested = true
        problem = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { refreshPermission() }
            }
        case .denied:
            if let settings = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(settings)
            }
        default: refreshPermission()
        }
    }

    private func refreshPermission() {
        permission = AVCaptureDevice.authorizationStatus(for: .video)
    }

    private func cancelRead() {
        generation = UUID()
        loading?.cancel()
        loading = nil
        photo = XauQRPhotoSelection()
    }

    private func readSelectedImage() {
        // A full-screen picker can dismiss before the reader reappears.
        guard ready, let provider = photo.takeProvider() else { return }
        let ticket = generation
        loading = Self.load(provider, for: purpose) { result in
            guard ticket == generation, loading != nil else { return }
            loading = nil
            photo.decoded = result
        }
    }

    // Read the current scene phase from the view, not the one captured
    // when the provider started. Backgrounding discards this result.
    private func deliverImage() {
        let foreground = ready && UIApplication.shared.applicationState == .active &&
            UIApplication.shared.isProtectedDataAvailable
        if let result = photo.takeResult(whenActive: foreground) { finish(result) }
    }

    // NSItemProvider may call back on a worker queue. Keep decoding out
    // of the view's actor and only hand the result back to the main actor.
    nonisolated static func load(
        _ provider: NSItemProvider,
        for purpose: XauInviteQR.Purpose = .invitation,
        completion: @escaping @MainActor @Sendable (Result<String, XauInviteQR.Failure>) -> Void
    ) -> Progress {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            // The provider owns the file and deletes it when this callback returns.
            let result: Result<String, XauInviteQR.Failure>
            do {
                guard let url else { throw XauInviteQR.Failure.noCode }
                result = .success(try XauInviteQR.readImage(at: url, for: purpose))
            } catch {
                result = .failure(error as? XauInviteQR.Failure ?? .noCode)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func read(_ strings: [String]) {
        do { finish(.success(try XauInviteQR.single(strings, for: purpose))) }
        catch { finish(.failure(error as? XauInviteQR.Failure ?? .invalid)) }
    }

    private func finish(_ result: Result<String, XauInviteQR.Failure>) {
        guard active, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        generation = UUID()
        switch result {
        case .success(let value):
            delivered = true
            onRead(value)
        case .failure(let failure):
            problem = failure
        }
    }
}

private extension XauInviteQR.Failure {
    var message: String {
        switch self {
        case .noCode: return "Não foi possível ler o código QR. Escolhe uma imagem nítida com o código completo."
        case .multipleCodes: return "Há vários códigos QR. Mostra apenas o que queres ler."
        case .invalid: return "O código ou o link não contém um convite válido."
        case .camera: return "Câmara indisponível. Tenta novamente ou escolhe uma imagem."
        }
    }
}

struct XauSinglePhotoPicker: UIViewControllerRepresentable {
    var video = false
    let pick: (NSItemProvider?) -> Void

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let pick: (NSItemProvider?) -> Void
        init(_ pick: @escaping (NSItemProvider?) -> Void) { self.pick = pick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            pick(results.first?.itemProvider)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(pick) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = video ? .videos : .images
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: PHPickerViewController, coordinator: Coordinator) {
        controller.delegate = nil
    }
}
