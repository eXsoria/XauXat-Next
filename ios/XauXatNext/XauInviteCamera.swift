// Camera frames remain inside AVFoundation. Only QR text reaches the UI.
import AVFoundation
import SwiftUI

struct XauInviteCamera: UIViewRepresentable {
    let receive: (Result<String, XauInviteQR.Failure>) -> Void

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        private let queue = DispatchQueue(label: "XauXat.qr.camera", qos: .userInitiated)
        let session = AVCaptureSession()
        private var receive: ((Result<String, XauInviteQR.Failure>) -> Void)?

        init(_ receive: @escaping (Result<String, XauInviteQR.Failure>) -> Void) {
            self.receive = receive
        }

        func start() {
            queue.async { [self] in
                guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                      let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: device),
                      session.canAddInput(input) else { finish(.failure(.camera)); return }
                if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
                session.addInput(input)
                let output = AVCaptureMetadataOutput()
                guard session.canAddOutput(output) else { finish(.failure(.camera)); return }
                session.addOutput(output)
                guard output.availableMetadataObjectTypes.contains(.qr) else {
                    finish(.failure(.camera)); return
                }
                output.setMetadataObjectsDelegate(self, queue: queue)
                output.metadataObjectTypes = [.qr]
                session.startRunning()
                if !session.isRunning { finish(.failure(.camera)) }
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            let strings = objects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
            guard !strings.isEmpty else { return }
            do { finish(.success(try XauInviteQR.single(strings))) }
            catch { finish(.failure(error as? XauInviteQR.Failure ?? .invalid)) }
        }

        private func finish(_ result: Result<String, XauInviteQR.Failure>) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let callback = self.receive else { return }
                self.receive = nil
                callback(result)
            }
        }

        func stop() {
            receive = nil
            queue.async { [session] in
                if session.isRunning { session.stopRunning() }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(receive) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }

    func updateUIView(_ uiView: Preview, context: Context) {}

    static func dismantleUIView(_ uiView: Preview, coordinator: Coordinator) {
        coordinator.stop()
        uiView.preview.session = nil
    }
}
