import Combine
import Foundation
import UIKit

/// The current account can present one call. An incoming signal by itself
/// never starts WebRTC or asks for microphone access.
@MainActor
final class XauVoiceCalls: ObservableObject {
    @Published private(set) var current: XauVoiceCall?
    private weak var directory: XauConversations?
    private var owner: UUID?
    private var dismissed: [UUID: String] = [:]
    /// The system call screen. It never receives a contact's name or id.
    let system = XauCallKit.shared

    private func takeSystem() {
        system.handlers.answer = { [weak self] key in
            guard let call = self?.current, call.key == key, !call.outgoing else { return false }
            // Only what the engine really took is answered for the system.
            return call.confirm()
        }
        system.handlers.end = { [weak self] key in
            guard let call = self?.current, call.key == key else { return }
            call.hangUp()
        }
        system.handlers.mute = { [weak self] key, muted in
            guard let call = self?.current, call.key == key else { return false }
            return call.setMuted(muted)
        }
    }

    func activate(_ directory: XauConversations, owner: UUID) {
        if self.owner != owner || self.directory !== directory { suspend() }
        admit(owner)
        self.directory = directory
        self.owner = owner
        takeSystem()
        changed()
    }

    /// Explicit sign-out and transfer also stop established audio.
    func lock() {
        owner = nil
        directory = nil
        dismissed.removeAll()
        end()
    }

    /// The account and its conversations close. A call whose audio already
    /// flows keeps only that audio: nothing of the conversation stays open.
    func suspend() {
        owner = nil
        directory = nil
        dismissed.removeAll()
        if let current, current.outlivesLock {
            current.keep()
            return
        }
        end()
    }

    /// A call never shows or sounds under another account.
    func admit(_ owner: UUID) {
        if let current, current.owner != owner { end() }
    }

    /// The call that kept only its audio. The conversation at its position
    /// has to stay closed until it ends.
    var kept: (owner: UUID, position: Int)? {
        guard let current, current.audioOnly else { return nil }
        return (current.owner, current.position)
    }

    func present(_ call: XauVoiceCall) { current = call }

    private func end() {
        current?.stop()
        current = nil
        system.lock()
    }

    func outgoing(_ chat: PairedConversation, bookmark: ConversationBookmark) {
        guard current == nil, let owner, directory?.sessions.contains(where: { $0 === chat }) == true,
              bookmark === chat.bookmark, let view = chat.callView(for: owner, in: bookmark) else { return }
        if view.call?.phase == .incoming { changed(); return }
        let call = XauVoiceCall(owner: owner, chat: chat, center: self)
        present(call)
        if view.preferences?.calls?.forUser != true {
            call.report("As preferências desta conversa não permitem iniciar chamadas.")
        } else if view.call != nil || chat.busy {
            call.report("Aguarda que a operação anterior termine e tenta novamente.")
        } else if !chat.connected {
            call.report("Aguarda a ligação ao Tor para iniciar a chamada.")
        }
    }

    func changed() {
        // Covered by the system screen, a held conversation still says
        // when the other side gave up, so the ringing stops.
        let state = UIApplication.shared.applicationState
        if let current {
            if state != .background { current.checkAccess() }
            return
        }
        guard state == .active, let directory, let owner else { return }
        for chat in directory.sessions {
            guard let signal = chat.callView(for: owner, in: chat.bookmark)?.call,
                  signal.phase == .incoming, signal.valid(), dismissed[chat.subscriptionID] != signal.id else { continue }
            let call = XauVoiceCall(owner: owner, chat: chat, center: self, incoming: signal.id)
            present(call)
            if let key = call.key {
                Task { @MainActor in
                    guard current === call, call.key == key, chat.mute == .audible,
                          let invitation = call.view?.call, invitation.id == key.id,
                          invitation.phase == .incoming, invitation.valid() else { return }
                    await system.incoming(key, name: nil)
                }
            }
            break
        }
    }

    /// - Parameter local: the user of this iPhone ended it.
    fileprivate func close(_ call: XauVoiceCall, local: Bool = false, failed: Bool = false) {
        guard current === call else { return }
        if let id = call.remoteID { dismissed[call.chat.subscriptionID] = id }
        call.stop()
        current = nil
        finished(call, local: local, failed: failed)
        changed()
    }

    fileprivate func finished(_ call: XauVoiceCall, local: Bool, failed: Bool) {
        guard let key = call.key else { return }
        if local { Task { await system.hangUp(key) } } else { system.ended(key, failed: failed) }
    }
}

