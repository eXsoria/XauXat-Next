import Foundation
import Darwin
import CryptoKit

/// Config and access documents are build inputs, never user or link inputs.
struct PairedAccess: Sendable {
    let version: String
    let build: String
    let terms: URL
    let source: URL
    let config: Data
    let operatorName: String?
    let destinations: [String]
    let messagingServerCount: Int
    let fileTransfersEnabled: Bool
    let notifications: XauPushConfiguration?

    private static let sourcePrefix = "https://github.com/eXsoria/XauXat-Next/tree/"
    // Both reviewed SMP orders, with and without the six XFTP entries.
    // Unknown files display the actual onion destinations for both services.
    private static let simplexPresets: Set<String> = [
        "71b5cd37722e2704fb4848b25b19f2455544f2dffc09c03e3e5f9fb4e0918cb7",
        "dfa43d9f8819d15d14bba8d1dc1210fa8eb272349ac1cb9b2ec8a9e1ec0a5e8b",
        "4c84fb99b756e8a8454e042113ca68e4c9d8333327c2d39a96e295bd0b3244f2",
        "0cf84a405856c2dd57e4d8ac38b2d4d14c033dfa42cc6739c926e639f7a65345"
    ]

    private struct Access: Decodable {
        let terms: String
        let source: String
        let version: String
        let build: String
    }
    private struct Config: Decodable {
        struct Router: Decodable {
            let onion: String
            let port: UInt16
            let pin: String
        }
        let enabled: Bool
        let routers: [Router]
        let xftp: [Router]?
    }

    static func bundled() -> Self? {
        let bundle = Bundle.main
        guard let config = bundle.url(forResource: "XauOperators", withExtension: "json"),
              let access = bundle.url(forResource: "XauAccess", withExtension: "json"),
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let routers = try? Data(contentsOf: config),
              let policy = try? Data(contentsOf: access) else { return nil }
        return Self(config: routers, policy: policy, version: version, build: build)
    }

    init?(config: Data, policy: Data, version: String, build: String,
          notifications: XauPushConfiguration? = .bundled) {
        let decoder = JSONDecoder()
        // Reserve space for the runtime fields inside the 64 KiB ABI limit.
        guard !version.isEmpty, !build.isEmpty, config.count <= 65_536 - 64, policy.count <= 4096,
              let fields = try? JSONSerialization.jsonObject(with: config) as? [String: Any],
              fields["local_owner"] == nil, fields["group_root"] == nil, fields["ntf"] == nil,
              let access = try? decoder.decode(Access.self, from: policy),
              access.version == version, access.build == build,
              access.terms == "https://simplex.chat/privacy/", let terms = URL(string: access.terms),
              access.source.utf8.starts(with: Self.sourcePrefix.utf8),
              access.source.utf8.count == Self.sourcePrefix.utf8.count + 40,
              access.source.utf8.suffix(40).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let source = URL(string: access.source),
              let parsed = try? decoder.decode(Config.self, from: config),
              parsed.enabled, (2...64).contains(parsed.routers.count) else { return nil }
        let files = parsed.xftp ?? []
        guard files.count <= 64, fields["xftp"] == nil || parsed.xftp != nil else { return nil }
        let destinations = parsed.routers + files
        var hosts = Set<String>()
        var pins = Set<Data>()
        for router in destinations {
            let b64 = router.pin.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/")
            guard router.port > 0, router.onion.utf8.count == 62, router.onion.hasSuffix(".onion"),
                  router.onion.utf8.prefix(56).allSatisfy({ (97...122).contains($0) || (50...55).contains($0) }),
                  !router.pin.contains("+"), !router.pin.contains("/"),
                  let pin = Data(base64Encoded: b64), pin.count == 32, pin.contains(where: { $0 != 0 }),
                  pin.base64EncodedString() == b64,
                  hosts.insert(router.onion).inserted, pins.insert(pin).inserted else { return nil }
        }
        self.version = version
        self.build = build
        self.terms = terms
        self.source = source
        self.config = config
        let digest = SHA256.hash(data: config).map { String(format: "%02x", $0) }.joined()
        self.operatorName = Self.simplexPresets.contains(digest) ? "SimpleX Chat Ltd" : nil
        self.destinations = destinations.map { "\($0.onion):\($0.port)" }
        self.messagingServerCount = parsed.routers.count
        self.fileTransfersEnabled = !files.isEmpty
        self.notifications = config.count <= 65_536 - 256 ? notifications : nil
    }

    func pushIntent(_ mode: XauPushMode) -> XauPushIntent? {
        guard let notifications else { return nil }
        let server = notifications.server
        let scope = "\(notifications.provider)/\(server.onion)/\(server.port)/\(server.pin)"
        return XauPushIntent(mode: mode, scope: Data(SHA256.hash(data: Data(scope.utf8))))
    }

