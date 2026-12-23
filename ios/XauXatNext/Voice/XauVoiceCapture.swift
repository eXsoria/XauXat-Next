import AVFoundation
import Combine
import UIKit

@MainActor
final class XauVoiceCapture: ObservableObject {
    static let maximum = TimeInterval(300)
    @Published private(set) var gesture = VoiceRecordingInteraction()
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels: [CGFloat] = []
    @Published private var draft: XauVoiceDraft?
    @Published private(set) var processing = false
    private var maskWorker: Task<Data?, Never>?
    private var requested: XauVoiceEffect = .natural
    @Published var listenOnce = false
    var clip: XauPickedAttachment? {
        guard var selected = draft?.playable else { return nil }
        if listenOnce { selected.single = .listenOnce }
        return selected
    }
    var hasRecording: Bool { draft != nil }
    @Published private(set) var submission: UUID?
    @Published var problem: String?
    private var recorder: AVAudioRecorder?
    private var meter: Task<Void, Never>?
    private var generation = UUID()
    private var prior: TimeInterval = 0
    private var ownsSession = false
    var visible: Bool { gesture.active || hasRecording }

    func resumeAfterPreview() {
        guard hasRecording, submission == nil, !gesture.active, !processing else { return }
        NotificationCenter.default.post(name: .xauVoiceWillRecord, object: nil)
        begin(locked: true)
    }

    func begin(locked: Bool) {
        guard submission == nil, !gesture.active, !processing, prior + 0.3 < Self.maximum else { return }
        requested = XauVoiceEffect.current
        guard requested != .unavailable else {
            problem = "Seleciona um efeito de voz disponível antes de gravar."
            return
        }
        gesture.reset()
        guard let id = gesture.begin(locked: locked) else { return }
        generation = id
        problem = nil
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: start(id)
        case .undetermined:
            // System authorization may end the gesture. A late approval can
            // never start a fresh recording without a new touch.
            session.requestRecordPermission { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.generation == id, self.gesture.requestID == id else { return }
                    if granted { self.start(id) } else { self.denied() }
                }
            }
        default: denied()
        }
    }

    private func denied() {
        cancelSegment()
        problem = "Permite o acesso ao microfone nas Definições do iPhone para gravares mensagens de voz."
    }

    private func start(_ id: UUID) {
        guard generation == id, gesture.requestID == id,
              UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable else {
            cancelSegment()
            return
        }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try audio.setActive(true)
            ownsSession = true
            let url = try XauVoiceFiles.location()
            let device = try AVAudioRecorder(url: url, settings: XauVoiceFiles.settings)
            recorder = device
            device.isMeteringEnabled = true
            guard device.prepareToRecord() else { throw PairedFailure.unavailable }
            try XauVoiceFiles.protect(url)
            guard device.record(forDuration: Self.maximum - prior), gesture.started(id) else {
                throw PairedFailure.unavailable
            }
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    if Task.isCancelled || self?.tick(id) != true { return }
                }
            }
        } catch {
            cancelSegment()
            problem = "Não foi possível iniciar a gravação."
        }
    }

    private func tick(_ id: UUID) -> Bool {
        guard gesture.requestID == id, let recorder else { return false }
        if !recorder.isRecording || elapsed >= Self.maximum {
            finish(send: false)
            return false
        }
        elapsed = min(Self.maximum, prior + recorder.currentTime)
        recorder.updateMeters()
        levels.append(CGFloat(pow(10, recorder.averagePower(forChannel: 0) / 35)))
        if levels.count > 40 { levels.removeFirst() }
        return true
    }

    func move(x: Double, y: Double) {
        if gesture.move(x: x, y: y) == .cancel { cancelSegment() }
    }

    func release(_ timing: VoiceRecordingTouchTiming) {
        switch gesture.release(touch: timing) {
        case .finish: finish(send: true)
        case .cancel: cancelSegment()
        default: break
        }
    }

    func interrupted() {
        guard gesture.active, gesture.phase != .finishing else { return }
        if gesture.ready { finish(send: false) } else { cancelSegment() }
    }

    func finish(send: Bool) {
        guard gesture.ready, let recorder, gesture.phase != .finishing else { return }
        let id = generation
        let url = recorder.url
        // Resume from the original, otherwise each pause would add a second pitch shift.
        let previous = draft?.source
        gesture.prepareToFinish()
        stop()
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: url) }
                return try? XauVoiceFiles.finalize(url: url, previous: previous)
            }.value
            guard generation == id, UIApplication.shared.applicationState == .active else { return }
            guard let (audio, seconds) = result else {
                cancelSegment()
                problem = "Não foi possível preparar a gravação. Tenta novamente."
                return
            }
            draft = XauVoiceDraft(source: audio, effect: requested)
            elapsed = seconds
            prior = seconds
            gesture.finish()
            prepare(send: send)
        }
    }

    func updateEffect() {
        guard submission == nil, !gesture.active, let draft else { return }
        let effect = XauVoiceEffect.current
        guard effect != draft.effect || (clip == nil && !processing) else { return }
        maskWorker?.cancel()
        maskWorker = nil
        processing = false
        problem = nil
        self.draft?.select(effect)
        prepare(send: false)
    }

    private func prepare(send: Bool) {
        guard let draft else { return }
        if draft.effect == .natural {
            if send { requestSend() }
            return
        }
        guard draft.effect.requiresRendering else {
            problem = "O efeito pedido está indisponível. A gravação original foi mantida."
            return
        }
        processing = true
        let worker = Task.detached(priority: .userInitiated) {
            try? XauVoiceRenderer.render(draft.source.data, effect: draft.effect)
        }
        maskWorker = worker
        let ticket = draft.revision
        Task { [weak self] in
            let result = await worker.value
            guard !worker.isCancelled, let self, self.draft?.revision == ticket else { return }
            self.maskWorker = nil
            self.processing = false
            guard UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else { self.discard(); return }
            guard let result, self.draft?.apply(result, revision: ticket) == true else {
                self.problem = "Não foi possível aplicar o efeito. A gravação foi mantida e não foi enviada. Escolhe outro filtro ou tenta novamente."
                return
            }
            if send { self.requestSend() }
        }
    }

    func requestSend() {
        guard submission == nil, !gesture.active, !processing, let draft else { return }
        guard draft.effect == XauVoiceEffect.current else {
            problem = "O efeito mudou. Confirma a tua escolha antes de enviar."
            return
        }
        guard clip != nil else { updateEffect(); return }
        submission = UUID()
    }

    func complete(_ ticket: UUID, error: Error?) {
        guard submission == ticket else { return }
        submission = nil
        if let error {
            if error is CancellationError {
                problem = "Envio cancelado. A gravação está pronta para ouvir ou enviar."
            } else if (error as? PairedFailure) == .uncertain || (error as? PairedFailure) == .closed {
                discard()
            } else {
                problem = "Não foi possível enviar a gravação. Podes ouvi-la e tentar novamente."
            }
        } else { discard() }
    }

    func discard() {
        maskWorker?.cancel()
        maskWorker = nil
        processing = false
        draft = nil
        submission = nil
        prior = 0
        problem = nil
        cancelSegment()
    }

    func cancelSegment() {
        if !hasRecording { listenOnce = false }
        generation = UUID()
        let url = recorder?.url
        stop()
        if let url { try? FileManager.default.removeItem(at: url) }
        levels = []
        elapsed = prior
        gesture.reset()
        if hasRecording { gesture.finish() }
    }

    private func stop() {
        meter?.cancel()
        meter = nil
        recorder?.stop()
        recorder = nil
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
        }
    }
}