@MainActor
final class XauVoiceCall: ObservableObject, Identifiable {
    enum Stage: Equatable {
        case confirming, incoming, preparing, ringing, negotiating, connected, reconnecting
        case missingRelays, error(String)
    }

    let id = UUID()
    let chat: PairedConversation
    let owner: UUID
    let bookmark: ConversationBookmark
    let outgoing: Bool
    /// Where the conversation lives in the account, which outlives a lock.
    let position: Int
    @Published private(set) var stage: Stage
    @Published private(set) var muted = false
    @Published private(set) var speaker = false
    @Published private(set) var voice = XauCallVoice.original
    @Published private(set) var connectedAt: Date?
    private(set) var remoteID: String?
    private weak var center: XauVoiceCalls?
    private let permit = ProfilePermit()
    private var audio: XauCallAudio?
    private var task: Task<Void, Never>?
    private var pendingICE: [String] = []
    private var handled = 0
    private var stopped = false
    private var closing = false
    private var endRequested = false
    // The end is being written: the conversation stays open for it.
    private var ending = false
    private var remoteReady = false

    /// The call as the system screen knows it. Outgoing calls have none
    /// until the engine names them.
    var key: CallLedger.Key? { remoteID.map { CallLedger.Key(chat: chat.subscriptionID, id: $0) } }

    init(owner: UUID, chat: PairedConversation, center: XauVoiceCalls, incoming: String? = nil) {
        self.owner = owner
        self.chat = chat
        self.bookmark = chat.bookmark
        self.center = center
        self.remoteID = incoming
        position = chat.localNumber
        outgoing = incoming == nil
        stage = incoming == nil ? .confirming : .incoming
        chat.heldCallID = id
        // Whichever closes first, the conversation or the account, the call
        // learns of the lock before its conversation is gone.
        chat.callLocks = { [weak self] in self?.keep() }
    }

    var view: PairedSnapshot? { chat.callView(for: owner, in: bookmark) }

    /// The conversation closed under audio that already flowed. The call
    /// goes on without signalling and without anything to read.
    var audioOnly: Bool {
        XauCallPresence.audioOnly(kept: kept, keepsAudio: outlivesLock, readable: view != nil)
    }

    /// The lock closed the conversation and left this call its audio.
    private var kept = false
    fileprivate func keep() { if outlivesLock { kept = true } }

    fileprivate var outlivesLock: Bool {
        XauCallPresence.keepsAudio(connected: connectedAt != nil, stopped: stopped, system: shown)
    }

    /// The system call screen shows this call.
    private var shown: Bool {
        guard let key else { return false }
        return center?.system.ledger.holds(key) == true
    }

    func checkAccess() {
        guard let view else {
            // Losing the conversation is a failure of this iPhone, not the
            // other side hanging up. Flowing audio goes on without it.
            if !audioOnly { center?.close(self, failed: true) }
            return
        }
        if let remoteID, !stopped {
            guard let call = view.call, call.id == remoteID, call.outgoing == outgoing, call.valid() else {
                center?.close(self)
                return
            }
        }
    }

