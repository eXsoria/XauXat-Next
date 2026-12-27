import Foundation
import Combine
import UIKit

// A manual check is serviced by the existing inbox worker. The poll that
// was already running on a revoked socket cannot complete the new check.
struct InvitationCheck {
    private(set) var inProgress = false

    mutating func begin(_ snapshot: PairedSnapshot?) -> Bool {
        guard !inProgress, snapshot?.awaitingPeer == true else { return false }
        inProgress = true
        return true
    }

    mutating func finishPoll(startedAfterRequest: Bool) -> Bool {
        guard startedAfterRequest else { return false }
        inProgress = false
        return true
    }
}

@MainActor
final class PairedConversation: NSObject, ObservableObject {
    enum Stage: Equatable {
        case permission, opening, ready, locked, uncertain, unavailable, missing

        func profileDestination(verifiedEmpty: Bool, identity: DirectIdentity?, accepts: Bool) -> ProfileDestination {
            switch self {
            case .permission: return verifiedEmpty ? .excluded : .unresolved
            case .ready:
                guard let identity else { return .unresolved }
                return accepts ? .contact(identity) : .excluded
            case .locked, .opening, .unavailable, .uncertain, .missing: return .unresolved
            }
        }
    }

    @Published private(set) var stage: Stage = .permission
    @Published private(set) var snapshot: PairedSnapshot?
    private var supportRequested = false

    func isSupport(for owner: UUID) -> Bool {
        guard supportRequested, owner == account, profileSource?.slotID == owner, stage == .ready,
              !isArchived, !isConversationLocked, let snapshot else { return false }
        return snapshot.contactRequest || snapshot.phase.hasHistory
    }
    // The public snapshot always omits protected rows, even while a single
    // foreground destination holds an unlock for this conversation.
    private var protection = ConversationProtection()
    private var lockScope: ConversationLock.Scope?
    var isConversationLocked: Bool { protection.locked }

    func expressions(for route: UUID) -> XauExpressionScope? {
        guard let scope = profileSource?.expressions, scope.owner == account,
              scope.owner == profileSource?.slotID, messages(for: route)?.phase == .active else { return nil }
        return scope
    }

    func groupContact(for owner: UUID) -> PairedEngine? {
        guard account == owner, profileSource?.slotID == owner, foreground, stage == .ready,
              !isConversationLocked, !isArchived, !busy, snapshot?.phase == .active,
              snapshot?.profilePrivate == false else { return nil }
        return engine
    }

    /// Keep a handle for revocation even after a contact goes silent.
    /// No history, name or address enters the notification coordinator.
    func notificationContact(for owner: UUID) -> (engine: PairedEngine, audible: Bool)? {
        guard account == owner, profileSource?.slotID == owner, foreground, stage == .ready,
              let engine, let snapshot, snapshot.phase.hasHistory || snapshot.contactDeleted else { return nil }
        let audible = snapshot.phase == .active && snapshot.confirmationPending == false &&
            !snapshot.contactDeleted && !isArchived && !isConversationLocked && mute == .audible
        return (engine, audible)
    }

    func groupChanged(on current: PairedEngine) async {
        guard current === engine, foreground else { return }
        requestFlush = true
        _ = try? await refresh(current)
    }
    private var content: PairedSnapshot? {
        guard !isArchived else { return nil }
        if protection.locked {
            guard let lockScope, lockScope.owner == profileSource?.slotID, foreground else { return nil }
        }
        return protection.content(snapshot)
    }

    func messages(for route: UUID) -> PairedSnapshot? {
        guard stage == .ready, foreground, protection.allows(route), content?.phase.hasHistory == true else { return nil }
        return content
    }

    func messages(in session: ConversationBookmark) -> PairedSnapshot? {
        guard session === bookmark, foreground, stage == .ready, content?.phase.hasHistory == true else { return nil }
        return content
    }
    @Published private(set) var unreadCount = 0
    @Published private(set) var mute = ConversationMute.unavailable
    @Published private(set) var changingMute = false
    private var themePermit = ProfilePermit()
    private(set) var bookmark = ConversationBookmark() {
        willSet {
            themePermit.revoke()
            themePermit = ProfilePermit()
            if liveWriting != nil { pauseLive() }
        }
    }

    func themeAccess(in session: ConversationBookmark) -> ConversationThemeStore.Access? {
        guard messages(in: session) != nil, let owner = account, owner == profileSource?.slotID,
              lockScope?.owner == owner, let identity = currentIdentity else { return nil }
        return .init(owner: owner, identity: identity, permit: themePermit)
    }

    func profileTheme(in session: ConversationBookmark) -> ConversationTheme? {
        guard let access = themeAccess(in: session) else { return nil }
        return profileSource?.theme(for: access.owner)
    }
    private var readMarker: ConversationReadMarker?
    @Published private var erasing: ConversationErasure.Pending?

    func toggleMute() {
        guard !changingMute, let scope = lockScope, scope.owner == account,
              scope.owner == profileSource?.slotID, foreground, stage == .ready,
              snapshot?.phase.hasHistory == true, !isArchived else { return }
        let generation = token
        changingMute = true
        Task { @MainActor [weak self] in
            guard let self, self.token == generation else { return }
            defer { if self.token == generation { self.changingMute = false } }
            guard self.snapshot?.phase.hasHistory == true, self.foreground, !self.isArchived else { return }
            let updated = await ConversationMuteStore.shared.change(self.mute, for: scope)
            guard self.token == generation, self.lockScope == scope,
                  self.snapshot?.phase.hasHistory == true else { return }
            self.mute = updated
            let failure = "Não foi possível atualizar o som desta conversa."
            if updated == .unavailable { self.notice = failure }
            else if self.notice == failure { self.notice = nil }
        }
    }

    var unreadTail: ConversationReadMarker.Tail? {
        guard stage == .ready, erasing == nil, let snapshot = content, snapshot.phase.hasHistory else { return nil }
        return readMarker?.tail(in: snapshot.rows)
    }

    func markVisible(_ tail: ConversationReadMarker.Tail, in session: ConversationBookmark) {
        guard erasing == nil, let snapshot = messages(in: session),
              readMarker?.mark(tail, in: snapshot.rows) == true else { return }
        unreadCount = readMarker?.unread(in: snapshot.rows) ?? 0
    }

    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var sendingIssue = false
    @Published private(set) var receivingIssue = false
    @Published private(set) var invitationCheck = InvitationCheck()
    @Published private(set) var notice: String?
    @Published private var input = ConversationInput()
    @Published private var context = ConversationContext()
    @Published private(set) var liveWriting: ConversationLive?
    private(set) var messageEdit: ConversationEdit? {
        get { context.edit }
        set { context.edit = newValue }
    }
    var replySession: UUID? { context.reply?.session }
    var savingReply: Bool { context.reply != nil && input.saving }
    var replyPreview: String? {
        guard let reply = context.reply, let snapshot = content else { return nil }
        return reply.valid(in: snapshot.rows) ? reply.expected : "A mensagem mudou. Escolhe novamente."
    }
    private var draftStore: ConversationDraft?
    private var unsavedDraft: (scope: ConversationLock.Scope, encrypted: Data?)?
    private var draftTask: Task<Void, Never>?
    private var edit: UUID?
    private static let draftError = "Não foi possível guardar o rascunho. Tenta novamente antes de sair."

    var draft: String {
        get { !isArchived && (!protection.locked || content != nil) ? input.text : "" }
        set {
            guard messageEdit == nil, !savingReply, liveWriting == nil,
                  stage == .permission || (stage == .ready && content?.phase == .active) else { return }
            input.text = newValue
            scheduleDraftSave()
        }
    }
    var hasRejectedDraft: Bool { content != nil && input.rejected != nil }

    func resolveRejectedDraft(keep: Bool) {
        guard stage == .ready, foreground, content?.phase == .active else { return }
        var resolved = input
        resolved.resolveRejection(keep: keep)
        guard checkpoint(resolved) else { return }
        input = resolved
        notice = nil
    }

