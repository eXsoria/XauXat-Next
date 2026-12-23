import XCTest
import Security
import UIKit
@testable import XauXatNext

final class PairedConversationTests: XCTestCase {
    func testProfileSelectionRequiresPositiveEvidenceForEverySlot() {
        let id = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        for stage: PairedConversation.Stage in [.unavailable, .uncertain, .opening, .locked, .missing] {
            XCTAssertEqual(stage.profileDestination(verifiedEmpty: true, identity: id, accepts: true), .unresolved)
            XCTAssertEqual(stage.profileDestination(verifiedEmpty: false, identity: nil, accepts: false), .unresolved)
        }
        let unopened = PairedConversation.Stage.permission
        XCTAssertEqual(unopened.profileDestination(verifiedEmpty: false, identity: nil, accepts: false), .unresolved)
        XCTAssertEqual(unopened.profileDestination(verifiedEmpty: true, identity: nil, accepts: false), .excluded)
        let ready = PairedConversation.Stage.ready
        XCTAssertEqual(ready.profileDestination(verifiedEmpty: false, identity: nil, accepts: true), .unresolved)
        XCTAssertEqual(ready.profileDestination(verifiedEmpty: false, identity: id, accepts: false), .excluded)
        XCTAssertEqual(ready.profileDestination(verifiedEmpty: false, identity: id, accepts: true), .contact(id))
    }

    private func access(enabled: Bool = true,
                        source: String = "https://github.com/eXsoria/XauXat-Next/tree/0123456789abcdef0123456789abcdef01234567",
                        duplicate: Bool = false, release: String = "2.0", build: String = "1",
                        extra: [String: Any] = [:], paddedTo length: Int = 0) throws -> PairedAccess? {
        let rules: [String: String] = ["version": "2.0", "build": "1", "source": source,
                                      "terms": "https://simplex.chat/privacy/"]
        let hosts: [[String: Any]] = ["a", duplicate ? "a" : "b"].enumerated().map { index, letter in
            ["onion": String(repeating: letter, count: 56) + ".onion", "port": 5223,
             "pin": Data(repeating: UInt8(index + 1), count: 32).base64EncodedString(),
             "password": "fixture-only"]
        }
        var fields = extra
        fields["enabled"] = enabled
        fields["routers"] = hosts
        var config = try JSONSerialization.data(withJSONObject: fields)
        if length > config.count {
            config = Data(repeating: 32, count: length - config.count) + config
        }
        let policy = try JSONEncoder().encode(rules)
        return PairedAccess(config: config, policy: policy, version: release, build: build)
    }

    func testPolicyMustMatchThisExactBuild() throws {
        XCTAssertNotNil(try access())
        XCTAssertNil(try access(enabled: false))
        XCTAssertNil(try access(source: "http://example.invalid/unsafe"))
        XCTAssertNil(try access(source: "file:///private/anything"))
        XCTAssertNil(try access(release: "1.9"))
        XCTAssertNil(try access(build: "2"))
        XCTAssertNil(try access(duplicate: true))
    }

    func testSourcesRequireAnExactPublicRevision() throws {
        let prefix = "https://github.com/eXsoria/XauXat-Next/tree/"
        let sha = String(repeating: "a", count: 40)
        XCTAssertEqual(try access(source: prefix + sha)?.source.absoluteString, prefix + sha)
        let invalidRevisions: [String] = [
            "main", sha.uppercased(), String(sha.dropLast()), sha + "f", sha + "?ref=main",
            sha + "#note", String(repeating: "z", count: 40)
        ]
        for invalid in invalidRevisions {
            XCTAssertNil(try access(source: prefix + invalid))
        }
        XCTAssertNil(try access(source: "https://github.com/other/XauXat-Next/tree/" + sha))
    }

    func testUnknownPresetDisplaysOnlyHostAndPort() throws {
        let policy = try XCTUnwrap(access())
        XCTAssertNil(policy.operatorName)
        XCTAssertEqual(policy.destinations, ["a", "b"].map { String(repeating: $0, count: 56) + ".onion:5223" })
    }

