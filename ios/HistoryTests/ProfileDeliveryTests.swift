import XCTest
@testable import XauXatNext

final class ProfileDeliveryTests: XCTestCase {
    private let owner = UUID(), session = UUID()
    private let first = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
    private let second = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
    private typealias Command = [String: String]

    private func edit(from: String = "Ana", to: String = "Eva", recipients: Set<DirectIdentity>? = nil,
                      publication: ProfilePublication? = nil, confirmPhoto: Bool = false) -> ProfileEdit {
        ProfileEdit(session: session, account: owner, previousName: from,
                    current: publication ?? .init(account: owner, name: from, photo: nil),
                    name: to, photo: nil, recipients: recipients ?? [first], removeUnreadable: false,
                    confirmPhotoAgain: confirmPhoto)
    }

    private func reopen(_ state: ProfileDelivery) throws -> ProfileDelivery {
        try JSONDecoder().decode(ProfileDelivery.self, from: JSONEncoder().encode(state))
    }

    private func snapshot(_ phase: String, privateProfile: Bool = false, legacy: Bool = false,
                          pending: Bool? = false) throws -> PairedSnapshot {
        var wire: [String: Any] = ["name": "Contacto", "rows": [], "phase": phase,
                                   "link": phase == "inviting" ? "simplex:/invitation#test" : ""]
        if privateProfile { wire["profile_private"] = true }
        if legacy { wire["name_confirmation_required"] = true }
        if let pending { wire["confirmation_pending"] = pending }
        if phase == "blocked" { wire["revocation_pending"] = false }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    func testNamesUseTheExactWireLimitsAndRequireLegacyControlRepair() throws {
        for allowed in ["Ana Maria", "👩‍🎤", String(repeating: "a", count: 128),
                        String(repeating: "🦊", count: 50)] {
            XCTAssertTrue(ProfileName.valid(allowed))
        }
        for invalid in ["", " nome", "nome ", "a\nb", "a\u{202E}b", "a\u{2069}b",
                        String(repeating: "a", count: 129), String(repeating: "🦊", count: 51)] {
            XCTAssertFalse(ProfileName.valid(invalid))
            XCTAssertFalse(ProfileName.valid(invalid, legacy: true))
        }
        XCTAssertEqual(ProfileName.editing("  Ana "), "Ana")
        for scalar in ["\u{061C}", "\u{200E}", "\u{200F}", "\u{2028}", "\u{2029}"] {
            let old = "Ana\(scalar)Maria"
            XCTAssertTrue(ProfileName.valid(old, legacy: true))
            XCTAssertFalse(ProfileName.valid(old))
            XCTAssertFalse(ProfileName.valid(ProfileName.editing("Ana\(scalar)")))
            XCTAssertFalse(edit(from: old, to: old, confirmPhoto: true).valid)
            XCTAssertEqual(ProfileName.singleLine(old), "Ana\u{FFFD}Maria")
            XCTAssertTrue(edit(from: old).valid)
            let notice = ProfilePublication.disclosure(for: ["name": old], accepting: false)
            XCTAssertFalse(notice.contains(old))
            XCTAssertTrue(notice.contains("Definições"))
        }
    }

    func testPrivateProfilesAndUnresolvedConsentNeverAuthorizeAccountUpdates() throws {
        for phase in ["consent", "inviting", "invalidated", "blocked"] {
            let value = try snapshot(phase)
            XCTAssertFalse(value.acceptsAccountProfile)
            XCTAssertFalse(value.readyForProfileUpdate)
            XCTAssertThrowsError(try snapshot(phase, privateProfile: true))
            XCTAssertThrowsError(try snapshot(phase, legacy: true))
        }
        for phase in ["joining", "active"] {
            let secret = try snapshot(phase, privateProfile: true)
            XCTAssertFalse(secret.acceptsAccountProfile)
            XCTAssertFalse(secret.readyForProfileUpdate)
            XCTAssertThrowsError(try snapshot(phase, privateProfile: true, legacy: true))
        }
        XCTAssertTrue(try snapshot("joining").acceptsAccountProfile)
        XCTAssertFalse(try snapshot("joining").readyForProfileUpdate)
        XCTAssertFalse(try snapshot("active", pending: true).readyForProfileUpdate)
        XCTAssertFalse(try snapshot("active", pending: nil).readyForProfileUpdate)
        XCTAssertTrue(try snapshot("active", legacy: true).readyForProfileUpdate)
        XCTAssertTrue(try snapshot("active").readyForProfileUpdate)
    }

    func testConfirmationIsBoundToCurrentAccountGenerationChoiceAndExactDestinations() throws {
        let selection = edit()
        XCTAssertTrue(selection.disclosure.contains("Eva"))
        XCTAssertTrue(selection.authorized(session: session, owner: owner, previous: "Ana",
                                             publication: selection.current, destinations: [first]))
        for (generation, account, name, contacts) in [
            (UUID(), owner, "Ana", [first]), (session, UUID(), "Ana", [first]),
            (session, owner, "Eva", [first]), (session, owner, "Ana", [second]),
            (session, owner, "Ana", [first, second])
        ] {
            XCTAssertFalse(selection.authorized(session: generation, owner: account, previous: name,
                                                 publication: selection.current, destinations: Set(contacts)))
        }
        XCTAssertFalse(selection.authorized(session: session, owner: owner, previous: "Ana",
                                              publication: selection.current, destinations: nil))
        let newer = ProfilePublication(account: owner, name: "Ana", photo: nil, revision: UUID())
        XCTAssertFalse(selection.matches(newer))
        XCTAssertFalse(edit(to: "Ana").valid)
        XCTAssertThrowsError(try ProfileDelivery(edit(to: "Ana"), replacing: nil))
    }

    func testCanonicallyEquivalentPrivateNameCannotInheritAccountSharingOrApproval() throws {
        let a = "é", b = "e\u{301}"
        XCTAssertFalse(ProfileName.same(a, b))
        let account = ProfilePublication(account: owner, name: a, photo: nil)
        let privateFields = ProfilePublication.pairing(name: b, account: owner, profile: account)
        XCTAssertEqual(privateFields["sharing"], "private")
        XCTAssertFalse(ProfilePublication.authorized(["name": a], approved: ["name": b]))
        var state = try ProfileDelivery(edit(from: a, to: b), replacing: nil)
        let result = try state.advance(identity: first, legacy: false, perform: { command in
            XCTAssertTrue(ProfileName.same(command["name"] ?? "", b))
            XCTAssertTrue(ProfileName.same(command["expected"] ?? "", a))
        }, checkpoint: { _ in })
        XCTAssertEqual(result, .complete)
        XCTAssertTrue(state.destinations.isEmpty)
    }

    func testReopeningRetriesOnlyTheRemainingDestinationsAndOnlyAfterAnEdit() throws {
        let old = ProfilePublication(account: owner, name: "Ana", photo: nil)
        XCTAssertNil(old.revision)
        XCTAssertTrue(old.destinations.isEmpty)
        var state = try ProfileDelivery(edit(recipients: [first, second]), replacing: nil)
        let other = DirectIdentity(environment: first.environment, profile: first.profile, conversation: UUID())
        XCTAssertThrowsError(try state.publication(for: UUID()))
        var commands: [Command] = []
        func step(_ identity: DirectIdentity) throws {
            _ = try state.advance(identity: identity, legacy: false, perform: { commands.append($0) },
                                  checkpoint: { _ in })
            state = try reopen(state)
        }
        try step(other)
        XCTAssertTrue(commands.isEmpty)
        try step(first)
        XCTAssertEqual(try state.publication(for: owner).destinations, [second])
        try step(first)
        XCTAssertEqual(commands, [["op": "publish_name", "name": "Eva", "expected": "Ana"]])
        try step(second)
        try step(second)
        XCTAssertEqual(commands.count, 2)
        XCTAssertTrue(state.destinations.isEmpty)
        XCTAssertEqual(try state.publication(for: owner).name, "Eva")
    }

    func testLegacyPhotoConfirmationRequiresANewSnapshotBeforeSendingAndCannotRepeatTheImage() throws {
        var state = try ProfileDelivery(edit(confirmPhoto: true), replacing: nil)
        var commands: [Command] = []
        func step(legacy: Bool) throws -> ProfileDelivery.Outcome {
            try state.advance(identity: first, legacy: legacy, perform: { commands.append($0) },
                              checkpoint: { _ in })
        }
        XCTAssertEqual(try step(legacy: true), .refresh)
        XCTAssertEqual(commands, [["op": "publish_name", "expected": "Ana", "name": "Ana"]])
        state = try reopen(state)
        XCTAssertEqual(try step(legacy: false), .more)
        XCTAssertEqual(commands.last, ["op": "profile", "name": "Ana"])
        state = try reopen(state)
        XCTAssertEqual(try step(legacy: false), .complete)
        XCTAssertEqual(commands.last, ["op": "publish_name", "expected": "Ana", "name": "Eva"])
        XCTAssertEqual(try step(legacy: false), .complete)
        XCTAssertEqual(commands.count, 3)
    }

    func testLegacyInvalidNameMustBeCorrectedBeforeAPhotoChange() throws {
        let old = "Ana\u{2028}Maria"
        var state = try ProfileDelivery(edit(from: old, confirmPhoto: true), replacing: nil)
        var commands: [Command] = []
        XCTAssertEqual(try state.advance(identity: first, legacy: true, perform: { commands.append($0) },
                                         checkpoint: { _ in }), .more)
        XCTAssertEqual(commands, [["op": "publish_name", "expected": old, "name": "Eva"]])
        XCTAssertEqual(try state.advance(identity: first, legacy: false, perform: { commands.append($0) },
                                         checkpoint: { _ in }), .complete)
        XCTAssertEqual(commands.last, ["op": "profile", "name": "Eva"])
    }

    func testSupersedingBeforeAndAfterACrashDoesNotPublishAnAbandonedName() throws {
        for committed in [false, true] {
            var firstEdit = try ProfileDelivery(edit(), replacing: nil)
            var checkpoint = firstEdit
            XCTAssertThrowsError(try firstEdit.advance(identity: first, legacy: false, perform: { _ in
                throw PairedFailure.uncertain
            }, checkpoint: { checkpoint = $0 }))
            let pending = try reopen(checkpoint)
            let final = edit(from: "Eva", to: "Lia", publication: try pending.publication(for: owner))
            var state = try ProfileDelivery(final, replacing: pending)
            var packets: [Command] = []
            let expected = committed ? "Eva" : "Ana"
            _ = try state.advance(identity: first, legacy: false, perform: { command in
                // Compare without staging any x.info. Never retry Eva as an edit.
                XCTAssertEqual(command, ["op": "publish_name", "name": "Eva", "expected": "Eva"])
                if !committed { throw PairedFailure.invalid }
            }, checkpoint: { _ in })
            state = try reopen(state)
            _ = try state.advance(identity: first, legacy: false, perform: { packets.append($0) },
                                  checkpoint: { _ in })
            XCTAssertEqual(packets, [["op": "publish_name", "expected": expected, "name": "Lia"]])
            XCTAssertTrue(state.destinations.isEmpty)
        }
    }

    func testUnconfirmedLegacyNameIsNeverSeededFromAnInterruptedSupersededAttempt() throws {
        var old = try ProfileDelivery(edit(), replacing: nil)
        var saved = old
        XCTAssertThrowsError(try old.advance(identity: first, legacy: true, perform: { _ in
            throw PairedFailure.full
        }, checkpoint: { saved = $0 }))
        var current = try ProfileDelivery(edit(from: "Eva", to: "Lia",
                                               publication: try saved.publication(for: owner)), replacing: saved)
        var commands: [Command] = []
        for _ in 0..<2 {
            _ = try current.advance(identity: first, legacy: true, perform: { commands.append($0) },
                                    checkpoint: { _ in })
        }
        XCTAssertEqual(commands, [["op": "publish_name", "expected": "Ana", "name": "Lia"]])
    }

    func testCheckpointFailureCannotDispatchAnUnrecoverableEdit() throws {
        var pending = try ProfileDelivery(edit(), replacing: nil)
        var dispatched = false
        XCTAssertThrowsError(try pending.advance(identity: first, legacy: false, perform: { _ in
            dispatched = true
        }, checkpoint: { _ in throw PairedFailure.unavailable }))
        XCTAssertFalse(dispatched)
    }

    func testRetiringAnIdentityRemovesItsUnfinishedRenameAcrossReopening() throws {
        var state = try ProfileDelivery(edit(recipients: [first, second]), replacing: nil)
        state.discard([first])
        state = try reopen(state)
        XCTAssertEqual(state.destinations, [second])
        _ = try state.advance(identity: first, legacy: false, perform: { _ in XCTFail("Retired identity") },
                              checkpoint: { _ in XCTFail("Unnecessary write") })
        XCTAssertEqual(try state.publication(for: owner).destinations, [second])
    }

    func testUnavailableSlotCannotReplacePendingConsentEvenAfterPreparingAnEdit() throws {
        let pending = try reopen(ProfileDelivery(edit(), replacing: nil))
        let current = try pending.publication(for: owner)
        let interrupted = ProfileDestination.resolve([.excluded, .unresolved])
        XCTAssertNil(interrupted)
        let proposed = edit(from: "Eva", to: "Zoe", publication: current)
        XCTAssertFalse(proposed.authorized(session: session, owner: owner, previous: "Eva",
                                           publication: current, destinations: interrupted))
        let resolved = ProfileDestination.resolve([.contact(first), .excluded])
        XCTAssertTrue(proposed.authorized(session: session, owner: owner, previous: "Eva",
                                          publication: current, destinations: resolved))
        XCTAssertEqual(ProfileDestination.resolve([.excluded]), [])
        XCTAssertNil(ProfileDestination.resolve([.contact(first), .unresolved]))
        let restored = try reopen(pending)
        let latest = edit(from: "Eva", to: "Alice", publication: try restored.publication(for: owner))
        var state = try ProfileDelivery(latest, replacing: restored)
        var requests: [Command] = []
        _ = try state.advance(identity: first, legacy: false, perform: { requests.append($0) },
                              checkpoint: { _ in })
        XCTAssertEqual(requests, [["op": "publish_name", "expected": "Ana", "name": "Alice"]])
    }

    private func recovered(name: String, recipients: Set<DirectIdentity>? = nil) throws -> ProfileDelivery {
        let decision = ProfileEdit(session: session, account: owner, previousName: "Ana", current: nil,
                                   name: name, photo: nil, recipients: recipients ?? [first],
                                   removeUnreadable: true, confirmPhotoAgain: false)
        return try ProfileDelivery(decision, replacing: nil)
    }

    func testUnreadableProfileUsesLocallyVerifiedNameForPhotoRemovalAfterRestart() throws {
        var state = try recovered(name: "Eva")
        var requests: [Command] = []
        func step() throws -> ProfileDelivery.Outcome {
            try state.advance(identity: first, legacy: false, perform: { command in
                requests.append(command)
                guard command["name"] == "Eva" else { throw PairedFailure.invalid }
            }, checkpoint: { _ in })
        }
        XCTAssertEqual(try step(), .more)
        XCTAssertEqual(requests, [["op": "publish_name", "name": "Eva", "expected": "Eva"]])
        state = try reopen(state)
        XCTAssertEqual(try step(), .complete)
        XCTAssertEqual(requests.last, ["op": "profile", "name": "Eva"])
        state = try reopen(state)
        XCTAssertEqual(try step(), .complete)
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(state.destinations.isEmpty)
    }

    func testOlderPendingRecoveryCanRepairAStaleExpectedNameWithoutRepeatingRefusals() throws {
        var state = try ProfileDelivery(edit(confirmPhoto: true), replacing: nil)
        var requests: [Command] = []
        for _ in 0..<4 {
            _ = try state.advance(identity: first, legacy: false, perform: { command in
                requests.append(command)
                guard command["name"] == "Eva" else { throw PairedFailure.invalid }
            }, checkpoint: { _ in })
            state = try reopen(state)
        }
        XCTAssertEqual(requests, [["op": "profile", "name": "Ana"],
                                  ["op": "publish_name", "expected": "Eva", "name": "Eva"],
                                  ["op": "profile", "name": "Eva"]])
        XCTAssertTrue(state.destinations.isEmpty)
    }

    func testUnknownSharedNameRequiresExplicitPreviousNameOnlyForAffectedDestinations() throws {
        var state = try recovered(name: "Zoe", recipients: [first, second])
        var calls: [Command] = []
        let refused = try state.advance(identity: first, legacy: false, perform: { command in
            calls.append(command)
            throw PairedFailure.invalid
        }, checkpoint: { _ in })
        XCTAssertEqual(refused, .previousName)
        XCTAssertEqual(calls, [["op": "publish_name", "name": "Zoe", "expected": "Zoe"]])
        state = try reopen(state)
        let waiting = try state.advance(identity: first, legacy: false,
                                        perform: { _ in XCTFail("No consent to retry") },
                                        checkpoint: { _ in XCTFail("No state change") })
        XCTAssertEqual(waiting, .previousName)
        for _ in 0..<2 {
            _ = try state.advance(identity: second, legacy: false, perform: { command in
                XCTAssertEqual(command["name"], "Zoe")
            }, checkpoint: { _ in })
        }
        let loaded = try state.publication(for: owner)
        XCTAssertEqual(loaded.awaitingPreviousName, [first])
        var explicit = edit(from: "Zoe", to: "Zoe", recipients: [first, second], publication: loaded)
        XCTAssertFalse(explicit.valid)
        explicit.previousSharedName = "Eva\u{2028}"
        XCTAssertFalse(explicit.valid)
        explicit.previousSharedName = "Eva"
        XCTAssertTrue(explicit.valid)
        XCTAssertTrue(explicit.disclosure.contains("Eva"))
        var different = loaded
        different.awaitingPreviousName.remove(first)
        XCTAssertFalse(explicit.matches(different))
        state = try ProfileDelivery(explicit, replacing: state)
        _ = try state.advance(identity: second, legacy: false, perform: { _ in XCTFail("Wrong contact") },
                              checkpoint: { _ in })
        calls.removeAll()
        for _ in 0..<3 {
            state = try reopen(state)
            _ = try state.advance(identity: first, legacy: false, perform: { calls.append($0) },
                                  checkpoint: { _ in })
        }
        XCTAssertEqual(calls, [["op": "publish_name", "expected": "Eva", "name": "Eva"],
                               ["op": "profile", "name": "Eva"],
                               ["op": "publish_name", "expected": "Eva", "name": "Zoe"]])
        XCTAssertTrue(state.destinations.isEmpty)
    }

    func testLegacyRecoveryRegistersOnlyTheAuthorizedVisibleNameAndRequiresRefresh() throws {
        var state = try recovered(name: "Eva")
        var commands: [Command] = []
        let firstStep = try state.advance(identity: first, legacy: true, perform: { commands.append($0) },
                                          checkpoint: { _ in })
        XCTAssertEqual(firstStep, .refresh)
        XCTAssertEqual(commands, [["op": "publish_name", "expected": "Eva", "name": "Eva"]])
        state = try reopen(state)
        let next = try state.advance(identity: first, legacy: false, perform: { commands.append($0) },
                                     checkpoint: { _ in })
        XCTAssertEqual(next, .complete)
        XCTAssertEqual(commands.last, ["op": "profile", "name": "Eva"])
    }
}
