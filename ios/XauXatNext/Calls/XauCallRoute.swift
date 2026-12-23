import AVFoundation
@preconcurrency import WebRTC

/// Owned by one XauCallAudio. Prevent automatic capture and playout until
/// the audio service has verified the route and the negotiated media.
final class XauCallRoute {
    let peer: RTCPeerConnection
    let track: RTCAudioTrack
    private let session = RTCAudioSession.sharedInstance()
    private var active = false
    private var closed = false
    private var previous: (category: String, options: AVAudioSession.CategoryOptions, mode: String)?

    init(peer: RTCPeerConnection, factory: RTCPeerConnectionFactory) {
        self.peer = peer
        let session = RTCAudioSession.sharedInstance()
        session.useManualAudio = true
        session.isAudioEnabled = false
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let source = factory.audioSource(with: constraints)
        track = factory.audioTrack(with: source, trackId: "audio0")
        track.isEnabled = false
    }

    func activate(speaker: Bool) throws {
        guard !closed else { throw XauCallError.ended }
        if !active {
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            let system = AVAudioSession.sharedInstance()
            previous = (system.category.rawValue, system.categoryOptions, system.mode.rawValue)
            try session.setCategory(AVAudioSession.Category.playAndRecord.rawValue, with: [.allowBluetooth])
            try session.setMode(AVAudioSession.Mode.voiceChat.rawValue)
            try session.setActive(true)
            active = true
        }
        session.isAudioEnabled = true
        try output(speaker: speaker)
    }

    func output(speaker: Bool) throws {
        session.lockForConfiguration()
        defer { session.unlockForConfiguration() }
        do {
            try session.overrideOutputAudioPort(speaker ? .speaker : .none)
        } catch { throw XauCallError.unavailable }
    }

    func suspend() {
        track.isEnabled = false
        session.isAudioEnabled = false
    }

    func close() {
        guard !closed else { return }
        closed = true
        suspend()
        peer.delegate = nil
        peer.close()
        if let previous {
            session.lockForConfiguration()
            defer { session.unlockForConfiguration() }
            if active {
                try? session.overrideOutputAudioPort(.none)
                try? session.setActive(false)
            }
            try? session.setCategory(previous.category, with: previous.options)
            try? session.setMode(previous.mode)
            active = false
        }
    }

    deinit { close() }
}