    private func scheduleDraftSave() {
        guard draftStore != nil else { return }
        draftTask?.cancel()
        let revision = UUID()
        edit = revision
        draftTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
            guard let self, self.edit == revision, let store = self.draftStore else { return }
            do {
                try store.autosave(self.input) { [weak self] saved in
                    guard let self, self.edit == revision else { return }
                    if saved {
                        self.edit = nil
                        if self.notice == Self.draftError { self.notice = nil }
                    } else { self.notice = Self.draftError }
                }
            } catch { self.notice = Self.draftError }
        }
    }

    private func checkpoint(_ value: ConversationInput) -> Bool {
        draftTask?.cancel()
        draftTask = nil
        edit = UUID()
        do {
            guard let draftStore else { throw PairedFailure.unavailable }
            try draftStore.checkpoint(value)
            edit = nil
            return true
        } catch {
            notice = Self.draftError
            return false
        }
    }
    @Published var name = ""
    @Published var invitation = ""
    @Published private(set) var incognito: ContactIncognito?
    @Published private(set) var incognitoIssue = false
    @Published var ageConfirmed = false
    let access: PairedAccess?
    private var engine: PairedEngine?
    private var token = UUID()
    private var slot: LocalThreadSlot?
    let subscriptionID = UUID()
    private(set) var localNumber = 1

    private weak var profileSource: XauProfile?
    private var account: UUID?
    private var profileNeedsSync = true
    private var verifiedEmptySlot = false

    var unused: Bool { stage == .permission && verifiedEmptySlot }

    func bind(to id: UUID, position: Int, source: XauProfile? = nil, unused: Bool = false) {
        precondition(slot == nil)
        account = id
        profileSource = source
        localNumber = position + 1
        verifiedEmptySlot = unused
        slot = XauContactSlots.slot(profile: id, position: position)
    }

    func profileChanged(_ publication: ProfilePublication?) {
        guard let publication, publication.account == account else { return }
        // A visible invitation also needs a fresh photo/name disclosure,
        // even though it cannot receive a queued profile update yet.
        objectWillChange.send()
        guard let currentIdentity,
              publication.destinations.contains(currentIdentity), let snapshot else { return }
        guard snapshot.acceptsAccountProfile else {
            retireProfileUpdate(publication)
            return
        }
        profileNeedsSync = true
        requestFlush = true
    }

    private func retireProfileUpdate(_ publication: ProfilePublication) {
        guard let source = profileSource, let currentIdentity, publication.account == account,
              publication.destinations.contains(currentIdentity), let revision = publication.revision else { return }
        Task { [weak source] in await source?.discardProfile([currentIdentity], revision: revision) }
    }

    func profileRecipient(of profile: XauProfile) -> DirectIdentity? {
        guard case .contact(let identity) = profileDestination(of: profile) else { return nil }
        return identity
    }

    func profileDestination(of profile: XauProfile) -> ProfileDestination {
        guard foreground, let account, account == profile.slotID, profileSource === profile else {
            return .unresolved
        }
        let bound = currentIdentity == engine?.identity ? currentIdentity : nil
        return stage.profileDestination(verifiedEmpty: verifiedEmptySlot, identity: bound,
                                        accepts: snapshot?.acceptsAccountProfile == true)
    }

    func pairingProfile(named name: String) -> [String: String] {
        incognito?.fields ?? ProfilePublication.pairing(name: name, account: account, profile: profileSource?.publication)
    }

    func useIncognito(_ enabled: Bool) async {
        guard stage == .ready, !busy, foreground, let current = engine,
              let owner = account, profileSource?.slotID == owner, let displayName = profileSource?.name,
              snapshot?.contactRequest != true,
              snapshot == nil || snapshot?.phase == .inviting || snapshot?.phase == .consent else { return }
        busy = true
        let value = enabled ? ContactIncognito.generate(excluding: displayName, previous: incognito?.name) : nil
        defer { if current === engine { busy = false } }
        do {
            try await local.run { try ContactIncognitoStore(current.identity).write(value) }
            guard current === engine, profileSource?.slotID == owner else { return }
            incognito = value
            incognitoIssue = false
        } catch {
            if current === engine { incognitoIssue = true }
        }
    }

    func restore(required: Bool) async {
        guard stage == .permission, let slot, foreground, !waitsForCall else { return }
        let current = token
        verifiedEmptySlot = false
        if !required || access == nil {
            do {
                let occupied = try await slot.needsPairedRestore()
                guard current == token, foreground, !Task.isCancelled, stage == .permission else { return }
                verifiedEmptySlot = !occupied
                guard occupied else { return }
            } catch {
                if token == current { fail(.unavailable) }
                return
            }
        }
        guard access != nil, current == token, foreground, !Task.isCancelled, stage == .permission else { return }
        ageConfirmed = true
        await agree()
    }

    private var currentIdentity: DirectIdentity?
    private var aliasPermit: ContactAlias.Permit?
    private var verificationPermit: ContactAlias.Permit?
    private var preferencesPermit: ProfilePermit?
    private var callWrites: [UUID: ProfilePermit] = [:]
    private var forwardPermit: ForwardPermit?
    private var sharePermit: ProfilePermit?
    private var codeWrite: (route: UUID, permit: ProfilePermit)?
    private var archive = ConversationArchive()

    var isArchived: Bool {
        archive.hides(number: localNumber, identity: currentIdentity)
    }

    var archiveTarget: ConversationArchive.Entry? {
        guard stage == .ready, snapshot?.phase.hasHistory == true, let currentIdentity else { return nil }
        return ConversationArchive.Entry(number: localNumber, identity: currentIdentity)
    }

    func applyArchive(_ value: ConversationArchive) {
        guard archive != value else { return }
        if value.hides(number: localNumber, identity: currentIdentity) {
            aliasPermit?.revoke()
            verificationPermit?.revoke()
            preferencesPermit?.revoke()
            revokeCallWrites()
            forwardPermit?.revoke()
            sharePermit?.revoke()
            codeWrite?.permit.revoke()
        }
        objectWillChange.send()
        archive = value
        if isArchived { cancelTimedReads() }
        if isArchived, let route = protection.route { closeMessages(for: route) }
    }

    func lockRequest(opening route: UUID? = nil) -> ConversationLock.Request? {
        guard let scope = lockScope, scope.owner == profileSource?.slotID, !isArchived, !input.saving,
              stage == .ready, snapshot?.phase.hasHistory == true, foreground else { return nil }
        let action: ConversationLock.Action
        if let route {
            guard isConversationLocked, protection.route == nil else { return nil }
            action = .open(route)
        } else {
            action = isConversationLocked ? .remove : .setup
        }
        return .init(id: route ?? UUID(), scope: scope, session: token,
                     expected: protection.stamp, action: action)
    }

    func current(_ request: ConversationLock.Request) -> Bool {
        guard token == request.session, lockScope == request.scope, protection.stamp == request.expected,
              account == profileSource?.slotID, stage == .ready, snapshot?.phase.hasHistory == true, !isArchived,
              foreground, !Task.isCancelled else { return false }
        switch request.action {
        case .setup: return !isConversationLocked && XauProtectionAction.lock(creating: true).allowed(by: .current)
        case .open: return isConversationLocked && protection.route == nil
        case .remove: return isConversationLocked
        }
    }

    func applyLock(_ request: ConversationLock.Request, with credential: ConversationLock.Credential) async throws {
        guard current(request), let engine, let draftStore, !busy, erasing == nil, !input.saving else {
            throw ConversationLock.Issue.unavailable
        }
        if request.action == .setup, edit != nil, !checkpoint(input) { throw ConversationLock.Issue.unavailable }
        let next = try await ConversationLockStore.shared.apply(request, with: credential) { [weak self] in
            guard let self else { return false }
            return self.current(request) && !self.busy && self.erasing == nil && !self.input.saving
        }
        // A successful persistent change must be reflected even if its sheet
        // was dismissed during the write. A subsequent open reads it afresh.
        guard token == request.session, self.engine === engine else { throw ConversationLock.Issue.unavailable }
        switch request.action {
        case .setup:
            revokeCallWrites()
            protection = ConversationProtection(stamp: next)
            discardProtectedContent()
            snapshot = snapshot?.withoutMessages()
        case .remove:
            if let opened = protection.content(snapshot) {
                protection = ConversationProtection()
                snapshot = opened
            } else {
                reopenAfterProtectionChange()
            }
        case let .open(route):
            // Read only after approval. If an inbox update starts meanwhile
            // retry the local snapshot instead of replacing a newer one.
            let photo = snapshot?.photo
            for _ in 0..<3 {
                guard current(request) else { throw ConversationLock.Issue.unavailable }
                reading &+= 1
                let revision = reading
                let (full, restored) = try await local.run {
                    let history = try engine.snapshot(reusing: photo)
                    return (history, history.phase == .active ? (try? draftStore.restore()) : ConversationInput())
                }
                guard current(request), full.phase.hasHistory else { throw ConversationLock.Issue.unavailable }
                guard reading == revision else { continue }
                bookmark = ConversationBookmark()
                if full.phase == .active { restoreDraft(restored, from: draftStore) }
                else { input = ConversationInput(); notice = nil; unsavedDraft = nil }
                protection.open(route, snapshot: full)
                snapshot = full.withoutMessages()
                scheduleExpiry(full.nextExpiry, on: engine)
                unreadCount = readMarker?.unread(in: full.rows) ?? 0
                return
            }
            throw ConversationLock.Issue.unavailable
        }
    }

    // Popping the destination must not leave the conversation unlocked in
    // another tab, sheet, shortcut or future navigation to the same contact.
    func closeMessages(for route: UUID) {
        if liveWriting?.route == route { pauseLive() }
        if codeWrite?.route == route { codeWrite?.permit.revoke() }
        cancelTimedReads(for: route)
        preferencesPermit?.revoke()
        forwardPermit?.revoke()
        guard protection.route == route else { return }
        verificationPermit?.revoke()
        if busy && input.saving {
            // Hide this route immediately. The in-flight enqueue must still
            // be able to persist a definitive refusal in the same session.
            // While saving, no new route can be authorized.
            concealDestination()
        } else if busy || erasing != nil {
            // Reuse the normal interrupted-write recovery for an in-flight
            // operation. A new editor must not inherit its completion.
            reopenAfterProtectionChange()
        } else {
            discardProtectedContent()
        }
    }

    private func concealDestination() {
        cancelTimedReads()
        protection.close()
        bookmark = ConversationBookmark()
        context = ConversationContext()
        notice = nil
    }

    private func saveDraftOnClose() {
        guard input.cancelUndispatched() || edit != nil else { return }
        if !checkpoint(input), let scope = lockScope {
            unsavedDraft = (scope, try? draftStore?.protectedCopy(input))
        }
        edit = nil
    }

    private func restoreDraft(_ restored: ConversationInput?, from store: ConversationDraft) {
        let fallback = unsavedDraft
        unsavedDraft = nil
        if let fallback, fallback.scope == lockScope {
            if let bytes = fallback.encrypted, let draft = try? store.restoreProtectedCopy(bytes) {
                input = draft
                if checkpoint(input) {
                    notice = "Recuperámos o rascunho que não foi possível guardar ao sair."
                }
            } else {
                input = restored ?? ConversationInput()
                notice = "Não foi possível recuperar a última alteração ao rascunho."
            }
            return
        }
        input = restored ?? ConversationInput()
        notice = restored == nil ? "Não foi possível ler o rascunho. Se escreveres, vais substituí-lo." : nil
    }

    private func discardProtectedContent() {
        concealDestination()
        saveDraftOnClose()
        input = ConversationInput()
        notice = nil
    }

    private func reopenAfterProtectionChange() {
        lock()
        let generation = token
        Task { [weak self] in
            guard let self, self.token == generation, self.foreground,
                  self.account == self.profileSource?.slotID else { return }
            await self.reopen()
        }
    }

    private var inboxTask: Task<Void, Never>?
    private var inboxBackoff: Task<Void, Never>?
    private weak var inboxRequest: ProfilePermit?
    private var outboxTask: Task<Void, Never>?
    private var requestFlush = false
    private var reading: UInt64 = 0
    private var expiryTask: Task<Void, Never>?
    private var expiringAt: Date?
    private var timedReads: [UUID: (route: UUID, permit: ConversationTimed.ReadPermit)] = [:]
    private let local = PairedLane("local")
    private let inbox = PairedLane("inbox")
    private let outbox = PairedLane("outbox")
    private let files = PairedLane("files")
    let transfers = XauFileTransfers()

    init(access: PairedAccess? = PairedAccess.bundled()) {
        self.access = access
        super.init()
        for event in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(left), name: event, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(timeChanged),
                                               name: UIApplication.significantTimeChangeNotification, object: nil)
    }

    private var foreground: Bool {
        XauCallPresence.open(UIApplication.shared.applicationState,
                             protected: UIApplication.shared.isProtectedDataAvailable, call: holdsCall)
    }

    /// A call is using this conversation. Its engine and route stay while
    /// the app is only covered, so the call can be answered on the system
    /// screen. Background and a locked iPhone still close it.
    var heldCallID: UUID? {
        didSet { holdsCall = heldCallID != nil }
    }
    private(set) var holdsCall = false {
        didSet {
            guard holdsCall != oldValue else { return }
            EmbeddedTor.shared.holdForCall(subscriptionID, holdsCall)
            if !holdsCall, !foreground { lock() }
        }
    }

    /// A call kept only its audio when this position was closed. The engine
    /// would end that call on opening, so the position waits for its end.
    var waitsForCall = false

    /// Told right before a lock closes the conversation of a call, so the
    /// call never sees it closed without knowing why.
    var callLocks: (() -> Void)?

    @objc func left(_ event: Notification) {
        guard XauCallPresence.closes(on: event.name, call: holdsCall) else {
            // Nothing typed or revealed stays behind the system screen.
            pauseLive()
            cancelTimedReads()
            return
        }
        if holdsCall { callLocks?() }
        lock()
    }

    var canSend: Bool {
        guard liveWriting == nil, stage == .ready, let snapshot = content, snapshot.phase == .active,
              snapshot.inviteAccess.canMessage, !busy, erasing == nil else { return false }
        if let messageEdit { return messageEdit.canSubmit }
        return input.canSubmit && (context.reply?.valid(in: snapshot.rows) ?? true)
    }

    var canSelectMessage: Bool {
        canEraseMessage && snapshot?.phase == .active && snapshot?.inviteAccess.canMessage == true
    }

    var canReadTimed: Bool { erasing == nil }

    func selectCodeText(for route: UUID, in session: ConversationBookmark,
                        row: XauHistory.Message.RowID? = nil) -> XauDirectCodeText? {
        guard let account, bookmark === session, let current = messages(for: route) else { return nil }
        let selection = XauDirectCodeText(owner: account, ticket: route, destination: session)
        if let row {
            let value = current.rows.first { $0.rowID == row }
            guard let request = selection.opening(row, text: value?.codeText), acceptsCodeText(request) else {
                notice = "Não foi possível abrir o conteúdo protegido."
                return nil
            }
            return request
        }
        guard canSelectMessage, acceptsCodeText(selection) else {
            notice = "Não é possível enviar uma mensagem protegida neste momento."
            return nil
        }
        return selection
    }

    func acceptsCodeText(_ request: XauDirectCodeText) -> Bool {
        guard request.owner == account, profileSource?.slotID == request.owner,
              bookmark === request.destination, !isArchived,
              let current = messages(for: request.ticket) else { return false }
        if let row = request.source {
            return request.matches(row, text: current.rows.first { $0.rowID == row }?.codeText)
        }
        return current.phase == .active && !current.chatDeleted && current.confirmationPending == false &&
            liveWriting == nil && messageEdit == nil && replySession == nil && !input.saving && !hasRejectedDraft
    }

    func sendCodeText(_ envelope: XauCodeEnvelope, to request: XauDirectCodeText, permit: ProfilePermit) async throws {
        guard request.source == nil, !Task.isCancelled, canSelectMessage, acceptsCodeText(request) else {
            throw PairedFailure.closed
        }
        try permit.check()
        codeWrite = (request.ticket, permit)
        defer { if codeWrite?.permit === permit { codeWrite = nil } }
        // A separate local enqueue leaves the ordinary draft, checkpoints
        // and live input entirely untouched.
        let command = ["op": "enqueue", "text": try envelope.wireText()]
        guard await mutate(command, codePermit: permit) else { throw PairedFailure.refused }
    }

    var canAttach: Bool {
        guard access?.fileTransfersEnabled == true, canSelectMessage, let content,
              content.confirmationPending == false else { return false }
        guard let reply = context.reply else { return true }
        return reply.attachmentReference(in: content.rows) != nil
    }

    // Sharing a file has a separate, explicit caption. The open text draft
    // belongs to the composer and is never consumed by a file transfer.
    func upload(_ file: XauPickedAttachment, caption: String, for route: UUID,
                in session: ConversationBookmark, replyingTo selection: UUID?) async throws {
        guard !Task.isCancelled, bookmark === session, canAttach, let engine,
              let current = messages(for: route), current.phase == .active else { throw PairedFailure.closed }
        guard replySession == selection, file.kind != "voice" || current.preferences?.voice?.forUser != false
        else { throw PairedFailure.refused }
        let reply = context.reply?.attachmentReference(in: current.rows)
        guard selection == nil || (reply != nil && file.single == nil) else { throw PairedFailure.refused }
        guard connected else { throw PairedFailure.network }
        busy = true
        notice = nil
        defer { if self.engine === engine { busy = false } }
        do {
            try await transfers.run(engine: engine, lane: files, upload: true) { id in
                try engine.upload(file, caption: caption, transfer: id, reply: reply)
            }
        } catch {
            if self.engine === engine, (error as? PairedFailure) == .uncertain { fail(.uncertain) }
            throw error
        }
        // After the commit the file is in the outbox. Never invite the user
        // to send it twice just because a refresh or a dismissal raced it.
        guard self.engine === engine, foreground else { return }
        if let selection { context.cancel(selection) }
        requestFlush = true
        do { try await refresh(engine) }
        catch { if self.engine === engine { fail(.uncertain) } }
    }

    func codeFileOwner(for route: UUID, in session: ConversationBookmark) -> UUID? {
        guard let account, account == profileSource?.slotID, bookmark === session,
              messages(for: route)?.phase == .active else { return nil }
        return account
    }

    func codeFileInfo(_ id: XauHistory.Message.RowID, for route: UUID,
                      in session: ConversationBookmark) -> ConversationCodeFile? {
        guard codeFileOwner(for: route, in: session) != nil,
              let row = messages(for: route)?.rows.first(where: { $0.rowID == id }) else { return nil }
        return ConversationCodeFile(row)
    }

    func uploadCodeFile(_ envelope: XauCodeEnvelope, for route: UUID, in session: ConversationBookmark,
                        owner: UUID, permit: ProfilePermit) async throws {
        try permit.check()
        guard !Task.isCancelled, envelope.kind != .text, let engine, canAttach, replySession == nil,
              codeFileOwner(for: route, in: session) == owner else { throw PairedFailure.closed }
        guard envelope.kind != .audio || messages(for: route)?.preferences?.voice?.forUser != false
        else { throw PairedFailure.refused }
        guard connected else { throw PairedFailure.network }
        busy = true
        notice = nil
        defer { if self.engine === engine { busy = false } }
        do {
            try await transfers.run(engine: engine, lane: files, upload: true) { id in
                try engine.uploadCodeFile(envelope, transfer: id, permit: permit)
            }
        } catch {
            if self.engine === engine, (error as? PairedFailure) == .uncertain { fail(.uncertain) }
            throw error
        }
        guard self.engine === engine, foreground else { return }
        requestFlush = true
        do { try await refresh(engine) }
        catch { if self.engine === engine { fail(.uncertain) } }
    }

    func readCodeFile(_ source: ConversationCodeFile, for route: UUID, in session: ConversationBookmark,
                      owner: UUID, permit: ProfilePermit) async throws -> XauCodeEnvelope {
        try permit.check()
        guard !Task.isCancelled, !busy, erasing == nil, let engine, source.available,
              codeFileOwner(for: route, in: session) == owner,
              let file = codeFileInfo(source.id, for: route, in: session), source.matches(file) else {
            throw PairedFailure.closed
        }
        busy = true
        defer { if self.engine === engine { busy = false } }
        let value = try await transfers.run(engine: engine, lane: files, upload: false) { id in
            try engine.codeFile(file, transfer: id, permit: permit)
        }
        if self.engine === engine, foreground { try await refresh(engine) }
        try permit.check()
        guard !Task.isCancelled, self.engine === engine, codeFileOwner(for: route, in: session) == owner,
              let latest = codeFileInfo(source.id, for: route, in: session), source.matches(latest),
              !source.viewOnce || latest.file.prepared == true else { throw PairedFailure.closed }
        return value
    }

    // Called after the local code check, before the first image is rendered.
    // A lost confirmation must never reveal an image a second time.
    func consumeCodeFile(_ source: ConversationCodeFile, for route: UUID, in session: ConversationBookmark,
                         owner: UUID, permit: ProfilePermit) async throws {
        try permit.check()
        guard !Task.isCancelled, !busy, erasing == nil, let engine, source.viewOnce,
              codeFileOwner(for: route, in: session) == owner,
              let file = codeFileInfo(source.id, for: route, in: session), source.matches(file) else {
            throw PairedFailure.closed
        }
        let request = try file.consume()
        busy = true
        defer { if self.engine === engine { busy = false } }
        do {
            try await files.run {
                try permit.check()
                guard try engine.perform(request) == 0 else { throw PairedFailure.uncertain }
            }
        } catch {
            if self.engine === engine, foreground { _ = try? await refresh(engine) }
            throw error
        }
        if self.engine === engine, foreground { try await refresh(engine) }
        try permit.check()
        guard !Task.isCancelled, self.engine === engine, codeFileOwner(for: route, in: session) == owner,
              let latest = codeFileInfo(source.id, for: route, in: session), source.consumed(latest) else {
            throw PairedFailure.closed
        }
    }

    func fileInfo(_ id: XauHistory.Message.RowID, for route: UUID,
                  in session: ConversationBookmark) -> ConversationAttachment? {
        guard bookmark === session, let view = messages(for: route),
              let row = view.rows.first(where: { $0.rowID == id }),
              !row.markedDeleted, row.timed == nil, !XauHistory.Message.protectedContent(row.text)
        else { return nil }
        return row.attachment
    }

    func readDocument(_ id: XauHistory.Message.RowID, for route: UUID, in session: ConversationBookmark,
                      saving: Bool) async throws -> XauDocumentExport? {
        guard !Task.isCancelled, !busy, erasing == nil, let engine, messages(for: route)?.phase == .active,
              let file = fileInfo(id, for: route, in: session), file.available, file.largeDocument else {
            throw PairedFailure.refused
        }
        busy = true
        defer { if self.engine === engine { busy = false } }
        let result = try await transfers.run(engine: engine, lane: files, upload: false) { transfer in
            try engine.document(file, id: id, transfer: transfer, saving: saving)
        }
        guard !Task.isCancelled, self.engine === engine, erasing == nil, messages(for: route)?.phase == .active,
              fileInfo(id, for: route, in: session) == file else { throw PairedFailure.closed }
        return result
    }

    func readFile(_ id: XauHistory.Message.RowID, for route: UUID,
                  in session: ConversationBookmark) async throws -> Data {
        guard !Task.isCancelled, !busy, erasing == nil, let engine,
              let file = fileInfo(id, for: route, in: session), file.available, !file.largeDocument
        else { throw PairedFailure.refused }
        busy = true
        defer { if self.engine === engine { busy = false } }
        let result = try await transfers.run(engine: engine, lane: files, upload: false) { transfer in
            try engine.attachment(file, id: id, transfer: transfer)
        }
        guard !Task.isCancelled, self.engine === engine,
              fileInfo(id, for: route, in: session) == file else { throw PairedFailure.closed }
        return result
    }

    func prepareSingle(_ id: XauHistory.Message.RowID, for route: UUID, in session: ConversationBookmark,
                       mode: XauSingleMode) async throws {
        guard !Task.isCancelled, !busy, erasing == nil, let engine,
              let file = fileInfo(id, for: route, in: session), file.single == mode else { throw PairedFailure.refused }
        let command = try file.singleRequest(id, opening: false)
        if file.prepared == true { return }
        busy = true
        defer { if self.engine === engine { busy = false } }
        let result = try await transfers.run(engine: engine, lane: files, upload: false) { transfer in
            var request = command
            request["transfer"] = transfer.uuidString
            return try engine.perform(request)
        }
        guard result == 0, engine === self.engine, foreground else { throw PairedFailure.closed }
        try await refresh(engine)
    }

    func consumeSingle(_ id: XauHistory.Message.RowID, for route: UUID, in session: ConversationBookmark,
                       mode: XauSingleMode) async throws -> Data {
        guard !Task.isCancelled, !busy, erasing == nil, let engine,
              let file = fileInfo(id, for: route, in: session), file.single == mode else { throw PairedFailure.refused }
        busy = true
        defer { if self.engine === engine { busy = false } }
        do {
            let result = try await files.run { try engine.attachment(file, id: id, single: true) }
            if self.engine === engine, foreground { _ = try? await refresh(engine) }
            guard !Task.isCancelled, self.engine === engine,
                  let latest = fileInfo(id, for: route, in: session), !latest.cancelled,
                  latest.single == mode, latest.allow_save == file.allow_save else { throw PairedFailure.closed }
            return result
        } catch {
            if self.engine === engine, foreground { _ = try? await refresh(engine) }
            throw error
        }
    }

    var canSendTimed: Bool {
        messageEdit == nil && replySession == nil && canSend &&
        content?.timedMessages?.enabled == true && !XauHistory.Message.protectedContent(input.text)
    }

    func selectTimed(for route: UUID) -> ConversationTimed.Selection? {
        guard canSendTimed, messages(for: route)?.phase == .active else { return nil }
        return .init(route: route, bookmark: bookmark, text: input.text)
    }

    var canEraseMessage: Bool {
        erasing == nil && selectionAvailable
    }

    private var selectionAvailable: Bool {
        stage == .ready && content?.phase.hasHistory == true && !busy && !input.saving &&
        !hasRejectedDraft && messageEdit == nil && liveWriting == nil
    }

    func beginReply(_ id: XauHistory.Message.RowID) -> Bool {
        guard foreground, canSelectMessage, let snapshot = content,
              let row = snapshot.rows.first(where: { $0.rowID == id }) else { return false }
        return context.select(row)
    }

    func exportText(_ selection: ConversationExport, in session: ConversationBookmark) -> String? {
        guard erasing == nil, let snapshot = messages(in: session) else { return nil }
        return selection.text(in: snapshot.rows)
    }

    func forwardCandidate(owner: UUID) -> PairedSnapshot? {
        guard account == owner, lockScope?.owner == owner, profileSource?.slotID == owner,
              !isConversationLocked, !isArchived, let view = messages(in: bookmark),
              view.phase == .active, view.inviteAccess.canMessage, !view.chatDeleted, view.confirmationPending == false else { return nil }
        return view
    }

    func shareCandidate(owner: UUID) -> PairedSnapshot? {
        guard let view = forwardCandidate(owner: owner), !view.profilePrivate else { return nil }
        return view
    }

    func canImport(_ share: XauSharePreview, owner: UUID, session: ConversationBookmark) -> Bool {
        connected && foreground && bookmark === session && shareCandidate(owner: owner) != nil &&
        canSelectMessage && replySession == nil && (share.file == nil || canAttach)
    }

    /// External shares have their own preview and confirmation. Reserve the
    /// same local/XFTP lanes as the composer, keeping the open draft intact.
    func sendShare(_ share: XauSharePreview, owner: UUID, session: ConversationBookmark,
                   inbox: XauShareInbox) async throws {
        guard !Task.isCancelled, canImport(share, owner: owner, session: session),
              let engine else { throw XauShareCommit.pending }
        let permit = ProfilePermit()
        sharePermit = permit
        busy = true
        defer {
            if self.engine === engine, sharePermit === permit { sharePermit = nil; busy = false }
        }
        do {
            try await withTaskCancellationHandler(operation: {
                if let file = share.file {
                    try await transfers.run(engine: engine, lane: files, upload: true) { id in
                        try share.send(using: inbox, permit: permit) {
                            try engine.upload(file, caption: share.item.message, transfer: id, reply: nil)
                        }
                    }
                } else {
                    try await local.run {
                        try share.send(using: inbox, permit: permit) {
                            guard try engine.perform(["op": "enqueue", "text": share.item.message]) == 0
                            else { throw PairedFailure.uncertain }
                        }
                    }
                }
            }, onCancel: { permit.revoke() })
        } catch {
            if self.engine === engine, (error as? XauShareCommit) == .uncertain { fail(.uncertain) }
            throw error
        }
        // A refresh failure cannot undo an enqueue that already succeeded.
        guard self.engine === engine, foreground else { return }
        requestFlush = true
        do { try await refresh(engine) }
        catch { if self.engine === engine { fail(.uncertain) } }
    }

    enum ForwardResult { case done, needsDownload, failed }

    // Both chats own this permit. Closing either can also interrupt a file
    // operation already running on the other chat's transfer lane.
    final class ForwardPermit: @unchecked Sendable {
        private let lock = NSLock()
        private var revoked = false
        private var transfer: (PairedEngine, UUID)?

        func revoke() {
            lock.lock()
            revoked = true
            let active = transfer
            transfer = nil
            lock.unlock()
            if let (engine, id) = active {
                DispatchQueue.global(qos: .userInitiated).async { _ = try? engine.cancelTransfer(id) }
            }
        }

        func check(reserving attempt: (PairedEngine, UUID)? = nil) throws {
            lock.lock()
            defer { lock.unlock() }
            guard !revoked else { throw CancellationError() }
            transfer = attempt
        }
    }

    func reserveGroupForward(owner: UUID, session: ConversationBookmark,
                             permit: ForwardPermit) throws -> PairedEngine {
        guard canSelectMessage, bookmark === session, forwardPermit == nil,
              forwardCandidate(owner: owner) != nil, let engine else { throw PairedFailure.refused }
        forwardPermit = permit
        busy = true
        return engine
    }

    func releaseGroupForward(_ permit: ForwardPermit) {
        guard forwardPermit === permit else { return }
        forwardPermit = nil
        busy = false
    }

    // Resolve both live sessions again after any explicit download. Neither
    // the source's draft nor the destination's composer participates.
    func forward(_ selection: ConversationExport, in session: ConversationBookmark,
                 to destination: PairedConversation, session target: ConversationBookmark,
                 downloadFirst: Bool = false) async -> ForwardResult {
        guard !Task.isCancelled, let owner = account, bookmark === session,
              let view = forwardCandidate(owner: owner) else { return .failed }
        guard destination.bookmark === target, destination.profileSource === profileSource,
              destination.forwardCandidate(owner: owner) != nil,
              canSelectMessage, destination.canSelectMessage,
              let origin = engine, let recipient = destination.engine,
              let item = selection.resolveForward(in: view.rows), !downloadFirst || item.canDownload else {
            notice = "A mensagem ou o destino mudou. Escolhe novamente."
            return .failed
        }
        if item.file != nil {
            guard access?.fileTransfersEnabled == true, destination.access?.fileTransfersEnabled == true,
                  destination.connected, !downloadFirst || connected else {
                notice = "Liga-te ao serviço de ficheiros para reencaminhar o anexo."
                return .failed
            }
        }
        let permit = ForwardPermit()
        forwardPermit = permit
        destination.forwardPermit = permit
        busy = true
        destination.busy = true
        defer {
            if engine === origin, forwardPermit === permit {
                forwardPermit = nil
                busy = false
            }
            if destination.engine === recipient, destination.forwardPermit === permit {
                destination.forwardPermit = nil
                destination.busy = false
            }
        }
        var downloading = downloadFirst
        do {
            try await withTaskCancellationHandler(operation: {
                if let file = item.file {
                    if downloadFirst {
                        try await transfers.run(engine: origin, lane: files, upload: false) { id in
                            try permit.check(reserving: (origin, id))
                            if file.largeDocument {
                                _ = try origin.document(file, id: item.id, transfer: id, saving: false)
                            } else {
                                var bytes = try origin.attachment(file, id: item.id, transfer: id)
                                bytes.resetBytes(in: 0..<bytes.count)
                            }
                        }
                        downloading = false
                    }
                    try permit.check()
                    guard engine === origin, bookmark === session, destination.engine === recipient,
                          destination.bookmark === target, destination.profileSource === profileSource,
                          destination.forwardCandidate(owner: owner) != nil,
                          let current = forwardCandidate(owner: owner),
                          selection.resolveForward(in: current.rows) != nil else { throw PairedFailure.closed }
                    guard destination.connected else { throw PairedFailure.network }
                    try await destination.transfers.run(engine: recipient, lane: destination.files, upload: true) { id in
                        try permit.check(reserving: (recipient, id))
                        try recipient.forwardAttachment(item, from: origin, transfer: id)
                    }
                } else {
                    try await destination.local.run {
                        try permit.check()
                        try recipient.forward(item.command, from: origin)
                    }
                }
            }, onCancel: { permit.revoke() })
        } catch is CancellationError {
            return .failed
        } catch is PairedEngine.MissingForwardFile {
            guard !Task.isCancelled, engine === origin, bookmark === session, foreground else { return .failed }
            if item.canDownload && !downloadFirst { return .needsDownload }
            notice = "A cópia do anexo já não está disponível neste dispositivo."
            return .failed
        } catch {
            if downloading {
                if engine === origin, bookmark === session, foreground {
                    if (error as? PairedFailure) == .uncertain { fail(.uncertain) }
                    else { notice = "Não foi possível descarregar este anexo. O anexo não foi reencaminhado." }
                }
                return .failed
            }
            let issue: String
            switch error as? PairedFailure {
            case .invalid: issue = "Verifica o tamanho da mensagem e se ainda está disponível."
            case .full: issue = "A fila está cheia. Tenta novamente mais tarde."
            case .network where item.file != nil: issue = "Não foi possível transferir o anexo. Verifica a ligação."
            case .closed, .refused, .unavailable: issue = "Não foi possível guardar a mensagem no destino."
            default:
                if destination.engine === recipient { destination.fail(.uncertain) }
                issue = "Verifica a conversa de destino antes de voltar a reencaminhar."
            }
            if engine === origin, bookmark === session { notice = issue }
            return .failed
        }
        // Zero confirms a local commit. The worker will send over Tor after
        // reconnection. Never repeat the operation after a superseded read.
        if destination.engine === recipient, destination.foreground {
            destination.requestFlush = true
            do { try await destination.refresh(recipient) }
            catch { if destination.engine === recipient { destination.fail(.uncertain) } }
        }
        if engine === origin, bookmark === session, foreground {
            notice = "Mensagem guardada para envio."
        }
        return .done
    }

    func react(_ change: ConversationReactions.Change, in session: ConversationBookmark) async {
        guard canSelectMessage, let snapshot = messages(in: session),
              let command = change.command(in: snapshot.rows) else { return }
        await mutate(command)
    }

    /// A rename is local, even for an active contact. Keep this operation
    /// off the profile publisher and do not wake the outbox or change drafts.
    func setContactAlias(_ change: ContactAlias.Change) async -> ContactAlias.Issue? {
        guard let engine, let scope = lockScope, scope.owner == profileSource?.slotID, account == scope.owner,
              !Task.isCancelled, let view = messages(in: change.bookmark) else { return .closed }
        guard !busy, erasing == nil, !input.saving, messageEdit?.saving != true else { return .unavailable }
        guard let command = change.command(in: view, session: bookmark) else { return .changed }

        let permit = ContactAlias.Permit()
        aliasPermit = permit
        busy = true
        defer {
            if self.engine === engine, aliasPermit === permit {
                aliasPermit = nil
                busy = false
            }
        }
        var outcome: ContactAlias.Issue?
        do {
            try await withTaskCancellationHandler(operation: {
                try await local.run {
                    try permit.check()
                    _ = try engine.perform(command)
                }
            }, onCancel: { permit.revoke() })
        } catch is CancellationError {
            return .closed
        } catch {
            guard self.engine === engine else { return .closed }
            switch error as? PairedFailure {
            case .invalid: outcome = .changed
            case .full, .refused, .unavailable: return .unavailable
            default:
                fail(.uncertain)
                return .closed
            }
        }
        // Even a stale expected alias must reload the actual name before
        // the next edit. Never publish a speculative value into the list.
        guard self.engine === engine, foreground else { return .closed }
        do { try await refresh(engine) }
        catch {
            if self.engine === engine { fail(.uncertain) }
            return .closed
        }
        guard self.engine === engine, messages(in: change.bookmark) != nil else { return .closed }
        return outcome
    }

    func verificationView(in session: ConversationBookmark) -> PairedSnapshot? {
        guard let scope = lockScope, scope.owner == profileSource?.slotID, account == scope.owner,
              !isArchived, let view = messages(in: session), view.phase == .active else { return nil }
        return view
    }

    /// x.info carries the profile as well. A pending profile change must
    /// finish on its own path before preferences can use the published bytes.
    func preferenceProfile(in session: ConversationBookmark) -> [String: String]? {
        guard let view = verificationView(in: session), view.preferences?.editable == true,
              view.readyForProfileUpdate, !view.nameConfirmationRequired, !incognitoIssue, incognito == nil,
              let account, let source = profileSource, let name = source.name,
              let identity = currentIdentity, engine?.identity == identity,
              let published = source.publication, ProfileName.same(published.name, name),
              !published.destinations.contains(identity), !published.awaitingPreviousName.contains(identity)
        else { return nil }
        return published.command(for: account)
    }

    func savePreferences(_ edit: ContactPreferences.Edit, approved: [String: String],
                         in session: ConversationBookmark) async throws {
        guard !Task.isCancelled, canSelectMessage, let engine, let current = preferenceProfile(in: session),
              ProfilePublication.authorized(current, approved: approved) else { throw PairedFailure.closed }
        let request = try edit.command(current: verificationView(in: session)?.preferences, profile: current)
        try await applyPreference(request, on: engine, publish: true)
    }

    func saveRetention(_ choice: ContactRetention.Choice, approved: ContactRetention,
                       in session: ConversationBookmark) async throws {
        guard !Task.isCancelled, canEraseMessage, !isArchived, let engine,
              let scope = lockScope, scope.owner == profileSource?.slotID, account == scope.owner,
              let view = messages(in: session), !view.chatDeleted, !view.contactDeleted
        else { throw PairedFailure.closed }
        let request = try approved.command(choice, current: view.localRetention)
        try await applyPreference(request, on: engine, publish: false)
    }

    func saveReceipts(_ value: ContactReceipts.Choice, approved: ContactReceipts,
                      in session: ConversationBookmark) async throws {
        guard !Task.isCancelled, !busy, let engine, let view = verificationView(in: session),
              !view.contactDeleted else { throw PairedFailure.closed }
        let request = try approved.request(value, current: view.deliveryReceipts)
        try await applyPreference(request, on: engine, publish: false)
    }

    func updateConnection(_ action: ContactRoute.Action, approved: ContactRoute,
                          in session: ConversationBookmark) async throws {
        guard !busy, !Task.isCancelled, let engine, let current = verificationView(in: session),
              !current.contactDeleted, !current.chatDeleted else { throw PairedFailure.closed }
        guard action == .abort || connected else { throw PairedFailure.network }
        // The engine compares and consumes the selection of the queue that
        // was displayed. Never fetch a fresh authorization on the user's behalf.
        // Recovery must run between polls. The engine refuses concurrent
        // replacement of a receiver that is committing an incoming packet.
        let lane: PairedLane
        switch action {
        case .start: lane = outbox
        case .abort: lane = local
        case .recover: lane = inbox
        }
        try await applyPreference(approved.command(action), on: engine, publish: true, lane: lane)
        if action == .recover, self.engine === engine, verificationView(in: session) != nil {
            // Ask the normal receiver for one immediate iteration. A second
            // concurrent poll could compete with a message already in flight.
            inboxRequest = ProfilePermit()
            inboxBackoff?.cancel()
        }
    }

    private func applyPreference(_ request: [String: String], on engine: PairedEngine,
                                 publish: Bool, lane: PairedLane? = nil) async throws {
        let permit = ProfilePermit()
        preferencesPermit = permit
        busy = true
        defer {
            if self.engine === engine, preferencesPermit === permit { preferencesPermit = nil; busy = false }
        }
        do {
            try await withTaskCancellationHandler(operation: {
                try await (lane ?? local).run {
                    try permit.check()
                    guard try engine.perform(request) == 0 else { throw PairedFailure.uncertain }
                }
            }, onCancel: { permit.revoke() })
        } catch {
            if self.engine === engine, (error as? PairedFailure) == .uncertain { fail(.uncertain) }
            throw error
        }
        guard self.engine === engine, foreground else { return }
        if publish { requestFlush = true }
        do { try await refresh(engine) }
        catch { if self.engine === engine { fail(.uncertain) } }
    }

    private func revokeCallWrites() {
        for permit in callWrites.values { permit.revoke() }
        callWrites.removeAll()
    }

    func callView(for owner: UUID, in session: ConversationBookmark) -> PairedSnapshot? {
        guard account == owner, !isArchived, !isConversationLocked, let view = verificationView(in: session),
              view.inviteAccess.canCall, !view.contactDeleted, view.confirmationPending == false else { return nil }
        return view
    }

    func remoteCall(_ id: String, owner: UUID, in session: ConversationBookmark) async throws -> CallSignal.Remote {
        guard let engine, !Task.isCancelled, let signal = callView(for: owner, in: session)?.call,
              signal.id == id, signal.valid() else { throw PairedFailure.closed }
        let remote = try await local.run { try engine.remoteCall(id) }
        guard self.engine === engine, !Task.isCancelled, let current = callView(for: owner, in: session)?.call,
              current.id == id, current.valid() else { throw PairedFailure.closed }
        return remote
    }

    func signalCall(_ action: CallSignal.Action, id: String?, owner: UUID,
                    in session: ConversationBookmark, permit: ProfilePermit) async throws {
        guard let engine, !Task.isCancelled, let current = callView(for: owner, in: session) else {
            throw PairedFailure.closed
        }
        if case .invite = action {
            guard current.preferences?.calls?.forUser == true, connected else { throw PairedFailure.refused }
        }
        let request = try action.command(id: id, current: current.call)
        let token = UUID()
        let write = ProfilePermit()
        callWrites[token] = write
        defer { callWrites.removeValue(forKey: token) }
        do {
            try await withTaskCancellationHandler(operation: {
                try await local.run {
                    try engine.writeCall(request, permit: permit, operation: write)
                }
            }, onCancel: { write.revoke() })
        } catch {
            if self.engine === engine, (error as? PairedFailure) == .uncertain { fail(.uncertain) }
            throw error
        }
        guard self.engine === engine, foreground else { throw PairedFailure.closed }
        requestFlush = true
        // A concurrent inbox read may supersede this one. The observer
        // consumes the newest snapshot instead of resending the command.
        do { try await refresh(engine) }
        catch {
            if self.engine === engine { fail(.uncertain) }
            throw error
        }
    }

    func readConnection(in session: ConversationBookmark) async throws -> ContactRoute {
        guard !Task.isCancelled, let engine, verificationView(in: session) != nil
        else { throw PairedFailure.closed }
        let info = try await local.run { try engine.connectionInfo() }
        guard !Task.isCancelled, self.engine === engine, verificationView(in: session) != nil
        else { throw PairedFailure.closed }
        return info
    }

    func readVerification(in session: ConversationBookmark) async throws -> ContactVerification {
        guard !Task.isCancelled, let engine, verificationView(in: session) != nil else {
            throw ContactVerification.Issue.closed
        }
        let value = try await local.run { try engine.verificationCode() }
        guard !Task.isCancelled, self.engine === engine, verificationView(in: session) != nil else {
            throw ContactVerification.Issue.closed
        }
        return value
    }

    func updateVerification(_ code: ContactVerification, action: ContactVerification.Action,
                            in session: ConversationBookmark) async throws {
        guard !Task.isCancelled, let engine else { throw ContactVerification.Issue.closed }
        let command = try code.request(action, snapshot: verificationView(in: session))
        guard !busy, erasing == nil, !input.saving, messageEdit?.saving != true else {
            throw ContactVerification.Issue.unavailable
        }
        let permit = ContactAlias.Permit()
        verificationPermit = permit
        busy = true
        defer {
            if self.engine === engine, verificationPermit === permit {
                verificationPermit = nil
                busy = false
            }
        }
        do {
            try await withTaskCancellationHandler(operation: {
                try await local.run {
                    try permit.check()
                    guard try engine.perform(command) == 0 else { throw PairedFailure.uncertain }
                }
            }, onCancel: { permit.revoke() })
        } catch is CancellationError {
            throw ContactVerification.Issue.closed
        } catch {
            guard self.engine === engine else { throw ContactVerification.Issue.closed }
            switch error as? PairedFailure {
            case .refused: throw ContactVerification.Issue.mismatch
            case .invalid, .full, .unavailable: throw ContactVerification.Issue.unavailable
            default:
                fail(.uncertain)
                throw ContactVerification.Issue.closed
            }
        }
        // Never set the badge speculatively, including if the sheet closes
        // after committing but before we can read the new checkpoint.
        guard self.engine === engine, foreground else { throw ContactVerification.Issue.closed }
        do {
            try await ContactVerification.afterCommit(action, reload: {
                try await self.refresh(engine)
            }, current: {
                self.engine === engine ? self.verificationView(in: session) : nil
            })
        } catch let issue as ContactVerification.Issue {
            throw issue
        } catch {
            if self.engine === engine { fail(.uncertain) }
            throw ContactVerification.Issue.closed
        }
    }

    func clearRequest(in session: ConversationBookmark,
                      purpose: ConversationClear.Purpose = .history) -> ConversationClear? {
        guard let scope = lockScope, scope.owner == profileSource?.slotID, account == scope.owner,
              !busy, erasing == nil, !input.saving, messageEdit?.saving != true,
              purpose == .contact || canEraseMessage,
              let snapshot = messages(in: session) else { return nil }
        return ConversationClear(scope: scope, session: token, bookmark: ObjectIdentifier(session),
                                 protection: protection, snapshot: snapshot, purpose: purpose)
    }

    /// Validate the identical view twice. An inbox refresh that changes the
    /// selected history while the PIN is entered must never extend consent.
    func clearHistory(_ request: ConversationClear, pin: String) async throws -> String? {
        guard let profile = profileSource, !Task.isCancelled,
              request.command(matching: clearRequest(in: bookmark, purpose: request.purpose)) != nil else {
            return ConversationClear.changed
        }
        try await profile.verifyDeletionPIN(pin, owner: request.scope.owner)
        return await commitDeletion(request, profile: profile)
    }

    func listRequest(contacts: Bool, clearing: Bool = false) -> ConversationClear? {
        guard !isConversationLocked, let snapshot, snapshot.phase.hasHistory,
              contacts ? snapshot.phase == .active : !snapshot.chatDeleted else { return nil }
        if clearing { return clearRequest(in: bookmark, purpose: .history) }
        return clearRequest(in: bookmark, purpose: contacts || snapshot.phase == .blocked ? .contact : .chat)
    }

    static func deleteSelection(_ deletion: ConversationDeletion, pin: String, profile: XauProfile,
                                completed: (UUID) -> Void = { _ in },
                                visible: (UUID) -> PairedConversation?) async throws -> String? {
        func target(_ id: UUID) -> PairedConversation? {
            guard profile.slotID == deletion.owner, let chat = visible(id), chat.subscriptionID == id,
                  chat.profileSource === profile, !chat.isConversationLocked else { return nil }
            return chat
        }
        return try await deletion.run(current: { id in
            target(id)?.listRequest(contacts: deletion.contacts, clearing: deletion.clearing)
        }, verify: {
            try await profile.verifyDeletionPIN(pin, owner: deletion.owner)
        }, completed: completed, apply: { id, request in
            guard let chat = target(id) else { return ConversationDeletion.changed }
            if let error = await chat.commitDeletion(request, profile: profile) { return error }
            // After a confirmed removal the engine can already be closed and
            // the slot rotated. The next item still needs its own live checks.
            if request.purpose == .contact && chat.unused { return nil }
            guard chat.foreground, chat.stage == .ready else {
                return "Não foi possível confirmar a última eliminação. Verifica a lista antes de continuar."
            }
            return nil
        })
    }

    private func commitDeletion(_ request: ConversationClear, profile: XauProfile) async -> String? {
        guard profileSource === profile, !Task.isCancelled,
              let command = request.command(matching: clearRequest(in: bookmark, purpose: request.purpose)),
              let current = engine else { return ConversationClear.changed }
        if request.purpose == .contact {
            return await deleteContact(command, on: current)
        }
        defer { if engine === current { resumeBlockedQueueIfReady() } }
        let committed = await mutate(command)
        guard engine === current, stage == .ready, foreground else { return nil }
        guard committed else {
            // A failed compare consumes the old token. Only a new snapshot
            // and a new user action may start another request.
            let reason = notice ?? ConversationClear.changed
            do { try await refresh(current) }
            catch { if engine === current { fail(.uncertain) } }
            return reason
        }
        return nil
    }

    func erase(_ selection: ConversationErasure, in session: ConversationBookmark) async {
        guard session === bookmark, foreground, canEraseMessage, !Task.isCancelled else { return }
        // A concurrent inbox refresh can supersede the refresh in mutate.
        // Keep stale actions disabled until a snapshot omits the row.
        erasing = .local(selection.target)
        // A Tor route can arrive while the read marker or deletion owns
        // this session. There need not be a second route notification.
        defer { if session === bookmark { resumeBlockedQueueIfReady() } }
        if let checkpoint = readMarker?.prepareToErase(selection.target, in: content?.rows ?? []) {
            let prepared = await checkpoint.persist()
            guard session === bookmark, erasing == .local(selection.target) else { return }
            guard let prepared else {
                erasing = nil
                notice = "Não foi possível guardar a posição de leitura. A mensagem foi mantida."
                return
            }
            readMarker = prepared
        }
        guard foreground, selectionAvailable, !Task.isCancelled else {
            erasing = nil
            return
        }
        guard let command = selection.command(in: content?.rows ?? []) else {
            erasing = nil
            notice = "A mensagem mudou ou já não está disponível."
            return
        }
        let committed = await mutate(command)
        if !committed, session === bookmark { erasing = nil }
    }

    func retract(_ selection: ConversationErasure, fullDelete: Bool, in session: ConversationBookmark) async {
        guard session === bookmark, foreground, canSelectMessage, !Task.isCancelled else { return }
        guard fullDelete == (content?.preferences?.fullDelete?.forUser == true),
              let command = selection.retract(in: content?.rows ?? [], fullDelete: fullDelete) else {
            notice = "Confirma novamente a mensagem e a permissão de eliminação."
            return
        }
        erasing = .mark(selection.target)
        let committed = await mutate(command)
        if !committed, session === bookmark { erasing = nil }
    }

    func reveal(_ id: XauHistory.Message.RowID, in session: ConversationBookmark) async -> String? {
        guard let engine else { return nil }
        func available() -> Bool {
            self.engine === engine && session === bookmark && foreground && stage == .ready &&
            !Task.isCancelled && erasing == nil && content?.phase.hasHistory == true &&
            content?.rows.contains(where: { $0.rowID == id && $0.markedDeleted }) == true
        }
        guard available() else { return nil }
        do {
            let text = try await local.run { try engine.reveal(id) }
            return available() ? text : nil
        } catch {
            if available() { notice = "Não foi possível revelar esta mensagem." }
            return nil
        }
    }

    func cancelReply(session: UUID) {
        guard !input.saving else { return }
        context.cancel(session)
    }

    private func cancelTimedReads(for route: UUID? = nil) {
        for pending in timedReads.values where route == nil || pending.route == route {
            pending.permit.cancel()
        }
    }

    /// Only a visible timeline row owns a permit. The data returned here
    /// must never become part of a shared snapshot, selection or draft.
    func openTimed(_ id: XauHistory.Message.RowID, for route: UUID, in session: ConversationBookmark,
                   permit: ConversationTimed.ReadPermit) async -> ConversationTimed.Opened? {
        guard let engine else { return nil }
        func current() -> ConversationTimed? {
            guard self.engine === engine, session === bookmark, !Task.isCancelled,
                  erasing == nil, !permit.isCancelled,
                  let row = messages(for: route)?.rows.first(where: { $0.rowID == id }),
                  !row.markedDeleted, let timer = row.timed, timer.available(at: Date()) else { return nil }
            return timer
        }
        guard let timer = current() else { return nil }
        let key = UUID()
        timedReads[key] = (route, permit)
        defer { timedReads[key] = nil }
        do {
            let opened = try await withTaskCancellationHandler(operation: {
                try await local.run { try engine.openTimed(id, timer: timer, permit: permit) }
            }, onCancel: { permit.cancel() })
            // Opening an unread row changes only the redacted snapshot.
            // Even a cancelled view may have already committed the read.
            if timer.expiresAt == nil, self.engine === engine, foreground {
                try await refresh(engine)
            }
            guard let latest = current(), latest.ttl == timer.ttl,
                  latest.expiresAt == nil || latest.expiresAt == opened.expiresAt,
                  opened.expiresAt > Date() else { return nil }
            return opened
        } catch is CancellationError {
            return nil
        } catch {
            guard self.engine === engine, foreground else { return nil }
            switch error as? PairedFailure {
            case .invalid, .refused:
                // A short timer can expire between reading the row and
                // opening it. Refresh even if the contact is blocked.
                await refreshTimers(engine)
            default:
                fail(.uncertain)
            }
            return nil
        }
    }

    func beginEditing(_ id: XauHistory.Message.RowID) -> Bool {
        guard id.outgoing, foreground, canSelectMessage, let snapshot = content,
              let row = snapshot.rows.first(where: { $0.rowID == id }),
              let editing = ConversationEdit(row) else { return false }
        messageEdit = editing
        return true
    }

    func updateEdit(_ text: String, session: UUID) {
        guard foreground, stage == .ready, content != nil, messageEdit?.session == session,
              messageEdit?.saving == false else { return }
        messageEdit?.text = text
    }

    func cancelEdit(session: UUID) {
        guard messageEdit?.session == session, messageEdit?.saving == false else { return }
        messageEdit = nil
    }

    func saveEdit(session: UUID) {
        guard foreground, canSend, let snapshot = content, messageEdit?.session == session else { return }
        guard let command = messageEdit?.submit(in: snapshot.rows) else {
            notice = "Verifica o tamanho da mensagem e se ainda pode ser editada."
            return
        }
        let generation = token
        Task { @MainActor in
            guard token == generation, messageEdit?.session == session else { return }
            let saved = await mutate(command)
            guard token == generation, messageEdit?.session == session else { return }
            if saved { messageEdit = nil } else { messageEdit?.failed() }
        }
    }

    var waitingForTor: Bool {
        !connected && (snapshot?.phase.runsWorkers != false || snapshot?.revocationPending == true)
    }

    var validName: Bool {
        Self.validName(name)
    }

    nonisolated static func validName(_ value: String) -> Bool {
        ProfileName.valid(value)
    }

    private func stopWorkers() {
        codeWrite?.permit.revoke()
        codeWrite = nil
        sharePermit?.revoke()
        sharePermit = nil
        reading &+= 1
        inboxTask?.cancel()
        inboxBackoff?.cancel()
        inboxBackoff = nil
        inboxRequest = nil
        invitationCheck = InvitationCheck()
        outboxTask?.cancel()
        inboxTask = nil
        outboxTask = nil
        requestFlush = false
        revokeDeletedOnConnect = false
    }

    func lock() {
        pauseLive()
        transfers.reset()
        cancelTimedReads()
        expiryTask?.cancel()
        expiryTask = nil
        expiringAt = nil
        let stay = stage == .permission || stage == .uncertain
        token = UUID()
        aliasPermit?.revoke()
        aliasPermit = nil
        verificationPermit?.revoke()
        verificationPermit = nil
        preferencesPermit?.revoke()
        preferencesPermit = nil
        revokeCallWrites()
        forwardPermit?.revoke()
        forwardPermit = nil
        stopWorkers()
        attemptedRevocation = false
        profileNeedsSync = true
        verifiedEmptySlot = false
        if let engine = engine {
            engine.close()
            self.engine = nil
            EmbeddedTor.shared.unsubscribe(subscriptionID)
        }
        connected = false
        busy = false
        erasing = nil
        sendingIssue = false
        receivingIssue = false
        context = ConversationContext()
        saveDraftOnClose()
        draftStore = nil
        protection = ConversationProtection()
        lockScope = nil
        changingMute = false
        mute = .unavailable
        snapshot = nil
        supportRequested = false
        bookmark = ConversationBookmark()
        readMarker = nil
        unreadCount = 0
        input = ConversationInput()
        invitation = ""
        ageConfirmed = false
        name = ""
        incognito = nil
        incognitoIssue = false
        notice = nil
        currentIdentity = nil
        if !stay { stage = .locked }
    }

    private func fail(_ failure: Stage) {
        lock()
        stage = failure
    }

    func closeSheet() {
        lock()
        stage = .permission
    }

    func agree() async {
        guard stage == .permission, ageConfirmed, access != nil else { return }
        await open()
    }

    func reopen(replacingMissing: Bool = false) async {
        guard [.missing, .locked, .unavailable, .uncertain].contains(stage) else { return }
        if replacingMissing && (stage != .missing || currentIdentity == nil) { return }
        await open(replacing: replacingMissing ? currentIdentity : nil)
    }

    private var attemptedRevocation = false

    private func resumeBlockedQueueIfReady() {
        guard let engine, foreground, stage == .ready,
              ContactBlock.resumeRemoval(snapshot, connected: connected,
                                         occupied: busy || erasing != nil, attempted: attemptedRevocation) else { return }
        Task { @MainActor [weak self, weak engine] in
            guard let self, let engine, self.engine === engine, self.connected,
                  !self.attemptedRevocation else { return }
            await self.retryBlockedQueue()
        }
    }

    var blockRequest: ContactBlock? {
        guard stage == .ready, !busy, erasing == nil, !input.saving,
              messageEdit?.saving != true, currentIdentity != nil, engine != nil,
              ContactBlock.permits(.block, content) else { return nil }
        return ContactBlock(id: token)
    }

    func blockContact(_ request: ContactBlock) async {
        guard blockRequest?.id == request.id, foreground, !Task.isCancelled, let engine else { return }
        busy = true
        notice = nil
        stopWorkers()
        // Interrupt only this contact's live sockets before committing.
        EmbeddedTor.shared.unsubscribe(subscriptionID)
        connected = engine.route(nil)
        sendingIssue = false
        receivingIssue = false
        defer {
            if self.engine === engine {
                busy = false
                if foreground {
                    if waitingForTor { subscribeToTor() }
                    if snapshot?.phase == .active { startWorkers(engine) }
                }
            }
        }
        do {
            let result = try await runBlock(request, .block, on: engine)
            if result == .stale && self.engine === engine { fail(.uncertain) }
            if result == .refused { notice = "Não foi possível bloquear o contacto." }
        } catch {
            if self.engine === engine { fail(.uncertain) }
        }
    }

    func retryBlockedQueue() async {
        guard foreground, !busy, erasing == nil, stage == .ready, !Task.isCancelled, let engine,
              ContactBlock.permits(.revoke, snapshot) else { return }
        guard connected else {
            attemptedRevocation = false
            startTor()
            return
        }
        busy = true
        attemptedRevocation = true
        defer { if self.engine === engine { busy = false } }
        do {
            _ = try await runBlock(ContactBlock(id: token), .revoke, on: engine)
        } catch {
            if self.engine === engine { fail(.uncertain) }
        }
    }

    private func runBlock(_ request: ContactBlock, _ operation: ContactBlock.Operation,
                          on current: PairedEngine) async throws -> ContactBlock.Outcome {
        try await request.run(operation, current: {
            self.engine === current && token == request.id && foreground && !Task.isCancelled
        }, read: {
            try await refresh(current)
        }, perform: {
            let lane = operation == .block ? local : outbox
            let code = try await lane.run { try current.perform(["op": operation.rawValue]) }
            guard code == 0 else { throw PairedFailure.uncertain }
        })
    }

    private var revokeDeletedOnConnect = false

    // The local commit is authoritative. Interrupt only this conversation's
    // workers. A racing delivery changes the selection and must win intact.
    private func deleteContact(_ command: [String: String], on current: PairedEngine) async -> String? {
        guard engine === current, foreground, !Task.isCancelled, !busy else { return ConversationClear.changed }
        busy = true
        let online = connected
        stopWorkers()
        EmbeddedTor.shared.unsubscribe(subscriptionID)
        connected = current.route(nil)
        sendingIssue = false
        receivingIssue = false
        notice = nil
        defer {
            if engine === current {
                busy = false
                if foreground {
                    if waitingForTor { subscribeToTor() }
                    if snapshot?.phase == .active { startWorkers(current) }
                }
            }
        }
        do {
            do {
                let result = try await local.run { try current.perform(command) }
                guard result == 0 else { throw PairedFailure.uncertain }
            } catch PairedFailure.invalid {
                guard engine === current, foreground else { return nil }
                try await refresh(current)
                return ConversationClear.changed
            } catch PairedFailure.refused {
                guard engine === current, foreground else { return nil }
                try await refresh(current)
                return "Não foi possível apagar o contacto. Volta a verificar a conversa."
            }
            guard engine === current, foreground else { return nil }
            guard let removed = try await refresh(current), removed.contactDeleted,
                  let pending = removed.revocationPending else { throw PairedFailure.uncertain }
            if pending {
                // At most one best-effort attempt following this explicit
                // action. Later attempts, including after relaunch, require a tap.
                revokeDeletedOnConnect = online
            } else {
                // Removing the original destination can dismiss and cancel
                // its PIN sheet. Finish local rotation independently of it.
                _ = try await Task { @MainActor in
                    try await self.releaseInvitation(current, localOnly: false)
                }.value
            }
        } catch {
            if engine === current { fail(.uncertain) }
        }
        return nil
    }

    private func finishLocalDeletion(_ current: PairedEngine) async throws {
        guard engine === current, let identity = currentIdentity, let scope = lockScope,
              account == scope.owner, snapshot?.contactDeleted == true else { throw PairedFailure.uncertain }
        draftTask?.cancel()
        draftTask = nil
        edit = nil
        unsavedDraft = nil
        input = ConversationInput()
        context = ConversationContext()
        bookmark = ConversationBookmark()
        readMarker = nil
        unreadCount = 0
        mute = .unavailable
        protection = ConversationProtection()
        profileNeedsSync = false
        requestFlush = false
        let draft = draftStore
        draftStore = nil
        // All removals are idempotent and scoped to the retired
        // identity. On error, reopen the terminal record before retrying.
        try await local.run {
            try ContactIncognitoStore(identity).write(nil)
            SupportReceipt(identity).remove()
            let store = try draft ?? ConversationDraft(identity: identity)
            try store.discardForDeletedContact()
        }
        try await ConversationReadMarker.discardForDeletedContact(identity)
        try await ConversationThemeStore.shared.discard(owner: scope.owner, identity: identity)
        guard await ConversationMuteStore.shared.remove(scope) else { throw PairedFailure.unavailable }
        try await ConversationLockStore.shared.discardForDeletedContact(scope)
    }

    func cancellation(_ choice: InvitationCancellation.Choice) -> InvitationCancellation? {
        guard stage == .ready, !busy, currentIdentity != nil, engine != nil else { return nil }
        let request = InvitationCancellation(id: token, choice: choice)
        return request.accepts(snapshot) ? request : nil
    }

    func cancelInvitation(_ request: InvitationCancellation) async -> Bool {
        guard cancellation(request.choice)?.id == request.id, let engine, foreground,
              !Task.isCancelled else { return false }
        busy = true
        notice = nil
        sendingIssue = false
        receivingIssue = false
        stopWorkers()
        if request.choice == .cancel {
            // Interrupt only this handle. A competing acceptance can still
            // win in Rust, so both reads below use the same live engine.
            connected = engine.route(nil)
        }
        defer {
            if self.engine === engine {
                busy = false
                if foreground {
                    if waitingForTor { subscribeToTor() }
                    if snapshot?.phase.runsWorkers != false { startWorkers(engine) }
                }
            }
        }
        do {
            let result = try await request.run(current: {
                self.engine === engine && token == request.id && foreground && !Task.isCancelled
            }, online: {
                if !connected { subscribeToTor() }
                return connected
            }, read: {
                try await refresh(engine)
            }, perform: { operation in
                let lane = operation == .revoke ? outbox : local
                let code = try await lane.run { try engine.perform(["op": operation.rawValue]) }
                guard code == 0 else { throw PairedFailure.uncertain }
            })
            guard self.engine === engine, foreground else { return false }
            switch result {
            case .release:
                return try await releaseInvitation(engine, localOnly: request.choice == .forget)
            case .refused:
                notice = "Não foi possível cancelar o convite. Tenta novamente."
            case .stale, .pending:
                break
            }
        } catch {
            if self.engine === engine { fail(.uncertain) }
        }
        return false
    }

    private func releaseInvitation(_ current: PairedEngine, localOnly: Bool) async throws -> Bool {
        guard engine === current, foreground, !Task.isCancelled, let slot, let identity = currentIdentity,
              snapshot?.phase == .invalidated, let pending = snapshot?.revocationPending,
              !pending || (localOnly && snapshot?.contactDeleted != true) else { return false }
        try await local.run {
            try ContactIncognitoStore(identity).write(nil)
            SupportReceipt(identity).remove()
        }
        guard engine === current, foreground else { return false }
        // The slot also checks that this identity is still first in Keychain.
        _ = try await slot.abandonInvitation(identity)
        guard engine === current, foreground else { return false }
        lock()
        // The freshly rotated address has no contact yet. Only a later
        // explicit request to add a contact opens its engine and Tor route.
        verifiedEmptySlot = true
        stage = .permission
        return true
    }

    private func open(replacing previous: DirectIdentity? = nil) async {
        guard let slot, let access = access, foreground, !waitsForCall, !Task.isCancelled else { return }
        stage = .opening
        let generation = UUID()
        token = generation
        do {
            let identity: DirectIdentity
            if let previous = previous {
                identity = try await slot.startAnother(afterConfirmationFor: previous)
            } else {
                identity = try await slot.resolve()
            }
            guard token == generation, foreground else { return }
            currentIdentity = identity
            guard let account else { throw PairedFailure.invalid }
            let scope = ConversationLock.Scope(owner: account, identity: identity)
            let stamp = try await ConversationLockStore.shared.stamp(for: scope)
            let sound = await ConversationMuteStore.shared.read(scope)
            guard token == generation, foreground else { return }
            lockScope = scope
            mute = sound
            if unsavedDraft?.scope != scope { unsavedDraft = nil }
            protection = ConversationProtection(stamp: stamp)
            let missing = try await slot.missingDirectory(for: identity)
            guard token == generation, foreground else { return }
            guard !missing else { stage = .missing; return }
            let opened = try await local.run { try PairedEngine(identity: identity, owner: account, access: access) }
            guard token == generation, foreground else { opened.close(); return }
            engine = opened
            if opened.existing { try await refresh(opened) }
            guard engine === opened, foreground else { return }
            if opened.existing, SupportContact.address != nil {
                let match = try await local.run { SupportReceipt(identity).matches() }
                guard engine === opened, foreground else { return }
                supportRequested = match
            }
            if snapshot?.phase == .invalidated, snapshot?.revocationPending == false {
                // DEL was acknowledged before a lock or termination. Finish
                // the interrupted local rotation without sending another DEL.
                _ = try await releaseInvitation(opened, localOnly: false)
                return
            }
            if snapshot?.contactDeleted == true {
                stage = .ready
                if waitingForTor { subscribeToTor() }
                return
            }
            if snapshot == nil || snapshot?.phase == .inviting ||
                (snapshot?.phase == .consent && snapshot?.contactRequest != true) {
                let choice = try await local.run { try ContactIncognitoStore(identity).load() }
                guard engine === opened, foreground else { return }
                incognito = choice
            } else if snapshot?.profilePrivate == true {
                let choice = try? await local.run { try ContactIncognitoStore(identity).load() }
                guard engine === opened, foreground else { return }
                incognito = choice
            }
            let restore = snapshot?.phase == .active && !isConversationLocked
            let (store, restored) = try await local.run { () -> (ConversationDraft, ConversationInput?) in
                let store = try ConversationDraft(identity: identity)
                return (store, restore ? (try? store.restore()) : nil)
            }
            guard engine === opened, foreground else { return }
            draftStore = store
            if restore { restoreDraft(restored, from: store) }
            stage = .ready
            if waitingForTor { subscribeToTor() }
            if snapshot?.phase.runsWorkers != false { startWorkers(opened) }
        } catch {
            if token == generation { fail(.unavailable) }
        }
    }

    func startTor() {
        guard engine != nil, stage == .ready, foreground else { return }
        guard !connected else { return }
        EmbeddedTor.shared.retry(subscriptionID)
    }

    func checkInvitation() {
        guard foreground, stage == .ready, connected, !busy, engine != nil,
              invitationCheck.begin(snapshot) else { return }
        // Replaying the verified route closes this handle's old sockets.
        // Keep the durable queue, identity and both workers. Never join again.
        EmbeddedTor.shared.retry(subscriptionID)
        inboxBackoff?.cancel()
    }

    // Keep the existing receiver and Tor session. Neither a push nor a tap
    // should open a new connection, reset a socket or overlap another poll.
    func wakeInbox(for owner: UUID, permit: ProfilePermit, matching identities: Set<DirectIdentity>? = nil) {
        guard connected, inboxTask != nil, let target = notificationContact(for: owner), target.audible,
              (try? permit.check()) != nil, identities?.contains(target.engine.identity) ?? true else { return }
        inboxRequest = permit
        inboxBackoff?.cancel()
    }

    private func subscribeToTor() {
        guard let engine else { return }
        EmbeddedTor.shared.subscribe(subscriptionID) { [weak self, weak engine] route in
            guard let self = self, let engine = engine, self.engine === engine else { return }
            self.connected = engine.route(self.foreground ? route : nil)
            if !self.connected { self.sharePermit?.revoke() }
            if self.connected && self.snapshot?.phase == .blocked {
                self.resumeBlockedQueueIfReady()
            } else if self.connected && self.snapshot?.contactDeleted == true {
                if self.revokeDeletedOnConnect, let request = self.cancellation(.retry) {
                    self.revokeDeletedOnConnect = false
                    Task { @MainActor [weak self] in _ = await self?.cancelInvitation(request) }
                }
            } else if self.connected { self.requestFlush = true }
        }
    }

    func invite(expiresAt: Int64? = nil, requiringCode: Bool = false,
                permissions: XauInvitePermissions = .both) async {
        guard snapshot == nil, connected else { return }
        guard (!requiringCode && permissions == .both) || XauPlusAccess.current.isAuthorized(for: .advancedContactInvites) else {
            notice = "O código e as permissões do convite requerem XauXat Plus."
            return
        }
        let signed = permissions != .both || expiresAt != nil
        var command = ["op": requiringCode ? "invite_code" : (signed ? "invite_signed" : "invite")]
        if permissions != .both { command["invite_access"] = permissions.rawValue }
        if let expiresAt {
            guard Double(expiresAt) > Date().timeIntervalSince1970 else {
                notice = "Escolhe uma data no futuro."
                return
            }
            command["expires_at"] = String(expiresAt)
        }
        await mutate(command)
    }

    func outboundInvitation() -> XauInviteGuard.Outbound? {
        guard let owner = account, profileSource?.slotID == owner, foreground, stage == .ready,
              !isArchived, !isConversationLocked, let snapshot, snapshot.phase == .inviting,
              let material = snapshot.protectedLink ?? snapshot.signedLink else { return nil }
        return .init(owner: owner, position: localNumber, material: material,
                     expiresAt: snapshot.inviteExpiresAt.map { Int64($0.timeIntervalSince1970) },
                     access: snapshot.inviteAccess, requiresCode: snapshot.protectedLink != nil)
    }

    func join(approved: [String: String]? = nil, expiresAt: Int64? = nil,
              permissions: XauInvitePermissions = .both) async {
        guard snapshot == nil, connected, validName, !busy, !incognitoIssue else { return }
        let link = invitation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty, link.utf8.count <= 16_384 else {
            notice = "Confirma o link de convite."
            return
        }
        var command = pairingProfile(named: name)
        guard ProfilePublication.authorized(command, approved: approved) else { return }
        let operation = PersonalAddress.operation(for: link)
        guard operation != "request_contact" || approved != nil else { return }
        if permissions != .both {
            guard operation == "join" else { return }
            command["invite_access"] = permissions.rawValue
        }
        command["op"] = operation
        command["link"] = link
        if let expiresAt {
            guard Double(expiresAt) > Date().timeIntervalSince1970 else {
                notice = "O convite expirou."
                return
            }
            command["expires_at"] = String(expiresAt)
        }
        await mutate(command)
    }

    func acceptAddress(_ approval: AddressApproval, name: String, approved: [String: String],
                       session: ConversationBookmark) async -> Bool {
        guard session === bookmark, account == approval.owner, profileSource?.slotID == approval.owner,
              snapshot == nil, !busy, connected, !isArchived, !isConversationLocked,
              !incognitoIssue, ProfileName.valid(name), (try? approval.permit.check()) != nil else { return false }
        var command = pairingProfile(named: name)
        guard ProfilePublication.authorized(command, approved: approved) else { return false }
        command["op"] = "address_accept"
        command["id"] = approval.request
        return await mutate(command, address: approval)
    }

    func confirm(approved: [String: String]? = nil) async {
        guard snapshot?.phase == .consent, snapshot?.contactRequest == false,
              connected, validName, !busy, !incognitoIssue else { return }
        if let end = snapshot?.inviteExpiresAt, end <= Date() {
            notice = "O convite expirou."
            if let engine { await refreshTimers(engine) }
            return
        }
        var command = pairingProfile(named: name)
        guard ProfilePublication.authorized(command, approved: approved) else { return }
        command["op"] = "confirm"
        await mutate(command)
    }

    func acceptAddressReply(_ reply: PairedSnapshot, for owner: UUID, session: ConversationBookmark) async {
        guard session === bookmark, owner == account, profileSource?.slotID == owner, connected, !busy,
              let current = snapshot, current.phase == .consent, current.contactRequest,
              reply.phase == .consent, reply.contactRequest, reply.profilePrivate == current.profilePrivate,
              reply.details == current.details,
              reply.name.utf8.elementsEqual(current.name.utf8) else { return }
        // The engine reuses the originally approved identity, including
        // incognito. Neither the latest profile nor its image may replace it.
        await mutate(["op": "confirm_contact"])
    }

    func liveOffer(for route: UUID) -> ConversationLive.Offer? {
        guard canSelectMessage, context.reply == nil, let current = messages(for: route),
              current.phase == .active, current.inviteAccess.canMessage,
              current.confirmationPending == false else { return nil }
        return ConversationLive.Offer(route: route, bookmark: bookmark, draft: input.text, rows: current.rows)
    }

    func beginLive(_ selection: ConversationLive.Offer) -> Bool {
        guard let current = liveOffer(for: selection.route), selection.matches(current) else { return false }
        notice = nil
        liveWriting = ConversationLive(selection)
        return true
    }

    func typeLive(_ text: String, session: UUID) {
        guard let writing = liveWriting, writing.session == session, !writing.finalising,
              writing.bookmark === bookmark, messages(for: writing.route)?.phase == .active else { return }
        liveWriting?.text = text
    }

    func pauseLive(for route: UUID? = nil) {
        guard let writing = liveWriting, route == nil || writing.route == route else { return }
        let submitted = writing.permit.revoke()
        if writing.sourceDraft?.isEmpty == false && input.saving {
            if submitted { _ = input.takeSubmission() }
            else { saveDraftOnClose() }
        }
        liveWriting = nil
    }

    func dispatchLive(_ action: ConversationLive.Action, session: UUID, fullDelete: Bool = false) async {
        guard !Task.isCancelled, !busy, erasing == nil, var writing = liveWriting,
              writing.session == session, writing.bookmark === bookmark, !writing.finalising,
              let current = messages(for: writing.route), current.phase == .active else { return }
        let command: [String: String]
        do {
            if action == .cancel && fullDelete != (current.preferences?.fullDelete?.forUser == true) {
                notice = "A permissão de eliminação mudou. Volta a confirmar o cancelamento."
                return
            }
            guard let next = try writing.command(action, rows: current.rows, fullDelete: fullDelete) else {
                if action == .cancel { pauseLive() }
                else { liveWriting = writing }
                return
            }
            command = next
        } catch {
            liveWriting?.stopped = true
            notice = "A transmissão parou. Confirma o texto ou volta a abrir a conversa."
            return
        }
        let generation = token
        // Consume an ordinary draft only at the first durable handoff. A
        // resumed live message has no right to modify a newer local draft.
        var restoring: String?
        if let source = writing.sourceDraft, !source.isEmpty {
            guard input.text.utf8.elementsEqual(source.utf8), let submitted = input.submit() else { return }
            guard checkpoint(input) else {
                input.complete(rejecting: submitted)
                liveWriting?.stopped = true
                return
            }
            restoring = submitted
        }
        writing.finalising = action != .update
        liveWriting = writing
        let saved = await mutate(command, livePermit: writing.permit)
        guard generation == token else { return }
        if let restoring {
            input.complete(rejecting: saved ? nil : restoring)
            if !saved { _ = checkpoint(input) }
            if protection.locked && protection.route == nil { discardProtectedContent() }
        }
        guard var latest = liveWriting, latest.session == session, latest.bookmark === bookmark else { return }
        guard saved else {
            latest.permit.refused()
            latest.finalising = false
            latest.stopped = true
            liveWriting = latest
            return
        }
        guard action == .update, let sent = command["text"],
              let rows = messages(for: writing.route)?.rows, latest.accept(sent, rows: rows) else {
            pauseLive()
            return
        }
        liveWriting = latest
    }

    func enqueue(reply session: UUID? = nil, preview: XauWebPreview? = nil) {
        submit(reply: session, timed: nil, preview: preview)
    }

    func enqueueTimed(_ selection: ConversationTimed.Selection, seconds: Int) {
        guard canSendTimed,
              selection.command(seconds: seconds, text: input.text, snapshot: messages(for: selection.route),
                                bookmark: bookmark) != nil else { return }
        submit(reply: nil, timed: (selection, seconds))
    }

    private func submit(reply session: UUID?, timed: (ConversationTimed.Selection, Int)?, preview: XauWebPreview? = nil) {
        guard messageEdit == nil, replySession == session, canSend, foreground else { return }
        guard input.submit() != nil else {
            notice = "Verifica o tamanho da mensagem."
            return
        }
        let generation = token
        Task { @MainActor in
            guard token == generation, let submitted = input.takeSubmission() else { return }
            let command: [String: String]?
            if let (selection, seconds) = timed {
                command = selection.command(seconds: seconds, text: submitted,
                                            snapshot: messages(for: selection.route), bookmark: bookmark)
            } else {
                command = content.flatMap { context.command(text: submitted, session: session, rows: $0.rows) }
            }
            guard let command else {
                input.complete(rejecting: submitted)
                return
            }
            // Before Rust can accept this text, durably replace its draft
            // with anything typed since submit(), even if byte-identical.
            guard checkpoint(input) else {
                input.complete(rejecting: submitted)
                return
            }
            let saved = await mutate(command, preview: preview)
            // A lock or uncertain write rotates the token and clears all text.
            guard token == generation else { return }
            if saved, let session { context.cancel(session) }
            input.complete(rejecting: saved ? nil : submitted)
            if !saved { _ = checkpoint(input) }
            if protection.locked && protection.route == nil { discardProtectedContent() }
        }
    }

    @discardableResult
    private func mutate(_ command: [String: String], livePermit: ConversationLive.Permit? = nil,
                        codePermit: ProfilePermit? = nil, address: AddressApproval? = nil,
                        preview: XauWebPreview? = nil) async -> Bool {
        guard let engine = engine, stage == .ready, !busy, foreground else { return false }
        busy = true
        defer { if self.engine === engine { busy = false } }
        notice = nil
        let clearing = command["op"] == "clear_history" || command["op"] == "delete_chat"
        let onlyHere = clearing || command["op"] == "erase" || command["op"] == "erase_marked"
        let localCommand = livePermit != nil || onlyHere ||
            ["enqueue", "timed", "edit", "reply", "react", "retract"].contains(command["op"] ?? "")
        let lane = localCommand ? local : outbox
        let support = SupportContact.approved(by: command)
        do {
            _ = try await lane.run {
                try livePermit?.begin()
                try codePermit?.check()
                if let address { return try engine.acceptAddress(command, approval: address) }
                let result = try engine.perform(command, preview: preview)
                if support { SupportReceipt(engine.identity).remember() }
                return result
            }
            guard self.engine === engine, foreground else { return true }
            if support { supportRequested = true }
            if clearing {
                // Invalidate all sheet, search and reply selections. Discard
                // the previous rows before yielding to a concurrent refresh.
                // The independent draft survives. New deliveries are reread.
                bookmark = ConversationBookmark()
                context = ConversationContext()
                if let empty = content?.withoutMessages() { snapshot = protection.receive(empty) }
                unreadCount = 0
            }
            invitation = ""
            name = ""
            if !onlyHere { requestFlush = true }
            do { try await refresh(engine) }
            catch {
                if self.engine === engine { fail(.uncertain) }
            }
            return true
        } catch is CancellationError {
            return false
        } catch {
            guard self.engine === engine else { return false }
            switch error as? PairedFailure {
            case .invalid:
                switch command["op"] {
                case "live_start", "live_update", "live_cancel", "live_finish":
                    notice = "Confirma o tamanho e o estado da mensagem em direto."
                case "edit": notice = "Verifica o tamanho da mensagem e se ainda pode ser editada."
                case "reply": notice = "Verifica o tamanho da resposta e se a citação ainda está disponível."
                case "react": notice = "Já não é possível reagir a esta mensagem."
                case "erase", "erase_marked": notice = "A mensagem mudou ou já não está disponível."
                case "clear_history", "delete_chat": notice = ConversationClear.changed
                case "retract": notice = "Confirma novamente a mensagem e a permissão de eliminação."
                case "enqueue": notice = "Verifica o tamanho da mensagem."
                case "timed": notice = "Não foi possível enviar a mensagem temporária. Verifica o tamanho e a duração."
                case "request_contact": notice = "Este endereço não é compatível. Pede um convite privado de utilização única."
                case "confirm_contact": notice = "A resposta já não está disponível. Confirma o estado da ligação."
                case "address_accept": notice = "O pedido já não está disponível. Verifica a lista de pedidos."
                default: notice = "Confirma o nome e o convite."
                }
            case .full:
                notice = "A fila está cheia. Tenta novamente mais tarde."
            case .network, .blocked:
                fail(.uncertain)
            case .refused:
                switch command["op"] {
                case "live_start", "live_update", "live_cancel", "live_finish":
                    notice = "A transmissão foi interrompida. Confirma a última mensagem antes de continuar."
                case "edit": notice = "Não foi possível guardar a edição."
                case "reply": notice = "Não foi possível guardar a resposta."
                case "timed": notice = "Não foi possível guardar a mensagem temporária."
                case "react": notice = "Não foi possível guardar a reação."
                case "erase", "erase_marked": notice = "Não foi possível eliminar a mensagem."
                case "clear_history", "delete_chat": notice = ConversationClear.unavailable
                case "retract": notice = "Não foi possível registar o pedido de eliminação."
                default: notice = "O pedido foi recusado. Confirma o convite e o operador."
                }
            default:
                fail(.uncertain)
            }
        }
        return false
    }

    @discardableResult
    private func refresh(_ engine: PairedEngine) async throws -> PairedSnapshot? {
        reading &+= 1
        let sequence = reading
        let photo = snapshot?.photo
        let result: PairedSnapshot
        var delay: UInt64 = 80_000_000
        while true {
            do {
                result = try await local.run { try engine.snapshot(reusing: photo) }
                break
            } catch PairedFailure.full {
                // A SEND that started before the deadline can still receive
                // its OK. Yield the local lane and retry only the snapshot.
                guard self.engine === engine, foreground, reading == sequence else { return nil }
                guard let end = snapshot?.inviteExpiresAt, end <= Date() else { throw PairedFailure.full }
                do { try await Task.sleep(nanoseconds: delay) } catch { return nil }
                guard self.engine === engine, foreground, reading == sequence else { return nil }
                delay = min(delay * 2, 1_000_000_000)
            }
        }
        guard self.engine === engine, foreground, reading == sequence else { return nil }
        if result.phase.hasHistory, readMarker == nil, let identity = currentIdentity {
            let marker = await ConversationReadMarker.load(identity)
            guard self.engine === engine, foreground, reading == sequence else { return nil }
            readMarker = marker
        }
        if result.phase == .blocked, snapshot?.phase != .blocked {
            cancelTimedReads()
            unsavedDraft = nil
            draftTask?.cancel()
            draftTask = nil
            edit = nil
            input = ConversationInput()
            context = ConversationContext()
            bookmark = ConversationBookmark()
            requestFlush = false
            profileNeedsSync = false
        } else if let previous = content, result.phase.hasHistory {
            bookmark.reconcile(from: previous.rows, to: result.rows,
                               oldChanges: previous.nameChanges, changes: result.nameChanges)
            context.reconcile(in: result.rows)
        }
        let justDeleted = result.contactDeleted && snapshot?.contactDeleted != true
        if snapshot?.call != nil && result.call == nil { requestFlush = true }
        snapshot = protection.receive(result)
        scheduleExpiry(result.inviteExpiresAt ?? result.nextExpiry, on: engine)
        if !result.acceptsAccountProfile, let publication = profileSource?.publication {
            retireProfileUpdate(publication)
        }
        if justDeleted {
            try await finishLocalDeletion(engine)
            guard self.engine === engine, foreground, reading == sequence else { return nil }
        }
        unreadCount = readMarker?.unread(in: result.rows) ?? 0
        if erasing?.completed(in: result.rows) == true { erasing = nil }
        if !result.phase.runsWorkers && result.revocationPending != true {
            _ = engine.route(nil)
            connected = false
            EmbeddedTor.shared.unsubscribe(subscriptionID)
        }
        return result
    }

    // This local timer is independent of Tor and inbox workers. It must
    // keep removing expired rows from a blocked contact's history too.
    private func scheduleExpiry(_ deadline: Date?, on current: PairedEngine) {
        guard expiringAt != deadline else { return }
        expiryTask?.cancel()
        expiryTask = nil
        expiringAt = deadline
        guard let deadline else { return }
        expiryTask = Task { @MainActor [weak self, weak current] in
            do { try await ConversationTimed.wait(until: deadline) } catch { return }
            guard let self, let current, self.engine === current, self.expiringAt == deadline else { return }
            self.expiryTask = nil
            self.expiringAt = nil
            await self.refreshTimers(current)
        }
    }

    @objc private func timeChanged() {
        guard let engine, expiringAt != nil else { return }
        scheduleExpiry(nil, on: engine)
        Task { @MainActor [weak self] in await self?.refreshTimers(engine) }
    }

    private func refreshTimers(_ current: PairedEngine) async {
        guard engine === current, foreground else { return }
        do { try await refresh(current) }
        catch { if engine === current { fail(.uncertain) } }
    }

    private func startWorkers(_ current: PairedEngine) {
        inboxTask = Task { [weak self, weak current] in
            var failures = 0
            while !Task.isCancelled {
                guard let self = self, let current = current, self.engine === current else { return }
                let checking = self.invitationCheck.inProgress
                self.inboxRequest = nil
                let delay = await self.pump(current, receive: true, failures: &failures)
                guard !Task.isCancelled, self.engine === current else { return }
                if self.invitationCheck.inProgress,
                   !self.invitationCheck.finishPoll(startedAfterRequest: checking) { continue }
                if let request = self.inboxRequest, (try? request.check()) != nil,
                   let owner = self.account, self.notificationContact(for: owner)?.audible == true { continue }
                if (failures > 0 && self.snapshot?.awaitingPeer == true) ||
                    (delay > 50_000_000 && self.snapshot?.phase == .active) {
                    let backoff = Task<Void, Never> { try? await Task.sleep(nanoseconds: delay) }
                    self.inboxBackoff = backoff
                    await backoff.value
                    guard !Task.isCancelled, self.engine === current else { return }
                    self.inboxBackoff = nil
                    continue
                }
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        outboxTask = Task { [weak self, weak current] in
            var failures = 0
            while !Task.isCancelled {
                guard let self = self, let current = current, self.engine === current else { return }
                let delay = await self.pump(current, receive: false, failures: &failures)
                try? await Task.sleep(nanoseconds: delay)
            }
        }
    }

    private func pump(_ current: PairedEngine, receive: Bool, failures: inout Int) async -> UInt64 {
        let idle: UInt64 = 400_000_000
        guard foreground, connected, let phase = snapshot?.phase, phase.runsWorkers else { return idle }
        if receive {
            guard phase != .consent else { return idle }
        } else {
            guard requestFlush, !busy, snapshot?.acceptsFlush == true else { return idle }
            requestFlush = false
        }
        let lane = receive ? inbox : outbox
        do {
            let code = try await lane.run { try current.perform(["op": receive ? "poll" : "flush"]) }
            guard !Task.isCancelled, engine === current, foreground else { return idle }
            // Drain the committed outbox first. Never overtake a pending
            // confirmation or let a full control queue prevent text retries.
            if !receive, code == 0, profileNeedsSync, busy {
                requestFlush = true
                return idle
            }
            if !receive, code == 0, profileNeedsSync,
               let snapshot, snapshot.readyForProfileUpdate, let account,
               let source = profileSource, profileRecipient(of: source) == current.identity,
               let publication = source.publication, let revision = publication.revision,
               publication.destinations.contains(current.identity) {
                let result = try await source.deliverProfile(to: current, owner: account, revision: revision,
                                                             legacy: snapshot.nameConfirmationRequired)
                guard !Task.isCancelled, engine === current, foreground,
                      profileRecipient(of: source) == current.identity else { return idle }
                requestFlush = true
                if source.publication?.revision != revision { return idle }
                if result == .retry { return 2_000_000_000 }
                if result == .refresh || (snapshot.nameConfirmationRequired && result != .attention) {
                    try await refresh(current)
                    guard !Task.isCancelled, engine === current, foreground,
                          source.publication?.revision == revision else { return idle }
                    // Legacy photo reconciliation may only proceed after
                    // the engine confirms a name is now recorded.
                    if result == .refresh && self.snapshot?.nameConfirmationRequired == true { return idle }
                }
                profileNeedsSync = result == .more || result == .refresh
            }
            if receive { receivingIssue = false } else { sendingIssue = false }
            failures = 0
            if receive || code > 0 {
                do { try await refresh(current) }
                catch {
                    if !Task.isCancelled, engine === current { fail(.uncertain) }
                    return idle
                }
                if !Task.isCancelled, engine === current { requestFlush = true }
            }
            return 50_000_000
        } catch {
            guard !Task.isCancelled, engine === current else { return idle }
            if let failure = error as? PairedFailure,
               failure == .uncertain || failure == .closed || failure == .unavailable {
                fail(.uncertain)
                return idle
            }
            // A poll can commit the message and receipt before losing the
            // ACK. Likewise a failed send may already be marked uncertain.
            guard foreground else { return idle }
            if receive { receivingIssue = true } else { sendingIssue = true }
            do { try await refresh(current) }
            catch {
                if !Task.isCancelled, engine === current { fail(.uncertain) }
                return idle
            }
            guard !Task.isCancelled, engine === current, foreground else { return idle }
            requestFlush = true
            failures = min(failures + 1, 5)
            return UInt64(1 << failures) * 1_000_000_000
        }
    }
}
