import AVFoundation
import Combine
import UIKit
@preconcurrency import WebRTC

/// One instance per accepted call. The invite recipient offers, the inviter
/// answers. Signaling goes via the existing contact, never a separate socket.
@MainActor
final class XauCallAudio: NSObject, ObservableObject {
    enum State: Equatable { case idle, negotiating, connected, reconnecting, failed, ended }
    @Published private(set) var state: State = .idle
    @Published private(set) var muted = false
    @Published private(set) var speaker = false
    var onICE: ((String) -> Void)? {
        didSet { flushICE() }
    }

    static var configured: Bool { !XauCallRelay.bundled.isEmpty }
    private static weak var owner: XauCallAudio?
    private static let factory: RTCPeerConnectionFactory? = {
        RTCSetMinDebugLogLevel(.none)
        guard RTCInitializeSSL() else { return nil }
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory(),
                                        audioDevice: XauCallDevice.shared)
    }()

    private var relays: [XauCallRelay]
    private var route: XauCallRoute?
    private var exchange: XauCallKey? = XauCallKey()
    private var frames: XauCallFrames?

    func publicKey() throws -> String {
        guard state == .idle, let exchange else { throw XauCallError.ended }
        return exchange.advertised
    }

    func configureFrames(peerKey: String) throws {
        guard state == .idle, let exchange else { throw XauCallError.ended }
        frames = try XauCallFrames(exchange.agree(peerKey))
        self.exchange = nil
    }
    private var observations = Set<AnyCancellable>()
    private var timeout: Task<Void, Never>?
    private var local: [XauCallCandidate] = []
    private var known = Set<XauCallCandidate>()
    private var remote: [XauCallCandidate] = []
    private var sentExtras = 0
    private var receivedExtras = 0
    private var localReady = false
    private var sent = false
    private var remoteReady = false
    private var accepting = false
    private var connected = false
    private var relayed = false
    private var pairCheck: UUID?
    private var voice = XauCallVoice.original
    private(set) var inputFailed = false
    private var peer: RTCPeerConnection? { route?.peer }

    override convenience init() { self.init(relays: XauCallRelay.bundled) }

    init(relays: [XauCallRelay]) {
        self.relays = XauCallRelay.validated(relays) ? relays : []
        super.init()
    }

    func offer() async throws -> XauCallSession {
        try await start(offer: nil)
    }

    func answer(_ offer: XauCallSession) async throws -> XauCallSession {
        guard frames != nil else { throw XauCallError.invalidSignal }
        return try await start(offer: offer)
    }

    private func start(offer: XauCallSession?) async throws -> XauCallSession {
        guard state == .idle, Self.owner == nil else { throw XauCallError.unavailable }
        guard !relays.isEmpty else { throw XauCallError.configuration }
        Self.owner = self
        state = .negotiating
        observeInterruptions()
        do {
            let incoming = try offer.map { try XauCallWire.unpack($0, kind: .offer) }
            try checkActive()
            guard await microphoneAccess() else { throw XauCallError.permission }
            try checkActive()
            let route = try makeRoute()
            self.route = route
            relays.removeAll()
            setTimeout()
            let pc = route.peer
            if let (sdp, candidates) = incoming {
                try await pc.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp))
                try checkActive()
                // Modern 370 offers also reserve camera and screen tracks.
                // Negotiate only the first audio stream on either side.
                guard let mic = pc.transceivers.first, mic.mediaType == .audio else {
                    throw XauCallError.negotiation
                }
                // 379 reads transceiver 2 after applying our answer. Preserve
                // its reserved sections but send and receive nothing on them.
                for other in pc.transceivers.dropFirst() {
                    var error: NSError?
                    other.sender.track = nil
                    other.receiver.track?.isEnabled = false
                    other.setDirection(.inactive, error: &error)
                    guard error == nil, other.direction == .inactive else { throw XauCallError.negotiation }
                }
                mic.sender.track = route.track
                mic.setDirection(.sendRecv, error: nil)
                try await install(candidates, on: pc)
            } else {
                let stream = RTCRtpTransceiverInit()
                stream.streamIds = ["micCamera"]
                guard pc.addTransceiver(with: route.track, init: stream) != nil else {
                    throw XauCallError.negotiation
                }
            }
            try checkActive()
            let kind: XauCallWire.Kind = incoming == nil ? .offer : .answer
            let description = try await Self.description(for: pc, kind: kind)
            try checkActive()
            try await pc.setLocalDescription(description)
            try checkActive()
            guard let mic = pc.transceivers.first, mic.mediaType == .audio else {
                throw XauCallError.negotiation
            }
            frames?.install(mic)
            // Match 370's short wait. Slow relay allocations travel as extras.
            for _ in 0..<15 where local.isEmpty {
                try await Task.sleep(nanoseconds: 50_000_000)
                try checkActive()
            }
            let first = Array(local.prefix(8))
            let session = try XauCallWire.session(description.sdp, kind: kind, candidates: first)
            local.removeFirst(first.count)
            localReady = true
            return session
        } catch { throw fail(error) }
    }

    /// Call only after the contact engine has accepted the offer/answer.
    func sentSession() {
        guard localReady, !sent, peer != nil else { return }
        sent = true
        flushICE()
        activateIfReady()
    }

    func accept(_ answer: XauCallSession) async throws {
        guard let pc = peer, localReady, !remoteReady, !accepting else { throw XauCallError.unavailable }
        accepting = true
        defer { accepting = false }
        do {
            try checkActive()
            let (sdp, candidates) = try XauCallWire.unpack(answer, kind: .answer)
            try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
            try checkActive()
            guard let mic = pc.transceivers.first, mic.mediaType == .audio else {
                throw XauCallError.negotiation
            }
            frames?.install(mic)
            try await install(candidates, on: pc)
        } catch { throw fail(error) }
    }

    func addICE(_ compressed: String) async throws {
        try checkActive()
        guard receivedExtras < XauCallWire.extraCount else { throw XauCallError.invalidSignal }
        let candidates = try XauCallWire.candidates(compressed)
        receivedExtras += 1
        if remoteReady, let pc = peer {
            try await add(candidates, on: pc)
        } else {
            remote.append(contentsOf: candidates)
        }
    }

    func setMuted(_ value: Bool) {
        guard Self.owner === self else { return }
        muted = value
        if state == .connected { applyVoice() }
    }

    func setVoice(_ choice: XauCallVoice) {
        guard state != .ended && state != .failed else { return }
        voice = choice
        if state == .connected { applyVoice() }
    }

    private func applyVoice() {
        guard Self.owner === self, let route, connected, relayed, remoteReady, sent else { return }
        guard canCapture else { end(); return }
        route.track.isEnabled = false
        XauCallDevice.shared.activate(voice, muted: muted) { [weak self] in
            guard let self, Self.owner === self else { return }
            self.inputFailed = true
            self.finish(.failed)
        }
        route.track.isEnabled = !muted
    }

    func setSpeaker(_ value: Bool) throws {
        guard let route else { throw XauCallError.unavailable }
        if state == .connected { try route.output(speaker: value) }
        speaker = value
    }

    func end() { finish(.ended) }

    private func makeRoute() throws -> XauCallRoute {
        guard let factory = Self.factory else { throw XauCallError.unavailable }
        let config = RTCConfiguration()
        config.iceServers = relays.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        config.sdpSemantics = .unifiedPlan
        config.iceTransportPolicy = .relay
        config.iceCandidatePoolSize = 0
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.continualGatheringPolicy = .gatherContinually
        config.iceInactiveTimeout = 30_000
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil,
                                              optionalConstraints: ["DtlsSrtpKeyAgreement": kRTCMediaConstraintsValueTrue])
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw XauCallError.unavailable
        }
        return XauCallRoute(peer: pc, factory: factory)
    }

    private static func description(for pc: RTCPeerConnection, kind: XauCallWire.Kind) async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        return try await withCheckedThrowingContinuation { continuation in
            let complete: (RTCSessionDescription?, Error?) -> Void = { value, error in
                guard let value, error == nil else {
                    continuation.resume(throwing: XauCallError.negotiation)
                    return
                }
                continuation.resume(returning: value)
            }
            if kind == .offer { pc.offer(for: constraints, completionHandler: complete) }
            else { pc.answer(for: constraints, completionHandler: complete) }
        }
    }

    private func install(_ candidates: [XauCallCandidate], on pc: RTCPeerConnection) async throws {
        let waiting = remote
        remote.removeAll()
        remoteReady = true
        try await add(candidates + waiting, on: pc)
        activateIfReady()
    }

    private func add(_ candidates: [XauCallCandidate], on pc: RTCPeerConnection) async throws {
        for item in candidates {
            try checkActive()
            let ice = RTCIceCandidate(sdp: item.candidate, sdpMLineIndex: Int32(item.sdpMLineIndex ?? 0),
                                      sdpMid: item.sdpMid)
            let accepted = await withCheckedContinuation { result in
                pc.add(ice) { error in result.resume(returning: error == nil) }
            }
            try checkActive()
            guard accepted else { throw XauCallError.negotiation }
        }
    }

    private func flushICE() {
        guard sent, let onICE else { return }
        while !local.isEmpty, peer != nil, sentExtras < XauCallWire.extraCount {
            let batch = Array(local.prefix(8))
            guard let value = try? XauCallWire.pack(batch), value.utf8.count <= XauCallWire.extraLimit else {
                finish(.failed)
                return
            }
            local.removeFirst(batch.count)
            sentExtras += 1
            onICE(value)
        }
    }

    private func microphoneAccess() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted: return true
        case .undetermined:
            return await withCheckedContinuation { continuation in
                session.requestRecordPermission { continuation.resume(returning: $0) }
            }
        default: return false
        }
    }

    /// Whether the system call screen shows this call. Without it the
    /// audio never goes on behind a locked or hidden app.
    var shown: () -> Bool = { false }
    var systemReady: () -> Bool = { false }

    private var canCapture: Bool {
        XauCallPresence.canCapture(state: UIApplication.shared.applicationState,
                                   protected: UIApplication.shared.isProtectedDataAvailable,
                                   ready: systemReady(), held: flowing && shown())
    }

    /// Audio that already flows needs nothing from the conversation.
    private var flowing: Bool { state == .connected || state == .reconnecting }

    private func observeInterruptions() {
        [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification].forEach { name in
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.end() }.store(in: &observations)
        }
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.flowing, !self.systemReady() else { return }
                self.end()
            }.store(in: &observations)
        // Leaving the screen closes the conversation. A call that was still
        // being set up cannot finish without it. Flowing audio goes on.
        [UIApplication.didEnterBackgroundNotification,
         UIApplication.protectedDataWillBecomeUnavailableNotification].forEach { name in
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, !XauCallPresence.keepsAudio(connected: self.flowing, stopped: false,
                                                                 system: self.shown()) else { return }
                    self.end()
                }.store(in: &observations)
        }
    }

    private func checkActive() throws {
        guard Self.owner === self, !Task.isCancelled else { throw XauCallError.ended }
        guard XauCallPresence.runs(flowing: flowing, system: shown(),
                                   protected: UIApplication.shared.isProtectedDataAvailable,
                                   state: UIApplication.shared.applicationState) else { throw XauCallError.ended }
    }

    private func setTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
            guard let self, self.state != .connected else { return }
            self.finish(.failed)
        }
    }

    private func activateIfReady() {
        guard let route, state != .connected, connected, relayed, sent, remoteReady else { return }
        do {
            try checkActive()
            guard canCapture else { throw XauCallError.ended }
            try route.activate(speaker: speaker)
            applyVoice()
            timeout?.cancel()
            state = .connected
        } catch { finish(.failed) }
    }

    /// A reconnect can reuse the same ICE pair and produce no pair-change
    /// callback. Only the transport's current selected pair may resume audio.
    private func verifyReconnection(_ connection: RTCPeerConnection) {
        guard connected, state == .reconnecting else { return }
        let request = UUID()
        pairCheck = request
        connection.statistics { report in
            let entries = report.statistics
            let selected = entries.values.filter { $0.type == "transport" }.compactMap {
                $0.values["selectedCandidatePairId"] as? String
            }
            let allowed = !selected.isEmpty && selected.allSatisfy { id in
                guard let pair = entries[id], pair.type == "candidate-pair",
                      pair.values["state"] as? String == "succeeded",
                      let local = pair.values["localCandidateId"] as? String,
                      let remote = pair.values["remoteCandidateId"] as? String else { return false }
                return entries[local]?.values["candidateType"] as? String == "relay"
                    && entries[remote]?.values["candidateType"] as? String == "relay"
            }
            Task { @MainActor [weak self] in
                guard let self, self.pairCheck == request, self.peer === connection,
                      self.connected, self.state == .reconnecting, connection.connectionState == .connected else { return }
                self.pairCheck = nil
                guard allowed else { self.finish(.failed); return }
                self.relayed = true
                self.activateIfReady()
            }
        }
    }

    private func fail(_ error: Error) -> XauCallError {
        if state == .ended { return .ended }
        finish(.failed)
        return error as? XauCallError ?? .negotiation
    }

    private func finish(_ result: State) {
        guard state != .ended && state != .failed else { return }
        timeout?.cancel()
        timeout = nil
        observations.removeAll()
        pairCheck = nil
        if Self.owner === self { XauCallDevice.shared.suspend() }
        route?.close()
        frames?.close()
        frames = nil
        exchange = nil
        route = nil
        onICE = nil
        local.removeAll()
        known.removeAll()
        remote.removeAll()
        relays.removeAll()
        if Self.owner === self { Self.owner = nil }
        muted = false
        speaker = false
        state = result
    }
}