    /// Only the unlocked local profile can bind multiple contact slots.
    /// Keep the exact bundle bytes for preset recognition, consent and audit.
    func sessionConfig(owner: UUID, groupCatalogue: Bool = false) throws -> Data {
        let id = withUnsafeBytes(of: owner.uuid) { Data($0) }
        guard id.contains(where: { $0 != 0 }),
              let start = config.firstIndex(where: { ![9, 10, 13, 32].contains($0) }),
              config[start] == 0x7b else { throw PairedFailure.invalid }
        // Insert into the already validated UTF-8 object. No round trip that
        // could alter operator strings or collapse duplicate router fields.
        var result = Data("{\"local_owner\":\"\(id.base64EncodedString())\",".utf8)
        if groupCatalogue {
            result.append(contentsOf: "\"group_root\":true,".utf8)
            if let notifications {
                result.append(contentsOf: "\"ntf\":".utf8)
                result.append(try JSONEncoder().encode(notifications.server))
                result.append(0x2c)
            }
        }
        result.append(contentsOf: config[config.index(after: start)...])
        guard result.count <= 65_536 else { throw PairedFailure.invalid }
        return result
    }
}

struct PairedSnapshot: Sendable {
    enum Phase: String, Decodable, Sendable {
        case inviting, joining, consent, active, invalidated, blocked

        var hasHistory: Bool { self == .active || self == .blocked }
        var runsWorkers: Bool { self != .blocked && self != .invalidated }
    }
    let phase: Phase
    // Missing on earlier engines. Only an explicit false while joining proves
    // that the outgoing confirmation is no longer waiting for the server.
    let confirmationPending: Bool?
    // Missing for ordinary failures and earlier engines. Only a persisted
    // false can release a cancelled invitation without further consent.
    let revocationPending: Bool?
    let inviteExpiresAt: Date?
    let inviteExpired: Bool
    let name: String
    let localAlias: String?
    let profilePrivate: Bool
    let contactRequest: Bool
    let nameConfirmationRequired: Bool
    private(set) var verified: Bool
    let photo: ContactPhoto?
    private(set) var details: ProfileDetails
    let link: String
    // Never use this value for the standard QR or copy action.
    let protectedLink: String?
    let signedLink: String?
    let inviteAccess: XauInvitePermissions
    private(set) var rows: [XauHistory.Message]
    private(set) var nameChanges: [ContactNameChange]
    var isHistoryEmpty: Bool { rows.isEmpty && nameChanges.isEmpty }
    private(set) var clearToken: String?
    private(set) var deleteToken: String?
    private(set) var contactToken: String?
    let chatDeleted: Bool
    let contactDeleted: Bool
    let timedMessages: ConversationTimed.Policy?
    private(set) var preferences: ContactPreferences?
    private(set) var localRetention: ContactRetention?
    private(set) var call: CallSignal?
    private(set) var deliveryReceipts: ContactReceipts?

    func listedInChats(locked: Bool) -> Bool {
        // A locked contact is absent from Contacts. Keep its only unlock
        // destination even if a lock was set after removing the chat.
        !chatDeleted || locked
    }

    func withoutMessages() -> Self {
        var result = self
        result.rows = []
        result.nameChanges = []
        result.details = ProfileDetails()
        result.verified = false
        result.preferences = nil
        result.localRetention = nil
        result.call = nil
        result.deliveryReceipts = nil
        result.clearToken = nil
        result.deleteToken = nil
        result.contactToken = nil
        return result
    }

    var awaitingPeer: Bool {
        (phase == .inviting && confirmationPending != true) ||
        (phase == .joining && confirmationPending == false)
    }

    var acceptsFlush: Bool {
        phase == .active || (phase == .joining && confirmationPending != false)
    }

    var acceptsAccountProfile: Bool {
        !profilePrivate && !contactDeleted && (phase == .active || phase == .joining)
    }

    var readyForProfileUpdate: Bool {
        acceptsAccountProfile && phase == .active && confirmationPending == false
    }

    var joiningTitle: String {
        if confirmationPending == true { return "A enviar pedido…" }
        if contactRequest && confirmationPending == false { return "Pedido de ligação enviado" }
        if confirmationPending == false { return "A aguardar confirmação" }
        return "A estabelecer ligação…"
    }

    private struct Wire: Decodable {
        struct Row: Decodable {
            let id: Data
            let state: UInt8
            let text: String
            let live: Bool?
            let live_finishing: Bool?
            let live_cancelling: Bool?
            let edited: Bool?
            let edit_pending: Bool?
            let editable_until: UInt64?
            let previous: [String]?
            let previous_truncated: Bool?
            let quote: ConversationQuote.Reference?
            let forwarded: Bool?
            let created_at: UInt64?
            let reactions: [ConversationReactions.Wire]?
            let can_react: Bool?
            let reaction_pending: Bool?
            let marked_deleted: Bool?
            let delete_pending: Bool?
            let timed: ConversationTimed?
            let attachment: ConversationAttachment?
            let preview: XauWebPreview.Received?
        }
        let phase: Phase
        let confirmation_pending: Bool?
        let revocation_pending: Bool?
        let invite_expires_at: Int64?
        let invite_expired: Bool?
        let clear_token: String?
        let delete_token: String?
        let chat_deleted: Bool?
        let contact_token: String?
        let contact_deleted: Bool?
        let timed_messages: ConversationTimed.Policy?
        let preferences: ContactPreferences?
        let local_retention: ContactRetention?
        let call: CallSignal?
        let delivery_receipts: ContactReceipts?
        let name: String
        let local_alias: String?
        let profile_private: Bool?
        let contact_request: Bool?
        let name_confirmation_required: Bool?
        let verified: Bool?
        let name_changes: [ContactNameChange.Wire]?
        let image: ContactPhoto.Field?
        let bio: String?
        let description: String?
        let link: String
        let protected_link: String?
        let signed_link: String?
        let invite_access: XauInvitePermissions?
        let rows: [Row]
    }