    func testFileServersAreOptionalAndIncludedInConsent() throws {
        let onion = String(repeating: "c", count: 56) + ".onion"
        let file: [String: Any] = ["onion": onion, "port": 443, "host": "files.example.invalid",
                                   "pin": Data(repeating: 3, count: 32).base64EncodedString()]
        XCTAssertFalse(try XCTUnwrap(access()).fileTransfersEnabled)
        XCTAssertFalse(try XCTUnwrap(access(extra: ["xftp": []])).fileTransfersEnabled)
        let policy = try XCTUnwrap(access(extra: ["xftp": [file]]))
        XCTAssertTrue(policy.fileTransfersEnabled)
        XCTAssertEqual(policy.destinations.last, onion + ":443")
        XCTAssertNotEqual(policy.config, try XCTUnwrap(access()).config)
        XCTAssertNil(try access(extra: ["xftp": [file, file]]))
        XCTAssertNil(try access(extra: ["xftp": NSNull()]))
    }

    func testSessionAccountOnlyEntersNativeOpeningAndPreservesOperatorBytes() throws {
        let account = try XCTUnwrap(UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        let policy = try XCTUnwrap(access())
        let original = policy.config
        let issued = try policy.sessionConfig(owner: account)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: issued) as? [String: Any])
        XCTAssertEqual(fields["local_owner"] as? String, "AAECAwQFBgcICQoLDA0ODw==")
        XCTAssertNil(fields["group_root"])
        let root = try policy.sessionConfig(owner: account, groupCatalogue: true)
        let catalogue = try XCTUnwrap(JSONSerialization.jsonObject(with: root) as? [String: Any])
        XCTAssertEqual(catalogue["group_root"] as? Bool, true)
        XCTAssertEqual(catalogue["local_owner"] as? String, fields["local_owner"] as? String)
        XCTAssertTrue(issued.suffix(original.count - 1).elementsEqual(original.dropFirst()))
        XCTAssertEqual(try policy.sessionConfig(owner: account), issued)
        XCTAssertNotEqual(try policy.sessionConfig(owner: UUID()), issued)
        XCTAssertEqual(policy.config, original)
        let empty = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
        XCTAssertThrowsError(try policy.sessionConfig(owner: empty))
    }

    func testBuildCannotChooseLocalAccountOrSessionType() throws {
        for key in ["local_owner", "group_root"] {
            XCTAssertNil(try access(extra: [key: NSNull()]))
            XCTAssertNil(try access(extra: [key: false]))
            XCTAssertNil(try access(extra: [key: "AAECAwQFBgcICQoLDA0ODw=="]))
        }
        let limit = 65_536 - 64
        let policy = try XCTUnwrap(access(paddedTo: limit))
        let bytes = try policy.sessionConfig(owner: UUID())
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertLessThanOrEqual(bytes.count, 65_536)
        XCTAssertNil(try access(paddedTo: limit + 1))
    }

    @MainActor
    func testNoOpeningWithoutAgeConfirmationAndConsent() async throws {
        let model = PairedConversation(access: try XCTUnwrap(access()))
        XCTAssertFalse(model.ageConfirmed)
        await model.agree()
        XCTAssertEqual(model.stage, .permission)
        model.ageConfirmed = true
        await model.reopen()
        model.startTor()
        XCTAssertEqual(model.stage, .permission)
        XCTAssertFalse(model.connected)
        model.closeSheet()
        XCTAssertFalse(model.ageConfirmed)
        await model.agree()
        XCTAssertEqual(model.stage, .permission)
    }

    func testLargeSnapshotChecksEachDirectionIndependently() throws {
        func read(incoming: Int, outgoing: Int) throws -> PairedSnapshot {
            func rows(_ count: Int, state: UInt8) -> [[String: Any]] {
                (0..<count).map { index in
                    var id = Data(repeating: 0, count: 16)
                    id[0] = UInt8(truncatingIfNeeded: index)
                    id[1] = UInt8(index >> 8)
                    return ["id": id.base64EncodedString(), "state": state, "text": "Olá"]
                }
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "active", "link": "", "name": "Pessoa",
                "rows": rows(incoming, state: 0) + rows(outgoing, state: 6)
            ])
            return try PairedSnapshot(data: data)
        }
        XCTAssertEqual(try read(incoming: 256, outgoing: 256).rows.count, 512)
        let full = try read(incoming: 1024, outgoing: 1024)
        XCTAssertEqual(full.rows.count, 2048)
        XCTAssertNotEqual(full.rows[0].rowID, full.rows[1024].rowID)
        XCTAssertThrowsError(try read(incoming: 1025, outgoing: 0))
        XCTAssertThrowsError(try read(incoming: 0, outgoing: 1025))
        XCTAssertThrowsError(try read(incoming: 1025, outgoing: 1024))
    }

    func testOnlyExpectedPhasesAndRowsBecomeVisible() throws {
        let identifier = Data(repeating: 3, count: 16).base64EncodedString()
        func decode(_ phase: String, _ states: [UInt8], link: String = "") throws -> PairedSnapshot {
            let rows: [[String: Any]] = states.map { state in
                ["id": identifier, "text": "Olá", "state": state]
            }
            let raw = try JSONSerialization.data(withJSONObject: [
                "phase": phase, "link": link, "name": "Pessoa", "rows": rows
            ])
            return try PairedSnapshot(data: raw)
        }
        let snapshot = try decode("active", [0, 6])
        XCTAssertEqual(snapshot.rows.map(\.state), [.received, .delivered])
        XCTAssertNotEqual(snapshot.rows.first?.rowID, snapshot.rows.last?.rowID)
        XCTAssertThrowsError(try decode("active", [1, 6]))
        XCTAssertThrowsError(try decode("active", [255]))
        XCTAssertThrowsError(try decode("consent", [0]))
        XCTAssertThrowsError(try decode("inviting", []))
        XCTAssertThrowsError(try decode("active", [], link: "simplex:/invitation#/"))
        XCTAssertThrowsError(try decode("unknown", []))
    }

    func testSnapshotReaderUsesNewestCompleteViewAfterConcurrentChange() throws {
        let data = Data(#"{"phase":"active","name":"Ana","link":"","rows":[]}"#.utf8)
        var sizes: [Int] = []
        let result = try PairedSnapshot.read { bytes in
            sizes.append(bytes.count)
            if sizes.count < 3 { return Int64(bytes.count + 1) }
            bytes.replaceSubrange(0..<data.count, with: data)
            return Int64(data.count)
        }
        XCTAssertEqual(sizes, [65_536, 131_072, 262_144])
        XCTAssertEqual(result.name, "Ana")
        XCTAssertTrue(result.rows.isEmpty)
    }

    func testSnapshotReaderStopsOnInvalidSizeOrClosedHandle() {
        for size: Int64 in [0, -1, 16_777_217, .max] {
            var calls = 0
            XCTAssertThrowsError(try PairedSnapshot.read { _ in
                calls += 1
                return size
            }) { error in
                XCTAssertEqual(error as? PairedFailure, size <= 0 ? .invalid : .full)
            }
            XCTAssertEqual(calls, 1)
        }
        var calls = 0
        XCTAssertThrowsError(try PairedSnapshot.read { _ in
            calls += 1
            if calls == 1 { return 100_000 }
            throw PairedFailure.closed
        }) { error in
            XCTAssertEqual(error as? PairedFailure, .closed)
        }
        XCTAssertEqual(calls, 2)
    }

    func testNamingLimits() {
        XCTAssertTrue(PairedConversation.validName("João"))
        XCTAssertFalse(PairedConversation.validName(" "))
        XCTAssertFalse(PairedConversation.validName("Olá\nPessoa"))
        XCTAssertTrue(PairedConversation.validName(String(repeating: "客", count: 45)))
        XCTAssertTrue(PairedConversation.validName(String(repeating: "🦊", count: 50)))
        XCTAssertFalse(PairedConversation.validName(String(repeating: "客", count: 51)))
        XCTAssertTrue(PairedConversation.validName(String(repeating: "🇵🇹", count: 25)))
        XCTAssertFalse(PairedConversation.validName(String(repeating: "🇵🇹", count: 26)))
        XCTAssertTrue(PairedConversation.validName(String(repeating: "a", count: 128)))
        XCTAssertFalse(PairedConversation.validName(String(repeating: "a", count: 129)))
        XCTAssertFalse(PairedConversation.validName("A\u{202E}B"))
        XCTAssertFalse(PairedConversation.validName(" Nome"))
        XCTAssertTrue(PairedConversation.validName(String(repeating: "🇵🇹", count: 17)))
    }

    private func pendingSnapshot(_ phase: String, pending: Bool?) throws -> PairedSnapshot {
        var wire: [String: Any] = [
            "phase": phase, "rows": [], "name": "",
            "link": phase == "inviting" ? "simplex:/invitation#/fixture" : ""
        ]
        if let pending { wire["confirmation_pending"] = pending }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    func testInvitationWaitsOnlyAfterServerAcceptance() throws {
        let sending = try pendingSnapshot("joining", pending: true)
        let waiting = try pendingSnapshot("joining", pending: false)
        let unknown = try pendingSnapshot("joining", pending: nil)

        XCTAssertEqual(sending.joiningTitle, "A enviar pedido…")
        XCTAssertEqual(waiting.joiningTitle, "A aguardar confirmação")
        XCTAssertEqual(unknown.joiningTitle, "A estabelecer ligação…")
        XCTAssertTrue(sending.acceptsFlush)
        XCTAssertTrue(unknown.acceptsFlush)
        XCTAssertFalse(waiting.acceptsFlush)
        XCTAssertTrue(try pendingSnapshot("active", pending: true).acceptsFlush)
        XCTAssertTrue(try pendingSnapshot("active", pending: false).acceptsFlush)
        var check = InvitationCheck()
        XCTAssertFalse(check.begin(nil))
        XCTAssertFalse(check.begin(sending))
        XCTAssertFalse(check.begin(unknown))
        for phase in ["active", "consent", "invalidated"] {
            XCTAssertFalse(check.begin(try pendingSnapshot(phase, pending: false)))
        }
        XCTAssertTrue(check.begin(try pendingSnapshot("inviting", pending: false)))
    }

    func testManualInvitationCheckOnlyRenewsTheSecondSubscriptionOnce() throws {
        let subscribers = TorSubscribers()
        let first = UUID(), second = UUID()
        let route = TorRoute(path: .wifi, port: 49000)
        var firstRoutes: [TorRoute?] = [], secondRoutes: [TorRoute?] = []
        subscribers.subscribe(first) { firstRoutes.append($0) }
        subscribers.subscribe(second) { secondRoutes.append($0) }
        subscribers.publish(route)
        let waiting = try pendingSnapshot("joining", pending: false)
        var check = InvitationCheck()
        for _ in 0..<3 where check.begin(waiting) {
            subscribers.replay(second)
        }
        XCTAssertEqual(firstRoutes, [nil, route])
        XCTAssertEqual(secondRoutes, [nil, route, route])
        XCTAssertFalse(check.finishPoll(startedAfterRequest: false))
        XCTAssertTrue(check.inProgress)
        XCTAssertFalse(check.begin(waiting))
        XCTAssertTrue(check.finishPoll(startedAfterRequest: true))
        XCTAssertFalse(check.inProgress)
        subscribers.publish(nil)
        subscribers.replay(second)
        XCTAssertEqual(secondRoutes, [nil, route, route, nil])
    }

    @MainActor
    func testUnconfiguredCannotConnectAndLockClearsSensitiveInput() async {
        let model = PairedConversation(access: nil)
        model.ageConfirmed = true
        await model.agree()
        XCTAssertEqual(model.stage, .permission)
        XCTAssertFalse(model.connected)
        model.draft = "uma mensagem"
        model.name = "um nome"
        model.invitation = "um link"
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertTrue(model.name.isEmpty)
        XCTAssertTrue(model.invitation.isEmpty)
        XCTAssertNil(model.snapshot)
    }

    func testDistinctIdentityAndAbandonmentCannotReplaceTheWrongScope() async throws {
        let account = UUID().uuidString
        let live = LocalThreadSlot(account: account, paired: true)
        let local = LocalThreadSlot(account: account)
        defer {
            SecItemDelete(live.query as CFDictionary)
            SecItemDelete(local.query as CFDictionary)
        }
        let first = try await live.resolve()
        let other = try await local.resolve()
        XCTAssertNotEqual(first, other)
        let next = try await live.abandonInvitation(first)
        XCTAssertNotEqual(first, next)
        do {
            _ = try await live.abandonInvitation(first)
            XCTFail("An outdated confirmation must not rotate the current pair")
        } catch {}
        let entries = try await live.entries()
        XCTAssertEqual(entries, [next, first])
        let localEntries = try await local.entries()
        XCTAssertEqual(localEntries, [other])
    }

    func testProfileContactSlotsReopenSeparatelyAndPreservePrimary() async throws {
        let id = UUID()
        let slots = (0..<XauContactSlots.count).map { XauContactSlots.slot(profile: id, position: $0) }
        let otherProfile = XauContactSlots.slot(profile: UUID(), position: 0)
        defer { slots.forEach { SecItemDelete($0.query as CFDictionary) } }
        let legacy = LocalThreadSlot(account: "profile-\(id.uuidString)", paired: true)
        let primary = try await legacy.resolve()
        let restored = try await slots[0].resolve()
        XCTAssertEqual(primary, restored)
        _ = try await slots[7].resolve()
        let last = try await slots[63].resolve()
        let scope = HistoryScope(environment: last.environment, profile: last.profile,
                                 conversation: last.conversation, paired: true)
        let directory = try scope.prepareDirectory(creating: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Even a directory without a matching key belongs to recovery.
        // New addresses without a directory are still available on demand.
        let known = await XauContactSlots.positions(profile: id)
        XCTAssertEqual(known, [63])
        var identities = Set<DirectIdentity>()
        for (index, slot) in slots.enumerated() {
            let exists = try await slot.hasStoredIdentity()
            XCTAssertEqual(exists, [0, 7, 63].contains(index))
            let identity = try await slot.resolve()
            XCTAssertTrue(identities.insert(identity).inserted)
            let reopened = try await XauContactSlots.slot(profile: id, position: index).resolve()
            XCTAssertEqual(identity, reopened)
        }
        let absent = try await otherProfile.hasStoredIdentity()
        XCTAssertFalse(absent)
        let second = try await slots[1].resolve()
        _ = try await slots[1].abandonInvitation(second)
        let unchanged = try await slots[0].resolve()
        XCTAssertEqual(unchanged, primary)
    }

    @MainActor
    func testClosingOneComposerKeepsOtherDraftPrivate() {
        let profile = UUID()
        let a = PairedConversation(access: nil)
        let b = PairedConversation(access: nil)
        a.bind(to: profile, position: 0)
        b.bind(to: profile, position: 1)
        XCTAssertNotEqual(a.subscriptionID, b.subscriptionID)
        a.draft = "A"
        b.draft = "B"
        a.lock()
        XCTAssertTrue(a.draft.isEmpty)
        XCTAssertEqual(b.draft, "B")
        b.lock()
        XCTAssertTrue(b.draft.isEmpty)
    }

    func testSelfInviteIsNotAnotherContact() throws {
        let own = "simplex:/invitation#/?v=8&smp=smp%3A%2F%2Fpin%3D%40server.invalid%3A5223%2Fa%23%2F%3Fv%3D4&e2e=test"
        let alias = "https://simplex.chat/invitation#/?smp=smp%3A%2F%2Fpin%40SERVER.invalid%2Fa%2F%23%2F%3Fv%3D4&v=8"
        let other = own.replacingOccurrences(of: "%2Fa%", with: "%2Fb%")
        XCTAssertTrue(XauContactSlots.owns(own, pending: [other, own]))
        XCTAssertTrue(XauContactSlots.owns(alias, pending: [own]))
        XCTAssertFalse(XauContactSlots.owns(other, pending: [own]))
        XCTAssertFalse(XauContactSlots.owns(own.replacingOccurrences(of: "pin%", with: "other%"), pending: [own]))
        XCTAssertFalse(XauContactSlots.owns(own, pending: []))
    }

    @MainActor
    func testLocalNumbersSurviveReorderingAndRelaunch() {
        let profile = UUID()
        func contact(_ index: Int) -> PairedConversation {
            let chat = PairedConversation(access: nil)
            chat.bind(to: profile, position: index)
            chat.name = "Alex"
            return chat
        }
        let first = contact(0)
        let second = contact(1)
        XCTAssertEqual([second, first].map { $0.localNumber }, [2, 1])
        XCTAssertEqual(contact(0).localNumber, first.localNumber)
        XCTAssertEqual(contact(1).localNumber, second.localNumber)
    }

    func testRealBridgeCannotCreateQueueWithoutVerifiedRoute() throws {
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: true)
        let local = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation)
        let path = try scope.directory()
        XCTAssertNotEqual(path, try local.directory())
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? FileManager.default.removeItem(at: path)
        }
        let policy = try XCTUnwrap(access())
        let account = UUID()
        let engine = try PairedEngine(identity: identity, owner: account, access: policy)
        defer { engine.close() }
        XCTAssertThrowsError(try PairedEngine(identity: identity, owner: UUID(), access: policy)) { error in
            XCTAssertEqual(error as? PairedFailure, .refused)
        }
        XCTAssertThrowsError(try PairedEngine(identity: identity, owner: account, access: policy)) { error in
            XCTAssertEqual(error as? PairedFailure, .full)
        }
        XCTAssertFalse(engine.existing)
        XCTAssertFalse(engine.route(nil))
        XCTAssertThrowsError(try engine.perform(["op": "invite"])) { error in
            XCTAssertEqual(error as? PairedFailure, .blocked)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.appendingPathComponent("current").path))
        XCTAssertThrowsError(try local.loadKey())
    }
}