enum XauVoiceFiles {
    static var settings: [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000,
         AVEncoderBitRateKey: 32_000, AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_VariableConstrained,
         AVNumberOfChannelsKey: 1]
    }

    // One protected scratch directory per app. After crashes purge only
    // generated recordings before allocating this launch's first segment.
    private static let folder: URL? = {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("XauVoice", isDirectory: true)
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            try protect(root)
            for url in try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where url.pathExtension == "m4a" && UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
                try? manager.removeItem(at: url)
            }
            return root
        } catch { return nil }
    }()

    static func location() throws -> URL {
        guard let folder else { throw PairedFailure.unavailable }
        return folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
    }

    static func protect(_ url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    }

    static func finalize(url: URL, previous: XauPickedAttachment?) throws -> (XauPickedAttachment, TimeInterval) {
        let data: Data
        if let previous {
            let first = try location()
            defer { try? FileManager.default.removeItem(at: first) }
            try previous.data.write(to: first, options: .completeFileProtection)
            let joined = try location()
            defer { try? FileManager.default.removeItem(at: joined) }
            try join([first, url], to: joined)
            data = try Data(contentsOf: joined)
        } else {
            data = try Data(contentsOf: url)
        }
        guard !data.isEmpty, data.count <= XauPickedAttachment.maxBytes else { throw PairedFailure.invalid }
        let seconds = try AVAudioPlayer(data: data).duration
        guard seconds.isFinite, seconds >= VoiceRecordingInteraction.minimumRecordingDuration,
              seconds <= 301 else { throw PairedFailure.invalid }
        let clip = XauPickedAttachment(name: "voice-\(UUID().uuidString).m4a", kind: "voice", data: data,
                                       preview: nil, duration: max(1, min(300, Int(seconds.rounded()))))
        return (clip, min(seconds, 300))
    }

    private static func join(_ segments: [URL], to target: URL) throws {
        let output = try AVAudioFile(forWriting: target, settings: settings)
        try protect(target)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 4096) else {
            throw PairedFailure.invalid
        }
        for url in segments {
            let input = try AVAudioFile(forReading: url)
            guard input.processingFormat == output.processingFormat else { throw PairedFailure.invalid }
            while input.framePosition < input.length {
                try input.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0 else { break }
                try output.write(from: buffer)
            }
        }
    }
}
