import Foundation
import XCTest
@testable import XauXatNext

final class GroupModelTests: XCTestCase {
    func testClassicCreationIsExplicitAndInvitationCannotChangeRoomMode() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let normal = try GroupCommand.create(id: "g", title: "Grupo", as: "Eva")
        let compatible = try GroupCommand.create(id: "g", title: "Grupo", as: "Eva", classic: true)
        func payload(_ command: GroupCommand) throws -> [String: Any] {
            try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        }
        XCTAssertNil(try payload(normal)["classic"])
        XCTAssertEqual(try payload(compatible)["classic"] as? Bool, true)
        XCTAssertEqual(try payload(compatible)["owner_name"] as? String, "Eva")
        XCTAssertThrowsError(try GroupCommand.create(id: "g", title: "Grupo", as: nil, classic: true))
        var room = try decoder.decode(GroupResponse.Room.self, from: Data(
            #"{"id":"g","name":"Grupo","role":"owner","phase":"ready","can_post":false,"can_invite":true,"classic":true}"#.utf8))
        XCTAssertTrue(room.mayInvite)
        XCTAssertFalse(room.hasBatch)
        let account = UUID(), session = UUID()
        func invite(_ role: GroupResponse.InviteRole, expires: Int64? = nil) throws -> GroupCommand {
            let choice = GroupInvitation.Selection(account: account, session: session, room: "g",
                                                    title: "Grupo", role: role, pending: nil,
                                                    expiresAt: expires, classic: true)
            return try choice.command(owner: account, ticket: session, current: room, members: [])
        }
        XCTAssertEqual(try invite(.member).op, "group_invite")
        XCTAssertEqual(try invite(.observer).role, "observer")
        XCTAssertThrowsError(try invite(.owner))
        XCTAssertThrowsError(try invite(.member, expires: Int64(Date().timeIntervalSince1970) + 3600))
        room.classic = nil
        XCTAssertThrowsError(try invite(.member))
    }

    func testClassicInvitationRequiresAnExplicitChoiceOnEveryJoin() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let offer = try decoder.decode(GroupResponse.Offer.self, from: Data(
            #"{"token":"offer","available":true,"classic":true,"approved":true}"#.utf8))
        XCTAssertThrowsError(try offer.join(as: "Ana", acceptingClassic: false))
        let join = try offer.join(as: "Ana", acceptingClassic: true)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(join)) as? [String: Any])
        XCTAssertEqual(body["accept_classic"] as? Bool, true)
        XCTAssertEqual(body["op"] as? String, "group_join")
        XCTAssertEqual(body["token"] as? String, "offer")
        var expired = offer
        expired.expired = true
        XCTAssertThrowsError(try expired.join(as: "Ana", acceptingClassic: true))
        let current = try decoder.decode(GroupResponse.Offer.self, from: Data(
            #"{"token":"next","available":true,"approved":false}"#.utf8))
        XCTAssertThrowsError(try current.join(as: "Ana", acceptingClassic: true))
        XCTAssertNil(try current.join(as: "Ana", acceptingClassic: false).acceptClassic)
        let room = try decoder.decode(GroupResponse.Room.self, from: Data(
            #"{"id":"g","phase":"connected","can_post":true,"can_invite":true,"queued_invites":1,"classic":true}"#.utf8))
        XCTAssertTrue(room.textOnly && room.writable)
        XCTAssertFalse(room.mayInvite || room.hasBatch)
    }

    func testInviteBatchScopeAndRetryDoNotStartAnotherInvitation() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let raw = """
        {"member_limit":20,"occupied":15,"remaining":3,"queued_count":2,"batch":"B","role":"observer","expires_at":3000,
         "states":["member","ready","retry"],"members":["P",null,"R"]}
        """
        let view = try decoder.decode(GroupInvitePlan.self, from: Data(raw.utf8)).validated(count: 3)
        XCTAssertThrowsError(try view.validated(count: 2))
        let room = try decoder.decode(GroupResponse.Room.self, from: Data("""
        {"id":"G","phase":"offering","can_invite":false,"can_post":false,"queued_invites":3}
        """.utf8))
        let now = Date(timeIntervalSince1970: 1000)
        XCTAssertNil(view.dispatch(room: room, index: 0, now: now))
        let request = try XCTUnwrap(view.dispatch(room: room, index: 1, now: now))
        XCTAssertEqual(request.batch, "B")
        XCTAssertEqual(request.role, "observer")
        XCTAssertEqual(request.expiresAt, 3000)
        XCTAssertNil(view.dispatch(room: room, index: 1, now: now.addingTimeInterval(2000)))
        XCTAssertNil(view.dispatch(room: room, index: 2, now: now))
        let guest = try decoder.decode(GroupResponse.Member.self, from: Data("""
        {"id":"R","role":"observer","phase":"offering","is_me":false,"is_creator":false,
         "can_revoke":true,"invite_expires_at":1800}
        """.utf8))
        let retry = try XCTUnwrap(view.dispatch(room: room, index: 2, reserved: guest, now: now))
        XCTAssertEqual(retry.member, "R")
        XCTAssertEqual(retry.expiresAt, 1800)
        XCTAssertNil(retry.batch)
        let selected = GroupInvitation.Selection(account: UUID(), session: UUID(), room: "G", title: "Grupo",
                                                   role: .member, pending: nil, expiresAt: nil)
        XCTAssertThrowsError(try view.authorize(selected, indexes: [1]))
        let fresh = try decoder.decode(GroupInvitePlan.self, from: Data("""
        {"member_limit":100,"occupied":98,"remaining":2,"queued_count":0,"states":["eligible","eligible","member"],"members":[null,null,"P"]}
        """.utf8))
        XCTAssertEqual(try fresh.authorize(selected, indexes: [1, 0]).op, "group_invite_batch")
        XCTAssertThrowsError(try fresh.authorize(selected, indexes: [1, 1]))
        XCTAssertThrowsError(try fresh.authorize(selected, indexes: [2, 1]))
    }

    func testForwardsBindTheSourceWithoutCarryingItsAuthorOrQuote() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let raw = """
        {"id":"R","author":"A","name":"Ana","text":"Olá","outgoing":true,"edited":false,
         "deleted":false,"can_forward":true,"can_edit":true,"forwarded":true,
         "quote":{"row":"other","text":"anterior"}}
        """
        func read(_ value: String) throws -> GroupResponse.Row {
            try decoder.decode(GroupResponse.Row.self, from: Data(value.utf8))
        }
        func wire(_ request: GroupCommand) throws -> [String: String]? {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        }
        let row = try read(raw)
        let selection = GroupResponse.MessageTarget(account: UUID(), room: "G", session: UUID(), row: row)
        XCTAssertFalse(row.editable)
        XCTAssertEqual(try wire(selection.forward(live: row)), [
            "op":"group_forward_to_contact", "id":"G", "row":"R", "expected":"Olá"
        ])
        XCTAssertEqual(try wire(selection.forward(live: row, toGroup: "H", as: "Bea")), [
            "op":"group_forward", "source_group":"G", "id":"H", "name":"Bea", "row":"R", "expected":"Olá"
        ])
        let modified = try read(raw.replacingOccurrences(of: "Olá", with: "Ola\u{301}"))
        XCTAssertThrowsError(try selection.forward(live: modified))
        let restricted = try read(raw.replacingOccurrences(of: "can_forward", with: "other"))
        XCTAssertThrowsError(try selection.forward(live: restricted))
        XCTAssertNil(selection.current(account: selection.account, room: "G", session: UUID(), rows: [row]))
    }

    func testReactionsUseGroupTotalsAndRefuseStaleActions() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func row(mine: Bool, pending: Bool = false, allowed: Bool = true, count: Int = 4) throws -> GroupResponse.Row {
            let json = """
            {"id":"R","author":"A","text":"Olá","outgoing":false,"edited":false,"deleted":false,
             "can_react":\(allowed),"reaction_pending":\(pending),"reactions":[
             {"emoji":"❤️","total":\(count),"mine":\(mine),"peer":true},
             {"emoji":"🚀","total":1,"mine":true,"peer":false},{"emoji":"👍","total":1,"mine":true,"peer":false}]}
            """
            return try decoder.decode(GroupResponse.Row.self, from: Data(json.utf8))
        }
        let first = try row(mine: false), second = try row(mine: true)
        let target = GroupResponse.MessageTarget(account: UUID(), room: "G", session: UUID(), row: first)
        let add = try target.reaction(.heart, live: first)
        let request = try JSONSerialization.jsonObject(with: JSONEncoder().encode(add)) as? [String:String]
        XCTAssertEqual(request, ["op":"group_react", "id":"G", "row":"R", "expected":"Olá",
                                 "emoji":"❤", "action":"add"])
        XCTAssertThrowsError(try target.reaction(.heart, live: second))
        XCTAssertThrowsError(try target.reaction(.heart, live: row(mine: false, pending: true)))
        XCTAssertThrowsError(try target.reaction(.heart, live: row(mine: false, allowed: false)))
        let list = GroupResponse.ReactionList(second)
        XCTAssertTrue(list.choices.isEmpty)
        XCTAssertEqual(list.badges.first?.count, 4)
        XCTAssertEqual(list.action(.heart), "remove")
        XCTAssertNil(list.action(.down))
        XCTAssertTrue(try GroupResponse.ReactionList(row(mine: true, count: 1)).badges.isEmpty)
    }

    func testReplyUsesConfirmedSourceAndHidesUnavailableQuotes() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let first = """
        {"id":"R","author":"A","name":"Ana","text":"Olá","outgoing":false,
         "edited":false,"deleted":false,"can_reply":true}
        """
        let second = """
        {"id":"S","author":"B","text":"Viva","outgoing":true,"edited":false,"deleted":false,
         "quote":{"row":"R","text":"Olá","name":"Ignored"}}
        """
        func row(_ value: String) throws -> GroupResponse.Row {
            try decoder.decode(GroupResponse.Row.self, from: Data(value.utf8))
        }
        let source = try row(first), reply = try row(second)
        let selection = GroupResponse.MessageTarget(account: UUID(), room: "G", session: UUID(), row: source)
        let command = try selection.reply("Viva", as: "B", live: source)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: String]
        XCTAssertEqual(json, ["op":"group_post", "id":"G", "row":"R", "text":"Viva", "expected":"Olá", "name":"B"])
        let revoked = try row(first.replacingOccurrences(of: "true", with: "false"))
        let changed = try row(first.replacingOccurrences(of: "Olá", with: "Ola\u{0301}"))
        XCTAssertThrowsError(try selection.reply("Viva", as: "B", live: revoked))
        XCTAssertThrowsError(try selection.reply("Viva", as: "B", live: changed))
        let quote = try XCTUnwrap(reply.quote)
        XCTAssertEqual(quote.preview(in: [source, reply], for: reply)?.author, "Ana")
        XCTAssertNil(quote.preview(in: [reply], for: reply))
        let hidden = try row(first.replacingOccurrences(of: "\"deleted\":false", with: "\"marked\":true,\"deleted\":true"))
        XCTAssertNil(quote.preview(in: [hidden, reply], for: reply))
        XCTAssertFalse(hidden.replyable)
        XCTAssertNil(GroupResponse.Quote(row: nil, text: nil).preview(in: [source, reply], for: reply))
    }

    func testModerationRequiresAnotherAuthorAndLivePermissionWithoutAnEditDeadline() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = Data("""
        {"id":"G","phase":"connected","role":"moderator","can_post":false,"can_invite":false}
        """.utf8)
        let room = try decoder.decode(GroupResponse.Room.self, from: data)
        XCTAssertFalse(room.writable)
        XCTAssertTrue(room.mayModerateMessages)
        func row(own: Bool = false, allowed: Bool = true, moderated: Bool = false) throws -> GroupResponse.Row {
            let json = """
            {"id":"R","author":"A","text":"Olá","outgoing":\(own),"edited":false,"deleted":\(moderated),
             "created_ms":1,"can_moderate":\(allowed),"moderated":\(moderated),"marked":\(moderated)}
            """
            return try decoder.decode(GroupResponse.Row.self, from: Data(json.utf8))
        }
        let other = try row()
        let target = GroupResponse.MessageTarget(account: UUID(), room: room.id, session: UUID(), row: other)
        let command = try target.command(.moderate, live: other)
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: String]
        XCTAssertEqual(fields, ["op":"group_message", "id":"G", "row":"R", "action":"moderate", "expected":"Olá"])
        XCTAssertThrowsError(try target.command(.moderate, live: row(allowed: false)))
        XCTAssertThrowsError(try target.command(.moderate, live: other, text: "123"))
        XCTAssertFalse(try row(own: true).moderatable)
        // Even a conflicting snapshot cannot expose a permanently moderated row.
        let removed = try row(moderated: true)
        XCTAssertNil(removed.normalText)
        XCTAssertFalse(removed.revealable)
        XCTAssertFalse(removed.moderatable)
    }

    func testChangesUseExactVisibleRevisionAndMarkedMessagesNeedExplicitReveal() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload = """
        {"id":"R","author":"A","text":"Olá","outgoing":true,"edited":true,"deleted":false,
         "can_edit":true,"can_delete_everyone":true}
        """
        func row(_ value: String) throws -> GroupResponse.Row {
            try decoder.decode(GroupResponse.Row.self, from: Data(value.utf8))
        }
        let original = try row(payload)
        let account = UUID(), session = UUID()
        let target = GroupResponse.MessageTarget(account: account, room: "G", session: session, row: original)
        let edit = try target.command(.edit, live: original, text: "Olá!")
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: String]
        XCTAssertEqual(fields, ["op":"group_message", "id":"G", "row":"R", "action":"edit",
                                "expected":"Olá", "text":"Olá!"])
        XCTAssertEqual(try target.command(.deleteEveryone, live: original).action, "delete_everyone")
        XCTAssertNil(try target.command(.versions, live: original).text)
        XCTAssertThrowsError(try target.command(.reveal, live: original))
        XCTAssertThrowsError(try target.command(.edit, live: original, text: "Olá"))
        XCTAssertNil(target.current(account: UUID(), room: "G", session: session, rows: [original]))
        XCTAssertNil(target.current(account: account, room: "G", session: UUID(), rows: [original]))
        let changed = try row(payload.replacingOccurrences(of: "Olá", with: "Ola\u{301}"))
        XCTAssertNil(target.current(account: account, room: "G", session: session, rows: [changed]))
        let revoked = try row(payload.replacingOccurrences(of: "can_edit\":true", with: "can_edit\":false"))
        XCTAssertThrowsError(try target.command(.edit, live: revoked, text: "Olá!"))

        let hidden = try row("""
        {"id":"R","author":"A","text":"","outgoing":true,"edited":true,"deleted":true,"marked":true}
        """)
        let marked = GroupResponse.MessageTarget(account: account, room: "G", session: session, row: hidden)
        XCTAssertNil(hidden.normalText)
        XCTAssertEqual(try marked.command(.reveal, live: hidden).expected, "")
        XCTAssertEqual(try marked.command(.deleteLocal, live: hidden).expected, "")
        XCTAssertThrowsError(try marked.command(.versions, live: hidden))
        XCTAssertThrowsError(try marked.command(.deleteEveryone, live: hidden))
        XCTAssertFalse(marked.accepts(.init(text: "Olá", previous: [], truncated: false, marked: false), for: .reveal))
    }

    func testMemberActionsAreBoundToOneRosterAndSession() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"P","name":"Leo","role":"member","phase":"connected","is_me":false,"is_creator":false,
         "assignable_roles":["observer","member","moderator","moderator","other"],"can_remove":true,
         "removing":false,"action_token":"selection"}
        """
        func member(_ key: String = "unused", _ value: String = "") throws -> GroupResponse.Member {
            let source = json.replacingOccurrences(of: key, with: value)
            return try decoder.decode(GroupResponse.Member.self, from: Data(source.utf8))
        }
        let item = try member(), owner = UUID(), session = UUID()
        typealias Change = GroupResponse.MemberChange
        func request(_ action: Change.Action) -> Change? {
            Change(account: owner, room: "G", session: session, member: item, action: action)
        }
        XCTAssertEqual(item.choices, [.observer, .moderator])
        XCTAssertNil(request(.role(.owner)))
        XCTAssertNil(request(.role(.member)))
        let choice = try XCTUnwrap(request(.role(.moderator)))
        let encoded = try JSONEncoder().encode(choice.command)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: encoded),
                       ["op": "group_set_role", "id": "G", "member": "P", "role": "moderator", "expected": "selection"])
        XCTAssertTrue(choice.matches(account: owner, room: "G", session: session, members: [item]))
        XCTAssertFalse(choice.matches(account: UUID(), room: "G", session: session, members: [item]))
        XCTAssertFalse(choice.matches(account: owner, room: "G", session: UUID(), members: [item]))
        XCTAssertFalse(choice.matches(account: owner, room: "G", session: session,
                                      members: [try member("selection", "changed")]))
        let remove = try XCTUnwrap(request(.remove))
        XCTAssertEqual(remove.command.op, "group_remove")
        XCTAssertNil(remove.command.role)
        for blocked in [try member("is_me\":false", "is_me\":true"), try member("is_creator\":false", "is_creator\":true"),
                        try member("removing\":false", "removing\":true"), try member("connected", "removed")] {
            XCTAssertFalse(blocked.removable)
            XCTAssertTrue(blocked.choices.isEmpty)
        }
    }

    func testLeavingAndClosingUseDistinctConfirmedActionsAndKeepOnlyCleanupActive() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let subject = Data("""
        {"id":"G","leave_action":"close","leave_token":"current","rows":[],
        "members":[{"id":"A","role":"owner","phase":"local","is_me":true,"is_creator":true}]}
        """.utf8)
        let view = try decoder.decode(GroupResponse.History.self, from: subject)
        let account = UUID(), session = UUID()
        let command = try XCTUnwrap(view.departure(account: account, session: session))
        XCTAssertNotEqual(command, view.departure(account: account, session: UUID()))
        XCTAssertEqual(command.command.op, "group_leave")
        XCTAssertEqual(command.command.action, "close")
        XCTAssertEqual(command.command.expected, "current")
        let payload = Data("""
        {"groups":[
          {"id":"A","phase":"leaving","can_post":false,"can_invite":false},
          {"id":"B","phase":"closing","can_post":false,"can_invite":false},
          {"id":"C","phase":"left","can_post":false,"can_invite":false,"cleanup_pending":true},
          {"id":"D","phase":"deleted","can_post":false,"can_invite":false}
        ]}
        """.utf8)
        let list = try decoder.decode(GroupResponse.List.self, from: payload).groups
        XCTAssertEqual(list.filter(\.needsNetwork).map(\.id), ["A", "B", "C"])
        XCTAssertTrue(list.allSatisfy { $0.departing && !$0.receivesMessages && !$0.writable && !$0.mayInvite })
    }

    func testCatalogueAndContactUseSeparateRuntimeFields() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        let id = GroupResponse.groupID(uuid)
        XCTAssertEqual(id, "AAECAwQFBgcICQoLDA0ODw==")
        let name = try XCTUnwrap(GroupResponse.cleanName("  Amigos 👋\n"))
        XCTAssertEqual(name, "Amigos 👋")
        XCTAssertNil(GroupResponse.cleanName("   "))
        XCTAssertNil(GroupResponse.cleanName("nome\nnovo"))
        var join = try GroupCommand.join(token: "selection", as: "  Ana 👋  ")
        join.contact = 17
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: nil))
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: "  "))
        let parameters = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(join)) as? [String: Any])
        XCTAssertEqual(parameters["contact"] as? Int, 17)
        XCTAssertEqual(parameters["name"] as? String, "Ana 👋")
        XCTAssertEqual(try GroupCommand.join(token: "selection", as: "Ana 👩‍💻").name, "Ana 👩‍💻")
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: String(repeating: "A", count: 51)))
        XCTAssertEqual(Set(parameters.keys), Set(["op", "token", "contact", "name"]))
        let post = GroupCommand(op: "group_post", id: id, name: name, text: "Olá")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(post)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["op", "id", "name", "text"]))
    }

    func testOnlyAnEstablishedGroupWithPermissionCanPost() throws {
        let payload = Data("""
        {"groups":[
          {"id":"A","phase":"ready","can_post":true,"can_invite":true},
          {"id":"B","phase":"confirming","can_post":false,"can_invite":false},
          {"id":"C","phase":"connected","name":"Sala","member_count":2,"can_post":true,"can_invite":true},
          {"id":"D","phase":"connected","member_count":3,"can_post":false,"can_invite":false},
          {"id":"E","phase":"unavailable","can_post":false,"can_invite":false}
        ]}
        """.utf8)
        var calls = 0
        let list = try GroupResponse.read(GroupResponse.List.self) { bytes in
            calls += 1
            if calls == 1 { return 8100 }
            bytes.replaceSubrange(0..<payload.count, with: payload)
            return Int64(payload.count)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(list.groups.filter(\.writable).map(\.id), ["C"])
        XCTAssertEqual(list.groups.filter(\.mayInvite).map(\.id), ["A", "C"])
        XCTAssertEqual(list.groups.filter(\.connectingMembers).map(\.id), ["D"])
        XCTAssertEqual(list.groups.filter(\.needsNetwork).map(\.id), ["B", "C", "D"])
        XCTAssertEqual(list.groups[2].memberCount, 2)
        XCTAssertThrowsError(try GroupResponse.read(GroupResponse.List.self) { _ in 16 * 1024 * 1024 + 1 })
    }

    func testHistoryRetainsSenderTimeAndLocalStatus() throws {
        let payload = Data("""
        {"id":"G","rows":[
        {"id":"1","author":"A","name":"Ana","text":"Oi","outgoing":true,"created_ms":2000,
         "edited":false,"deleted":false,"state":"queued"},
        {"id":"2","author":"B","name":"Bia","text":"Olá","outgoing":false,"broker_ms":4000,
         "edited":true,"deleted":false,"state":null}]}
        """.utf8)
        let result = try GroupResponse.read(GroupResponse.History.self) { bytes in
            bytes.replaceSubrange(0..<payload.count, with: payload)
            return Int64(payload.count)
        }
        XCTAssertEqual(result.rows.map(\.name), ["Ana", "Bia"])
        XCTAssertEqual(result.rows.map(\.status), ["A enviar…", nil])
        XCTAssertEqual(result.rows.last?.date?.timeIntervalSince1970, 4)
    }

    func testGroupProfilePreservesIndependentPrivatePermission() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = """
        {"id":"G","rows":[],"policy":{"name":"Sala","members_can_send":true,
        "direct_messages":"moderator","expected":"choice"}}
        """
        func target(_ source: String) throws -> GroupResponse.PolicySelection {
            let history = try decoder.decode(GroupResponse.History.self, from: Data(source.utf8))
            return GroupResponse.PolicySelection(account: UUID(), room: history.id, session: UUID(),
                                                 original: try XCTUnwrap(history.policy))
        }
        let selection = try target(json)
        var draft = selection.original
        draft.name = "  Sala nova  "
        draft.shortDescription = "Conversas 💬"
        draft.welcome = "Olá!\nAté já."
        draft.membersCanSend = false
        let encoded = try JSONEncoder().encode(selection.command(draft))
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(packet["op"] as? String, "group_update_profile")
        XCTAssertEqual(packet["id"] as? String, "G")
        XCTAssertEqual(packet["name"] as? String, "Sala nova")
        XCTAssertEqual(packet["expected"] as? String, "choice")
        XCTAssertEqual(packet["short_description"] as? String, draft.shortDescription)
        XCTAssertEqual(packet["welcome"] as? String, draft.welcome)
        XCTAssertEqual(packet["members_can_send"] as? Bool, false)
        XCTAssertEqual(packet["direct_messages"] as? String, "moderator")
        let viewer = try target(json.replacingOccurrences(of: "\"choice\"", with: "null"))
        XCTAssertFalse(viewer.editable)
        XCTAssertThrowsError(try viewer.command(viewer.original))
        XCTAssertThrowsError(try target(json.replacingOccurrences(of: "choice", with: "fresh")).command(draft))
        draft.shortDescription = "A\nB"
        XCTAssertThrowsError(try selection.command(draft))
        draft.shortDescription = ""
        draft.welcome = String(repeating: "💬", count: 1025)
        XCTAssertThrowsError(try selection.command(draft))
    }

    func testOwnerAndReadRequestSendOnlyTheChosenFields() throws {
        let create = try GroupCommand.create(id: "group", title: "  Equipa ", as: "Eva 👩‍💻")
        let start = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(create)) as? [String: String])
        XCTAssertEqual(start, ["op":"group_create", "id":"group", "name":"Equipa", "owner_name":"Eva 👩‍💻"])
        XCTAssertThrowsError(try GroupCommand.create(id: "group", title: "Equipa", as: ""))
        let read = GroupCommand(op: "group_mark_read", id: "group", through: "row")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: String])
        XCTAssertEqual(fields, ["op":"group_mark_read", "id":"group", "through":"row"])
    }

    func testCountPreviewAndPendingRoleStayWithTheirGroup() throws {
        let data = Data("""
        {"groups":[
          {"id":"G","role":"owner","phase":"connected","can_post":true,"can_invite":false,
           "last_ms":3200,"last_name":"Ana","last_text":"Até logo","last_outgoing":false,"unread_count":2,"pending_count":1},
          {"id":"H","role":"member","phase":"connected","can_post":true,"can_invite":false,
           "last_text":"🔒 XauXat protected content. Update XauXat to unlock it.","last_outgoing":true}
        ]}
        """.utf8)
        let list = try GroupResponse.read(GroupResponse.List.self) { bytes in
            bytes.replaceSubrange(0..<data.count, with: data)
            return Int64(data.count)
        }
        XCTAssertEqual(list.groups.map(\.preview), ["Ana: Até logo", "Tu: 🔒 Conteúdo protegido"])
        XCTAssertEqual(list.groups.map(\.unread), [2, 0])
        XCTAssertEqual(list.groups.first?.lastDate?.timeIntervalSince1970 ?? 0, 3.2, accuracy: 0.001)
        let payload = Data("""
        {"id":"G","members":[
          {"id":"A","role":"owner","name":"Ana","phase":"local","is_me":true,"is_creator":true},
          {"id":"B","role":"observer","phase":"offering","is_me":false,"is_creator":false}
        ],"rows":[{"id":"R","author":"A","text":"Olá","outgoing":true,"edited":false,"deleted":false}]}
        """.utf8)
        let view = try GroupResponse.read(GroupResponse.History.self) { bytes in
            bytes.replaceSubrange(0..<payload.count, with: payload)
            return Int64(payload.count)
        }
        let members = try XCTUnwrap(view.members)
        XCTAssertEqual(list.groups[0].pendingInvitation(in: members), .observer)
        XCTAssertNil(list.groups[1].pendingInvitation(in: members))
        XCTAssertEqual(members[0].displayName, "Ana (tu)")
        XCTAssertEqual(members[1].displayName, "Convidado")
        let account = UUID(), session = UUID()
        let target = GroupResponse.ReadTarget(account: account, room: view.id, session: session, through: "R")
        XCTAssertTrue(target.matches(account: account, room: view.id, session: session, rows: view.rows))
        XCTAssertFalse(target.matches(account: UUID(), room: view.id, session: session, rows: view.rows))
        XCTAssertFalse(target.matches(account: account, room: "H", session: session, rows: view.rows))
        XCTAssertFalse(target.matches(account: account, room: view.id, session: UUID(), rows: view.rows))
        XCTAssertFalse(target.matches(account: account, room: view.id, session: session, rows: []))
    }
}
