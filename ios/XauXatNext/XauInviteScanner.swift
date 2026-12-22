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

struct XauInviteReader: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var permission = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var showingPicker = false
    @State private var selecting = false
    @State private var selected: NSItemProvider?
    @State private var loading: Progress?
    @State private var problem: XauInviteQR.Failure?
    @State private var generation = UUID()
    @State private var delivered = false
    @State private var visible = false
    let onRead: (String) -> Void

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool {
        visible && scene == .active && !delivered && !selecting && loading == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Lê um código QR ou escolhe uma imagem")
                    .font(.system(size: 13))
                    .textCase(.uppercase)
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 5)
                    .padding(.bottom, 8)
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { camera }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(spacing: 4) {
                    Button {
                        generation = UUID()
                        problem = nil
                        selected = nil
                        selecting = true
                        showingPicker = true
                    } label: {
                        Label("Escolher imagem QR da fototeca", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("invite.photo")
                    Button {
                        // Never inspect the pasteboard on opening the scanner.
                        read([UIPasteboard.general.string ?? ""])
                    } label: {
                        Label("Colar link", systemImage: "doc.on.clipboard")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("invite.paste")
                }
                .disabled(!active)
                .padding(.top, 16)
                if let problem {
                    Text(problem.message)
                        .font(.footnote).foregroundStyle(palette.danger)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 25)
        }
        .foregroundStyle(palette.ivory)
        .tint(palette.ivory)
        .background((scheme == .dark ? Color(white: 0.115) : palette.background).ignoresSafeArea())
        .sheet(isPresented: $showingPicker, onDismiss: readSelectedImage) {
            XauQRPhotoPicker { provider in
                selected = provider
                showingPicker = false
            }
        }
        .onAppear {
            visible = true
            delivered = false
            refreshPermission()
        }
        .onChange(of: scene) { phase in
            if phase == .active { refreshPermission() }
            else if phase == .background { cancelRead() }
        }
        .onDisappear {
            visible = false
            if !selecting { cancelRead() }
        }
    }

    @ViewBuilder private var camera: some View {
        if loading != nil {
            ProgressView("A ler código QR…")
        } else if active, permission == .authorized, problem == nil {
            let ticket = generation
            XauInviteCamera { result in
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
                    default: Label("Toca para ler", systemImage: "qrcode.viewfinder")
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
        selected = nil
    }

    private func readSelectedImage() {
        selecting = false
        defer { selected = nil }
        guard let provider = selected, active else { return }
        let ticket = generation
        loading = provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
            // The provider owns the file and deletes it when this callback returns.
            let result: Result<String, XauInviteQR.Failure>
            do {
                guard let url else { throw XauInviteQR.Failure.noCode }
                result = .success(try XauInviteQR.readImage(at: url))
            } catch {
                result = .failure(error as? XauInviteQR.Failure ?? .noCode)
            }
            DispatchQueue.main.async {
                guard ticket == generation else { return }
                loading = nil
                finish(result)
            }
        }
    }

    private func read(_ strings: [String]) {
        do { finish(.success(try XauInviteQR.single(strings))) }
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

private struct XauQRPhotoPicker: UIViewControllerRepresentable {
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
        config.filter = .images
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
}