    /// - Returns: whether the call is being set up, now or already.
    @discardableResult
    func confirm() -> Bool {
        guard !stopped, view != nil else { return false }
        // Answered inside the app first: the system's own answer follows.
        if task != nil { return true }
        guard stage == .confirming || stage == .incoming || stage == .missingRelays else { return false }
        guard voice.allowed(plus: XauPlusAccess.current.isAuthorized(for: .realTimeVoiceMasking)) else {
            report("A máscara selecionada não está disponível. Escolhe outra antes de ligar.")
            return false
        }
        stage = .preparing
        if !outgoing, let key, let center { Task { await center.system.answer(key) } }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.task = nil }
            do { try await self.start() }
            catch {
                guard !Task.isCancelled, !self.stopped else { return }
                // The other side hung up: the conversation is still readable
                // and the engine no longer has the call. Losing access to
                // the conversation is a local failure, reported below.
                if error as? PairedFailure == .closed, let view = self.view, view.call?.id != self.remoteID {
                    self.center?.close(self)
                    return
                }
                if self.audio?.inputFailed == true {
                    self.report("A chamada terminou porque não foi possível iniciar o áudio escolhido. Verifica a saída e a máscara de voz.")
                    return
                }
                switch error as? XauCallError {
                case .permission:
                    self.report("Permite o acesso ao microfone nas Definições do iPhone.")
                case .configuration:
                    self.missingRelays()
                default:
                    self.report("Não foi possível manter a chamada por relay. Verifica a ligação e volta a ligar.")
                }
            }
        }
        return true
    }

    private func start() async throws {
        let relay = try await XauCallOptions.relays(for: owner)
        try ensureCurrent()
        guard !relay.isEmpty else { missingRelays(); return }
        let audio = makeAudio(relay)
        audio.setVoice(voice)
        self.audio = audio
        audio.onICE = { [weak self] value in
            guard let self, !self.stopped else { return }
            self.pendingICE.append(value)
        }
        if outgoing {
            guard view?.preferences?.calls?.forUser == true, chat.connected else { throw PairedFailure.refused }
            try await send(.invite(try audio.publicKey()))
            // The motor assigns the id during the write. A simultaneous
            // history refresh may publish it slightly later.
            for _ in 0..<20 {
                if let signal = view?.call, signal.outgoing {
                    remoteID = signal.id
                    if stopped || Task.isCancelled {
                        notifyEnd()
                        return
                    }
                    break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            guard remoteID != nil else { throw PairedFailure.uncertain }
            stage = .ringing
            if let key, let center { await center.system.outgoing(key, name: nil) }
        } else {
            guard view?.call?.phase == .incoming, view?.preferences?.calls?.forContact == true,
                  chat.connected else { throw PairedFailure.refused }
            stage = .negotiating
            guard let remoteID else { throw PairedFailure.closed }
            let peer = try await chat.remoteCall(remoteID, owner: owner, in: bookmark)
            try ensureCurrent()
            // Older Next invites explicitly request DTLS-SRTP alone.
            // Never omit a key when replying to an encrypted invitation.
            let localKey = try peer.publicKey.map { remote -> String in
                let local = try audio.publicKey()
                try audio.configureFrames(peerKey: remote)
                return local
            }
            let session = try await audio.offer()
            try ensureCurrent()
            try await send(.offer(session.rtcSession, session.rtcIceCandidates, localKey))
            try ensureCurrent()
            audio.sentSession()
        }
        try await run(audio)
    }

    func makeAudio(_ relays: [XauCallRelay]) -> XauCallAudio {
        let audio = XauCallAudio(relays: relays)
        audio.shown = { [weak self] in self?.shown ?? false }
        audio.systemReady = { [weak self] in
            guard let self, let key = self.key, let center = self.center, center.current === self else { return false }
            let ledger = center.system.ledger
            return ledger.current == key && !ledger.ringing
        }
        return audio
    }

    /// The call from the first description to its end.
    func run(_ audio: XauCallAudio) async throws {
        while !Task.isCancelled, !stopped {
            let unseen = XauCallPresence.unseen(connected: connectedAt != nil, system: shown,
                                                state: UIApplication.shared.applicationState)
            switch XauCallPresence.step(readable: view != nil, audioOnly: audioOnly, unseen: unseen) {
            case .signal:
                do { try await advance(audio) }
                // The conversation closed in the middle of a step. Whatever
                // the step was doing, its failure is the lock, not the call.
                catch where audioOnly {}
            case .listen:
                // No signal can arrive: the audio itself says when the
                // other side left.
                release()
                guard follow(audio) else { center?.close(self); return }
            case .end:
                // Nothing to read and nothing that lets the audio go on:
                // the system screen let go of the call, no screen shows it,
                // or the conversation was lost without a lock.
                notifyEnd()
                center?.close(self, failed: true)
                return
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
    }

    /// - Returns: whether the audio is still alive.
    private func follow(_ audio: XauCallAudio) -> Bool {
        switch audio.state {
        case .connected:
            established()
            if stage != .connected { stage = .connected }
        case .reconnecting:
            if stage != .reconnecting { stage = .reconnecting }
        case .ended, .failed: return false
        case .idle, .negotiating: break
        }
        return true
    }

    /// Audio flows. The system is told until it shows the call as connected:
    /// its own answer action can arrive after the audio does.
    func established() {
        if connectedAt == nil { connectedAt = Date() }
        if let key, !shown { center?.system.connected(key, outgoing: outgoing) }
    }

    /// The app keeps the call on screen so relays can be set and the call
    /// retried, but nothing is in progress: the system screen lets go of it.
    private func missingRelays() {
        stage = .missingRelays
        center?.finished(self, local: false, failed: true)
    }

    private func ensureCurrent() throws {
        try permit.check()
        guard !Task.isCancelled, !stopped, center?.current === self, let view else { throw PairedFailure.closed }
        if let remoteID {
            guard let signal = view.call, signal.id == remoteID, signal.outgoing == outgoing,
                  signal.valid() else { throw PairedFailure.closed }
        }
    }

    private func send(_ action: CallSignal.Action) async throws {
        try ensureCurrent()
        try await chat.signalCall(action, id: remoteID, owner: owner, in: bookmark, permit: permit)
    }

    private func advance(_ audio: XauCallAudio) async throws {
        try ensureCurrent()
        guard let signal = view?.call, signal.id == remoteID else { throw PairedFailure.closed }
        let install = !remoteReady && (outgoing ? signal.phase == .offerReceived : signal.phase == .answered)
        if install || (remoteReady && signal.extras > handled) {
            let peer = try await chat.remoteCall(signal.id, owner: owner, in: bookmark)
            try ensureCurrent()
            if install {
                guard let session = peer.session, let candidates = peer.candidates else { throw PairedFailure.invalid }
                let description = XauCallSession(rtcSession: session, rtcIceCandidates: candidates)
                stage = .negotiating
                if outgoing {
                    guard let key = peer.publicKey else { throw XauCallError.invalidSignal }
                    try audio.configureFrames(peerKey: key)
                    let response = try await audio.answer(description)
                    try await send(.answer(response.rtcSession, response.rtcIceCandidates))
                    try ensureCurrent()
                    audio.sentSession()
                } else {
                    try await audio.accept(description)
                }
                remoteReady = true
            }
            for extra in try peer.additions(after: handled) {
                try ensureCurrent()
                try await audio.addICE(extra)
                handled += 1
            }
        }
        if let extra = pendingICE.first, let latest = view?.call, latest.phase == .answered || latest.phase == .offered {
            try await send(.extra(extra))
            try ensureCurrent()
            pendingICE.removeFirst()
        }
        guard follow(audio) else { throw XauCallError.ended }
    }

    func chooseVoice(_ choice: XauCallVoice) {
        guard !closing, !stopped, view != nil, voice != choice,
              choice.allowed(plus: XauPlusAccess.current.isAuthorized(for: .realTimeVoiceMasking)),
              stage == .confirming || stage == .incoming || stage == .connected || stage == .missingRelays
        else { return }
        audio?.setVoice(choice)
        voice = choice
    }

    func confirmMasked() {
        guard stage == .incoming || stage == .confirming else { return }
        chooseVoice(.init(effect: .stealth, ambience: voice.ambience))
        guard voice.effect == .stealth else { return }
        confirm()
    }

    func toggleMute() {
        guard let audio else { return }
        _ = setMuted(!audio.muted)
    }

    @discardableResult
    func setMuted(_ value: Bool) -> Bool {
        guard stage == .connected, let audio, view != nil || audioOnly else { return false }
        audio.setMuted(value)
        muted = audio.muted
        return true
    }

    func toggleSpeaker() {
        guard stage == .connected, let audio, view != nil || audioOnly else { return }
        do {
            try audio.setSpeaker(!audio.speaker)
            speaker = audio.speaker
        } catch { report("Não foi possível mudar a saída de áudio.") }
    }

    func hangUp() {
        guard !closing else { return }
        closing = true
        notifyEnd()
        stop()
        center?.close(self, local: true)
    }

    fileprivate func report(_ message: String) {
        notifyEnd()
        stop()
        stage = .error(message)
        center?.finished(self, local: false, failed: true)
    }

    fileprivate func stop() {
        stopped = true
        release()
        permit.revoke()
        task?.cancel()
        audio?.onICE = nil
        audio?.end()
        audio = nil
        pendingICE.removeAll()
    }

    private func notifyEnd() {
        guard !endRequested, let remoteID, view?.call?.id == remoteID else { return }
        endRequested = true
        // With the app covered, letting go of the conversation closes it.
        // It waits until the end is written, or the other side never hears.
        finishSignal { [chat, owner, bookmark] in
            try? await chat.signalCall(.end, id: remoteID, owner: owner, in: bookmark, permit: ProfilePermit())
        }
    }

    /// The deadline is independent of the write. A cancelled write can
    /// take arbitrarily long to return, even after its permit is revoked.
    @discardableResult
    func finishSignal(timeout: UInt64 = 2_000_000_000, send: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        ending = true
        let write = Task { @MainActor [weak self] in
            await send()
            self?.finishRelease()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: timeout)
            guard ending else { return }
            finishRelease()
            write.cancel()
        }
        return write
    }

    private func finishRelease() {
        guard ending else { return }
        ending = false
        release()
    }

    /// The conversation closes like any other again, unless a newer call
    /// already uses it.
    private func release() {
        guard !ending, chat.heldCallID == id else { return }
        chat.heldCallID = nil
    }
}
