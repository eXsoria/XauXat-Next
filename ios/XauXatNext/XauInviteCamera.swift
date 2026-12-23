// Camera frames remain inside AVFoundation. Only QR text reaches the UI.
import AVFoundation
import SwiftUI

typealias InviteCameraResult = Result<String, XauInviteQR.Failure>

protocol InviteCameraSource: AnyObject {
    var session: AVCaptureSession { get }
    func start(on queue: DispatchQueue, report: @escaping @Sendable (InviteCameraResult) -> Void)
    func stop()
}

// Configuration, metadata callbacks and shutdown share the capture queue.
// Keep the delegate independent of the main-actor SwiftUI coordinator.
private final class MetadataCamera: NSObject, InviteCameraSource, AVCaptureMetadataOutputObjectsDelegate {
    private let purpose: XauInviteQR.Purpose
    init(purpose: XauInviteQR.Purpose = .invitation) {
        self.purpose = purpose
        super.init()
    }

    let session = AVCaptureSession()
    private var output: AVCaptureMetadataOutput?
    private var report: (@Sendable (InviteCameraResult) -> Void)?

    func start(on queue: DispatchQueue, report: @escaping @Sendable (InviteCameraResult) -> Void) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { report(.failure(.camera)); return }
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        guard session.canAddInput(input) else { report(.failure(.camera)); return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { report(.failure(.camera)); return }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            report(.failure(.camera)); return
        }
        self.output = output
        self.report = report
        output.setMetadataObjectsDelegate(self, queue: queue)
        output.metadataObjectTypes = [.qr]
        session.startRunning()
        if !session.isRunning { report(.failure(.camera)) }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard let report else { return }
        let strings = objects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
        guard !strings.isEmpty else { return }
        self.report = nil
        do { report(.success(try XauInviteQR.single(strings, for: purpose))) }
        catch { report(.failure(error as? XauInviteQR.Failure ?? .invalid)) }
    }

    func stop() {
        report = nil
        output?.setMetadataObjectsDelegate(nil, queue: nil)
        output = nil
        if session.isRunning { session.stopRunning() }
    }
}

struct XauInviteCamera: UIViewRepresentable {
    var purpose: XauInviteQR.Purpose = .invitation
    let receive: (InviteCameraResult) -> Void

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    @MainActor
    final class Coordinator {
        private static let queue = DispatchQueue(label: "XauXat.qr.camera", qos: .userInitiated)
        private let source: InviteCameraSource
        private var receive: ((InviteCameraResult) -> Void)?
        private var startup: DispatchWorkItem?

        init(_ receive: @escaping (InviteCameraResult) -> Void, source: InviteCameraSource = MetadataCamera()) {
            self.receive = receive
            self.source = source
        }

        func start(_ view: Preview) {
            guard startup == nil, receive != nil else { return }
            view.preview.session = source.session
            let queue = Self.queue
            let report: @Sendable (InviteCameraResult) -> Void = { [weak self] result in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let callback = self.receive else { return }
                    self.receive = nil
                    callback(result)
                }
            }
            let work = DispatchWorkItem { @Sendable [source] in
                source.start(on: queue, report: report)
            }
            startup = work
            queue.async(execute: work)
        }

        func stop(_ view: Preview) {
            receive = nil
            guard let work = startup else { return }
            startup = nil
            work.cancel()
            // Changing preview.session modifies the capture graph. Keep the
            // view and delegate alive until setup and stopRunning have returned.
            Self.queue.async { [source] in
                source.stop()
                DispatchQueue.main.async {
                    if view.preview.session === source.session { view.preview.session = nil }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(receive, source: MetadataCamera(purpose: purpose)) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        context.coordinator.start(view)
        return view
    }

    func updateUIView(_ uiView: Preview, context: Context) {}

    static func dismantleUIView(_ uiView: Preview, coordinator: Coordinator) {
        coordinator.stop(uiView)
    }
}