    init(data: Data, reusing photo: ContactPhoto? = nil) throws {
        let raw = try JSONDecoder().decode(Wire.self, from: data)
        func validated(_ token: String?) throws -> String? {
            guard let token else { return nil }
            guard token.utf8.count == 44,
                  let bytes = Data(base64Encoded: token), bytes.count == 32,
                  bytes.base64EncodedString() == token else { throw PairedFailure.invalid }
            return token
        }
        chatDeleted = raw.chat_deleted == true
        contactDeleted = raw.contact_deleted == true
        profilePrivate = raw.profile_private == true
        contactRequest = raw.contact_request == true
        nameConfirmationRequired = raw.name_confirmation_required == true
        guard !contactRequest || (raw.phase == .joining && raw.confirmation_pending != nil) ||
                    (raw.phase == .consent && raw.confirmation_pending == false),
              !profilePrivate || raw.phase == .joining || raw.phase == .active ||
                    (contactRequest && raw.phase == .consent),
              !nameConfirmationRequired || (raw.phase == .active && !profilePrivate) else {
            throw PairedFailure.invalid
        }
        nameChanges = try ContactNameChange.decode(raw.name_changes, current: raw.name,
                                                   phase: raw.phase, rows: raw.rows.count)
        // A rename can be the entire clearable history. It cannot restore
        // a deleted chat to the list or substitute for a new message.
        let hasContent = !raw.rows.isEmpty || !nameChanges.isEmpty
        guard raw.clear_token == nil || (raw.phase.hasHistory && hasContent),
              raw.delete_token == nil || (raw.phase == .active && !chatDeleted && raw.clear_token != raw.delete_token),
              raw.contact_token == nil || (raw.phase.hasHistory && raw.contact_token != raw.clear_token &&
                                             raw.contact_token != raw.delete_token),
              !contactDeleted || (raw.phase == .invalidated && raw.revocation_pending != nil &&
                                  raw.name.isEmpty && raw.image == nil && raw.rows.isEmpty && raw.link.isEmpty),
              !chatDeleted || (raw.phase == .active && raw.rows.isEmpty) else {
            throw PairedFailure.invalid
        }
        clearToken = try validated(raw.clear_token)
        deleteToken = try validated(raw.delete_token)
        contactToken = try validated(raw.contact_token)
        guard raw.rows.count <= XauHistory.maximumRows,
              raw.revocation_pending == nil || (!raw.phase.runsWorkers && raw.confirmation_pending != true),
              raw.phase != .blocked || (raw.revocation_pending != nil && raw.confirmation_pending == false),
              raw.phase.hasHistory || raw.rows.isEmpty,
              raw.phase == .inviting ? raw.link.hasPrefix("simplex:/invitation#") ||
                  raw.protected_link != nil || raw.signed_link != nil : raw.link.isEmpty else {
            throw PairedFailure.invalid
        }
        inviteAccess = raw.invite_access ?? .both
        if let secret = raw.protected_link ?? raw.signed_link {
            guard raw.protected_link == nil || raw.signed_link == nil,
                  raw.phase == .inviting, raw.link.isEmpty, secret.hasPrefix("simplex:/i#"),
                  secret.utf8.count <= 256, !secret.contains("?xau_invite=") else {
                throw PairedFailure.invalid
            }
        } else if raw.phase == .inviting && inviteAccess != .both {
            throw PairedFailure.invalid
        }
        let received = raw.rows.lazy.filter { $0.state == XauHistory.State.received.rawValue }.count
        guard received <= XauHistory.rowsPerDirection,
              raw.rows.count - received <= XauHistory.rowsPerDirection else { throw PairedFailure.invalid }
        phase = raw.phase
        timedMessages = raw.phase == .active ? raw.timed_messages : nil
        preferences = raw.phase == .active ? raw.preferences : nil
        localRetention = raw.phase.hasHistory ? raw.local_retention : nil
        call = raw.phase == .active ? raw.call : nil
        deliveryReceipts = raw.phase == .active ? raw.delivery_receipts : nil
        confirmationPending = raw.confirmation_pending
        revocationPending = raw.revocation_pending
        inviteExpired = raw.invite_expired == true
        guard !inviteExpired || (raw.phase == .invalidated && raw.revocation_pending != nil && !contactDeleted) else {
            throw PairedFailure.invalid
        }
        if let end = raw.invite_expires_at {
            guard (1...253_402_300_799).contains(end),
                  raw.phase == .inviting || raw.phase == .consent ||
                  (raw.phase == .joining && raw.confirmation_pending == true) else {
                throw PairedFailure.invalid
            }
            inviteExpiresAt = Date(timeIntervalSince1970: Double(end))
        } else {
            inviteExpiresAt = nil
        }
        name = raw.name
        localAlias = try ContactAlias.decode(raw.local_alias, phase: raw.phase)
        guard raw.verified == nil || raw.phase == .active else { throw PairedFailure.invalid }
        verified = raw.verified == true
        self.photo = raw.phase.hasHistory || (contactRequest && raw.phase == .consent)
            ? ContactPhoto(raw.image, reusing: photo) : nil
        details = raw.phase.hasHistory || raw.phase == .consent
            ? ProfileDetails.received(bio: raw.bio, description: raw.description) : ProfileDetails()
        link = raw.link
        protectedLink = raw.protected_link
        signedLink = raw.signed_link
        var earlier: [XauHistory.Message.RowID: XauHistory.Message] = [:]
        rows = try raw.rows.map { row -> XauHistory.Message in
            guard row.id.count == 16, let state = XauHistory.State(rawValue: row.state) else {
                throw PairedFailure.invalid
            }
            if raw.phase == .blocked {
                guard state != .queued, state != .sending, row.edit_pending != true,
                      row.reaction_pending != true, row.delete_pending != true,
                      row.can_react != true, row.editable_until == nil else { throw PairedFailure.invalid }
            }
            if row.live_finishing == true || row.live_cancelling == true {
                let finishing = row.live_finishing == true
                guard finishing != (row.live_cancelling == true), row.live != true, raw.phase == .active,
                      (row.edit_pending == true) == finishing, (row.delete_pending == true) != finishing,
                      (row.marked_deleted == true) != finishing, row.timed == nil, row.attachment == nil,
                      [.uncertain, .accepted, .delivered, .read].contains(state) else { throw PairedFailure.invalid }
            }
            if row.marked_deleted == true {
                // Discard all displayable fields even when a mixed-version
                // engine includes stale content on a marked row.
                let message = XauHistory.Message(
                    id: row.id, text: XauHistory.Message.deletedPlaceholder, state: state,
                    createdAt: XauHistory.Message.creationTime(row.created_at),
                    reactions: ConversationReactions(pending: row.reaction_pending == true),
                    markedDeleted: true, deletePending: row.delete_pending == true,
                    disconnected: raw.phase == .blocked
                )
                guard earlier[message.rowID] == nil,
                      message.acceptedOriginal || (state == .received && !message.deletePending) ||
                      (state == .uncertain && (row.live_cancelling == true || raw.phase == .blocked)) else {
                    throw PairedFailure.invalid
                }
                earlier[message.rowID] = message
                return message
            }
            guard row.delete_pending != true else { throw PairedFailure.invalid }
            if let timed = row.timed {
                guard state == .received || timed.expiresAt != nil else { throw PairedFailure.invalid }
                // Never trust displayable fields in a mixed-version snapshot.
                let message = XauHistory.Message(
                    id: row.id, text: ConversationTimed.placeholder, state: state,
                    createdAt: XauHistory.Message.creationTime(row.created_at),
                    disconnected: raw.phase == .blocked, timed: timed
                )
                guard earlier[message.rowID] == nil else { throw PairedFailure.invalid }
                earlier[message.rowID] = message
                return message
            }
            let attachment: ConversationAttachment?
            if let file = row.attachment, file.code_lock != nil {
                let expected = XauCodeEnvelope.fileKind(fromWireText: row.text)
                attachment = expected != nil && file.codeKind == expected ? file : nil
            } else {
                attachment = XauHistory.Message.protectedContent(row.text) ? nil : row.attachment
            }
            var message = XauHistory.Message(
                id: row.id, text: row.text, state: state,
                live: row.live == true, liveFinishing: row.live_finishing == true,
                edited: row.edited ?? false, editPending: row.edit_pending ?? false,
                editableUntil: row.editable_until.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                previous: row.previous ?? [], previousTruncated: row.previous_truncated ?? false,
                quote: row.quote.map { ConversationQuote($0, earlier: earlier) },
                forwarded: row.forwarded == true,
                createdAt: XauHistory.Message.creationTime(row.created_at),
                disconnected: raw.phase == .blocked,
                attachment: attachment
            )
            if row.attachment == nil, !message.live, !message.liveFinishing, !message.edited,
               !message.editPending, !message.forwarded, !XauHistory.Message.protectedContent(row.text),
               let card = row.preview?.value, card.matches(row.text) {
                message.webPreview = card
            }
            if (state == .received || message.acceptedOriginal), !XauHistory.Message.protectedContent(row.text) {
                message.reactions = ConversationReactions(
                    row.reactions ?? [], enabled: row.can_react == true && !message.editPending && !message.live,
                    pending: row.reaction_pending == true
                )
            }
            guard earlier[message.rowID] == nil,
                  state != .received || message.editableUntil == nil,
                  !message.forwarded || (message.quote == nil && message.editableUntil == nil && !message.edited),
                  !message.editPending || message.liveFinishing || ((message.edited || message.live) && message.acceptedOriginal),
                  message.edited || (message.previous.isEmpty && !message.previousTruncated),
                  message.previous.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 16_384 }) else {
                throw PairedFailure.invalid
            }
            earlier[message.rowID] = message
            return message
        }
    }
}