extension XauCallAudio: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ connection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}

    nonisolated func peerConnection(_ connection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {
        dataChannel.close()
    }

    nonisolated func peerConnection(_ connection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        guard let item = XauCallCandidate(sdpMid: candidate.sdpMid, sdpMLineIndex: Int(candidate.sdpMLineIndex),
                                          candidate: candidate.sdp).relay else { return }
        Task { @MainActor [weak self] in
            guard let self, self.peer === connection, self.known.count < 64, self.known.insert(item).inserted else { return }
            self.local.append(item)
            self.flushICE()
        }
    }

    @objc(peerConnection:didChangeConnectionState:)
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, self.peer === connection else { return }
            switch newState {
            case .connected:
                self.connected = true
                if self.state == .reconnecting { self.verifyReconnection(connection) }
                else { self.activateIfReady() }
            case .connecting, .disconnected:
                self.connected = false
                self.pairCheck = nil
                if newState == .disconnected || self.state == .connected { self.relayed = false }
                if self.state == .connected {
                    XauCallDevice.shared.suspend()
                    self.route?.suspend()
                    self.state = .reconnecting
                    self.setTimeout()
                }
            case .failed, .closed: self.finish(.failed)
            default: break
            }
        }
    }

    @objc(peerConnection:didChangeLocalCandidate:remoteCandidate:lastReceivedMs:changeReason:)
    nonisolated func peerConnection(_ connection: RTCPeerConnection, didChangeLocalCandidate local: RTCIceCandidate,
                                    remoteCandidate remote: RTCIceCandidate, lastReceivedMs: Int32, changeReason: String) {
        let allowed = [local, remote].allSatisfy {
            XauCallCandidate(sdpMid: nil, sdpMLineIndex: nil, candidate: $0.sdp).relay != nil
        }
        Task { @MainActor [weak self] in
            guard let self, self.peer === connection else { return }
            guard allowed else { self.finish(.failed); return }
            if self.state == .reconnecting {
                self.verifyReconnection(connection)
                return
            }
            self.relayed = true
            self.activateIfReady()
        }
    }
}