extension PairedSnapshot {
    /// Decode exactly one complete response. A concurrent change can make
    /// a previous size hint stale. Never append data across two reads.
    static func read(reusing photo: ContactPhoto? = nil,
                     fetch: (inout Data) throws -> Int64) throws -> PairedSnapshot {
        let limit = 16 * 1024 * 1024
        var capacity = 64 * 1024
        while true {
            var bytes = Data(count: capacity)
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            let size = try fetch(&bytes)
            guard size > 0 else { throw PairedFailure.invalid }
            guard size <= Int64(limit) else { throw PairedFailure.full }
            if size <= Int64(capacity) {
                return try PairedSnapshot(data: bytes.prefix(Int(size)), reusing: photo)
            }
            // Double at minimum, so even repeated concurrent writes cannot
            // cause an unbounded retry loop. Leave headroom for new rows.
            capacity = min(limit, max(2 * capacity, Int(size) + Int(size) / 4))
        }
    }
}

enum PairedFailure: Error, Equatable {
    case invalid, closed, full, unavailable, uncertain, exists, network, blocked, refused

    init(_ code: Int64) {
        switch code {
        case -1: self = .invalid
        case -2: self = .closed
        case -3: self = .full
        case -6: self = .uncertain
        case -7: self = .exists
        case -8: self = .network
        case -9: self = .blocked
        case -10: self = .refused
        default: self = .unavailable
        }
    }
}

/// Blocking socket reads, outgoing network exchanges and local snapshots
/// never wait on each other's dispatch queues or on the main actor.
struct PairedLane: Sendable {
    private let queue: DispatchQueue

    init(_ name: String) {
        queue = DispatchQueue(label: "pt.exsoria.xauxat.next.paired." + name, qos: .userInitiated)
    }

    func run<T: Sendable>(_ action: @Sendable @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}

/// Rust owns the live handle and invalidates outstanding work on close.
/// Every operation owns distinct input and output buffers.
final class PairedEngine: Sendable {
    let existing: Bool
    let identity: DirectIdentity
    private let handle: Int64
    private let scope: HistoryScope
    private let directory: URL

    init(identity: DirectIdentity, owner: UUID, access: PairedAccess, groupCatalogue: Bool = false) throws {
        var config = try access.sessionConfig(owner: owner, groupCatalogue: groupCatalogue)
        defer { config.resetBytes(in: 0..<config.count) }
        self.identity = identity
        let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: true)
        let current = try scope.directory().appendingPathComponent("current")
        var info = stat()
        let exists = lstat(current.path, &info) == 0
        guard exists ? (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) : errno == ENOENT else {
            throw PairedFailure.unavailable
        }
        var key: Data
        if exists { key = try scope.loadKey() } else { key = try scope.provisionKey() }
        defer { key.resetBytes(in: 0..<key.count) }
        let directory = try scope.prepareDirectory(creating: !exists)
        let path = Array(directory.path.utf8)
        let token = key.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            config.withUnsafeBytes { (settings: UnsafeRawBufferPointer) in
                xau_v3_new(path, path.count, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                           scope.bytes, scope.bytes.count, settings.bindMemory(to: UInt8.self).baseAddress,
                           settings.count)
            }
        }
        guard token > 0 else { throw PairedFailure(token) }
        self.handle = token
        self.scope = scope
        self.directory = directory
        self.existing = exists
    }

    func route(_ route: TorRoute?) -> Bool {
        guard let route = route else {
            _ = xau_v3_route(handle, 0, 0)
            return false
        }
        let path: Int64
        switch route.path {
        case .wifi: path = 1
        case .cellular: path = 2
        case .otherOnline: path = 3
        }
        guard xau_v3_route(handle, path, Int64(route.port)) == 0 else {
            _ = xau_v3_route(handle, 0, 0)
            return false
        }
        return true
    }

    func close() {
        _ = route(nil)
        _ = xau_v3_close(handle)
    }

    private func protectCurrent() throws {
        do {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                  ofItemAtPath: directory.appendingPathComponent("current").path)
        } catch { throw PairedFailure.uncertain }
    }

    private func call(_ request: [String: String], output: inout Data) throws -> Int64 {
        try invoke(request, output: &output)
    }

    private func invoke<Request: Encodable>(_ request: Request, output: inout Data,
                                            memoryOnly: Bool = false, forwardingFile: Bool = false,
                                            verify: () throws -> Void = {}) throws -> Int64 {
        let encoder = JSONEncoder()
        // A base64 upload can contain millions of slashes.
        encoder.outputFormatting = .withoutEscapingSlashes
        var input = try encoder.encode(request)
        defer { input.resetBytes(in: 0..<input.count) }
        try verify()
        let result = input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                xau_v3_call(handle, src.bindMemory(to: UInt8.self).baseAddress, src.count,
                            dst.bindMemory(to: UInt8.self).baseAddress, dst.count)
            }
        }
        if result == -11 { throw CancellationError() }
        if forwardingFile, result == -4 { throw MissingForwardFile() }
        guard result >= 0 else { throw PairedFailure(result) }
        if !memoryOnly { try protectCurrent() }
        return result
    }

    func groupRead<Value: Decodable>(_ request: GroupCommand, as: Value.Type) throws -> Value {
        let value = try GroupResponse.read(Value.self) { bytes in
            try invoke(request, output: &bytes)
        }
        if request.op == "group_list" { try scope.finishCreation() }
        return value
    }

    func groupInvitePlan(_ id: String, contacts: [PairedEngine]) throws -> GroupInvitePlan {
        let limit = XauPlusAccess.current.groupMemberLimit
        let request = GroupCommand(op: "group_invite_plan", id: id, contacts: contacts.map(\.handle),
                                   memberLimit: limit)
        let plan = try groupRead(request, as: GroupInvitePlan.self).validated(count: contacts.count)
        guard plan.memberLimit == limit else { throw PairedFailure.invalid }
        return plan
    }

    func groupInviteBatch(_ request: GroupCommand, contacts: [PairedEngine]) throws {
        var operation = request
        operation.contacts = contacts.map(\.handle)
        guard try groupWrite(operation) == 0 else { throw PairedFailure.uncertain }
    }

    func addressStatus() throws -> AddressInbox {
        var buffer = Data(count: 1_048_576)
        defer { buffer.resetBytes(in: 0..<buffer.count) }
        let count = try invoke(["op": "address_status"], output: &buffer, memoryOnly: true)
        guard count > 0, count <= Int64(buffer.count) else { throw PairedFailure.invalid }
        try protectAddress()
        return try AddressInbox.read(buffer.prefix(Int(count)))
    }

    private func protectAddress() throws {
        let root = directory.appendingPathComponent("contact-address", isDirectory: true)
        for (path, type) in [(root.path, S_IFDIR), (root.appendingPathComponent("current").path, S_IFREG)] {
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { return }
                throw PairedFailure.uncertain
            }
            guard info.st_mode & mode_t(S_IFMT) == mode_t(type) else { throw PairedFailure.uncertain }
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: path)
        }
    }

    func addressCommand(_ request: [String: String]) throws -> Int64 {
        var buffer = Data(count: 1)
        let result = try invoke(request, output: &buffer, memoryOnly: true)
        if result == 0 { try protectAddress() }
        return result
    }

    func acceptAddress(_ request: [String: String], approval: AddressApproval) throws -> Int64 {
        guard approval.source !== self, request["op"] == "address_accept",
              request["id"] == approval.request, request["source"] == nil else { throw PairedFailure.invalid }
        var command = request
        command["source"] = String(approval.source.handle)
        var bytes = Data(count: 1)
        guard try invoke(command, output: &bytes, verify: { try approval.permit.check() }) == 0 else {
            throw PairedFailure.uncertain
        }
        try approval.source.protectAddress()
        return 0
    }

    func pushStatus() throws -> XauPushStatus {
        var output = Data(count: 1024)
        let size = try invoke(XauPushCommand(op: "ntf_status"), output: &output, memoryOnly: true)
        guard size > 0, size <= Int64(output.count) else { throw PairedFailure.invalid }
        return try JSONDecoder().decode(XauPushStatus.self, from: output.prefix(Int(size)))
    }

    func push(_ request: XauPushCommand, with contact: PairedEngine? = nil) throws -> Bool {
        var operation = request
        operation.contact = contact?.handle
        var output = Data(count: 1)
        let result = try invoke(operation, output: &output)
        try contact?.protectCurrent()
        if request.op == "ntf_contact", result == 1 { return false }
        guard result == 0 else { throw PairedFailure.uncertain }
        return true
    }

    func notice(_ envelope: XauPushEnvelope, candidates: [PairedEngine]) throws -> Set<DirectIdentity> {
        let handles = candidates.map(\.handle)
        guard let request = XauNoticeRequest(envelope, contacts: handles) else { throw PairedFailure.invalid }
        var buffer = Data(count: 2048)
        let size = try invoke(request, output: &buffer)
        guard size > 0, size <= Int64(buffer.count),
              let matches = request.matches(in: buffer.prefix(Int(size))) else { throw PairedFailure.invalid }
        return Set(candidates.compactMap { matches.contains($0.handle) ? $0.identity : nil })
    }

    @discardableResult
    func groupWrite(_ request: GroupCommand, with contact: PairedEngine? = nil,
                    verify: () throws -> Void = {}) throws -> Int64 {
        var operation = request
        // Never reuse a plan from an earlier screen or a suspended batch.
        if ["group_invite", "vault_invite", "group_invite_batch"].contains(request.op) {
            operation.memberLimit = XauPlusAccess.current.groupMemberLimit
        }
        operation.contact = contact?.handle
        var bytes = Data(count: 1)
        let result = try invoke(operation, output: &bytes, verify: verify)
        try contact?.protectCurrent()
        return result
    }

    func connectionInfo() throws -> ContactRoute {
        var buffer = Data(count: 2048)
        defer { buffer.resetBytes(in: 0..<buffer.count) }
        let length = try invoke(["op": "connection_info"], output: &buffer, memoryOnly: true)
        guard length > 0, length <= Int64(buffer.count) else { throw PairedFailure.invalid }
        return try ContactRoute.read(buffer.prefix(Int(length)))
    }

    func checkMessagingServer() throws {
        var empty = Data(count: 1)
        guard try invoke(["op": "smp_check"], output: &empty, memoryOnly: true) == 0
        else { throw PairedFailure.network }
    }

    func writeCall(_ request: [String: String], permit: ProfilePermit, operation: ProfilePermit) throws {
        var buffer = Data(count: 1)
        let written = try invoke(request, output: &buffer, verify: {
            try permit.check()
            try operation.check()
        })
        guard written == 0 else { throw PairedFailure.uncertain }
    }

    func remoteCall(_ id: String) throws -> CallSignal.Remote {
        var buffer = Data(count: 48 * 1024)
        defer { buffer.resetBytes(in: 0..<buffer.count) }
        let count = try call(["op": "call_state", "id": id], output: &buffer)
        guard count > 0, count <= Int64(buffer.count) else { throw PairedFailure.invalid }
        return try JSONDecoder().decode(CallSignal.Remote.self, from: buffer.prefix(Int(count)))
    }

    func perform(_ request: [String: String], preview: XauWebPreview? = nil) throws -> Int64 {
        // Commands without an output body.
        var bytes = Data(count: 1)
        if let preview, let submission = XauWebPreview.Command(request, preview: preview) {
            return try invoke(submission, output: &bytes)
        }
        return try call(request, output: &bytes)
    }

    // The control operations use only Rust's in-memory transfer registry.
    // They never touch the history or race protection of a replacement file.
    func beginTransfer(_ id: UUID) throws {
        var buffer = Data(count: 1)
        let command = ["op": "transfer_begin", "transfer": id.uuidString]
        guard try invoke(command, output: &buffer, memoryOnly: true) == 0 else { throw PairedFailure.refused }
    }

    func cancelTransfer(_ id: UUID) throws -> Bool {
        var buffer = Data(count: 1)
        let command = ["op": "transfer_cancel", "transfer": id.uuidString]
        return try invoke(command, output: &buffer, memoryOnly: true) == 1
    }

    func transferProgress(_ id: UUID) throws -> AttachmentProgress.Report {
        var buffer = Data(count: 192)
        let command = ["op": "transfer_progress", "transfer": id.uuidString]
        let n = try invoke(command, output: &buffer, memoryOnly: true)
        guard n > 0, n <= Int64(buffer.count) else { throw PairedFailure.invalid }
        return try JSONDecoder().decode(AttachmentProgress.Report.self, from: buffer.prefix(Int(n)))
    }

    private struct DocumentUpload: Encodable {
        let op = "attach_document"
        let name: String
        let caption: String
        let size: Int
        let transfer: UUID
        let reply: [String: String]?
    }

    private func performDocument<Request: Encodable>(_ request: Request, io: XauDocumentIO) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var input = try encoder.encode(request)
        defer { input.resetBytes(in: 0..<input.count) }
        let result = withExtendedLifetime(io) {
            input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                xau_v3_document(handle, src.bindMemory(to: UInt8.self).baseAddress, src.count,
                                Unmanaged.passUnretained(io).toOpaque(), xauDocumentTransfer)
            }
        }
        if result == -11 { throw CancellationError() }
        guard result >= 0 else { throw PairedFailure(result) }
        try protectCurrent()
        guard result == 0, io.complete else { throw PairedFailure.uncertain }
    }

    func upload(_ file: XauPickedAttachment, caption: String, transfer: UUID, reply: [String: String]?) throws {
        if let source = file.largeDocument {
            guard ConversationAttachment.validLargeDocument(file, caption: caption) else { throw PairedFailure.invalid }
            let request = DocumentUpload(name: file.name, caption: caption, size: source.size,
                                         transfer: transfer, reply: reply)
            try source.read { try performDocument(request, io: $0) }
            return
        }
        var request = try ConversationAttachment.upload(file, caption: caption)
        guard reply == nil || request.mode == nil else { throw PairedFailure.invalid }
        request.transfer = transfer
        request.reply = reply
        var buffer = Data(count: 1)
        guard try invoke(request, output: &buffer) == 0 else { throw PairedFailure.uncertain }
    }

    func sendRoomFile(_ request: XauCatalogueQueue.Upload, verify: () throws -> Void) throws {
        var buffer = Data(count: 1)
        guard try invoke(request, output: &buffer, verify: verify) == 0 else { throw PairedFailure.uncertain }
    }

    func roomFile(_ row: GroupResponse.Row, in queue: XauCatalogueQueue, transfer: UUID,
                  verify: () throws -> Void) throws -> Data {
        let request = try queue.download(row, transfer: transfer)
        guard let file = row.file, file.available else { throw PairedFailure.refused }
        var bytes = Data(count: Int(file.size))
        do {
            guard try invoke(request, output: &bytes, verify: verify) == Int64(file.size) else {
                throw PairedFailure.invalid
            }
            try verify()
            return bytes
        } catch {
            bytes.resetBytes(in: 0..<bytes.count)
            throw error
        }
    }

    func uploadCodeFile(_ value: XauCodeEnvelope, transfer: UUID, permit: ProfilePermit) throws {
        let request = try XauCodeFileUpload(value, transfer: transfer)
        var buffer = Data(count: 1)
        try permit.check()
        guard try invoke(request, output: &buffer) == 0 else { throw PairedFailure.uncertain }
    }

    func codeFile(_ selection: ConversationCodeFile, transfer: UUID, permit: ProfilePermit) throws -> XauCodeEnvelope {
        let request = try selection.read(transfer)
        var bytes = Data(count: Int(selection.file.size))
        try permit.check()
        guard try call(request, output: &bytes) == Int64(selection.file.size) else { throw PairedFailure.invalid }
        try permit.check()
        return try selection.checked(bytes)
    }

    func document(_ file: ConversationAttachment, id: XauHistory.Message.RowID,
                  transfer: UUID, saving: Bool) throws -> XauDocumentExport? {
        guard file.largeDocument, file.available, id.bytes.count == 16 else { throw PairedFailure.refused }
        let request = ["op": "document", "direction": id.outgoing ? "sent" : "received",
                       "id": id.bytes.base64EncodedString(), "transfer": transfer.uuidString]
        if saving {
            return try XauDocumentExport(file: file) { try performDocument(request, io: $0) }
        }
        try performDocument(request, io: XauDocumentIO(.cacheOnly, size: Int(file.size)))
        return nil
    }

    func attachment(_ file: ConversationAttachment, id: XauHistory.Message.RowID,
                    single: Bool = false, transfer: UUID? = nil) throws -> Data {
        guard !file.largeDocument else { throw PairedFailure.refused }
        var request = try single ? file.singleRequest(id, opening: true) : file.request(for: id)
        if !single { request["transfer"] = transfer?.uuidString }
        var bytes = Data(count: Int(file.size))
        do {
            guard try call(request, output: &bytes) == Int64(file.size) else { throw PairedFailure.invalid }
            return bytes
        } catch {
            bytes.resetBytes(in: 0..<bytes.count)
            throw error
        }
    }

    // Keep source handles private to the engine. A forward may also
    // expire unrelated timed messages while opening the source history.
    func forward(_ request: [String: String], from origin: PairedEngine) throws {
        guard request["op"] == "forward", request["source"] == nil else { throw PairedFailure.invalid }
        var command = request
        command["source"] = String(origin.handle)
        guard try perform(command) == 0 else { throw PairedFailure.uncertain }
        if origin !== self { try origin.protectCurrent() }
    }

    struct MissingForwardFile: Error {}

    func forwardAttachment(_ selection: ConversationExport.Forward, from origin: PairedEngine,
                           transfer: UUID) throws {
        guard selection.file?.available == true else { throw PairedFailure.invalid }
        var command = selection.command
        command["source"] = String(origin.handle)
        command["transfer"] = transfer.uuidString
        var buffer = Data(count: 1)
        guard try invoke(command, output: &buffer, forwardingFile: true) == 0 else {
            throw PairedFailure.uncertain
        }
        if origin !== self { try origin.protectCurrent() }
    }

    func reveal(_ id: XauHistory.Message.RowID) throws -> String {
        var bytes = Data(count: ConversationReveal.limit)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let size = try call(ConversationReveal.request(id), output: &bytes)
        guard let value = ConversationReveal.decode(bytes, size: size) else { throw PairedFailure.refused }
        return value
    }

    func verificationCode() throws -> ContactVerification {
        var buffer = Data(count: ContactVerification.capacity)
        defer { buffer.resetBytes(in: 0..<buffer.count) }
        let size = try call(["op": "security_code"], output: &buffer)
        return try ContactVerification(buffer: buffer, size: size)
    }

    func openTimed(_ id: XauHistory.Message.RowID, timer: ConversationTimed,
                   permit: ConversationTimed.ReadPermit) throws -> ConversationTimed.Opened {
        var bytes = Data(count: ConversationTimed.limit)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        try permit.check()
        let size = try call(ConversationTimed.request(id), output: &bytes)
        return try timer.decode(bytes, size: size)
    }

    func snapshot(reusing photo: ContactPhoto? = nil) throws -> PairedSnapshot {
        let snapshot = try PairedSnapshot.read(reusing: photo) { bytes in
            try call(["op": "snapshot_sized"], output: &bytes)
        }
        try scope.finishCreation()
        return snapshot
    }
}
