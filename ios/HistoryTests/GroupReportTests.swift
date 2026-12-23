import Foundation
import XCTest
@testable import XauXatNext

final class GroupReportTests: XCTestCase {
    func testReportIsBoundToOneSessionRoleAndExactVisibleOriginal() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let account = UUID(), session = UUID()
        func member(_ role: String, me: Bool) throws -> GroupResponse.Member {
            let data = """
            {"id":"\(me ? "me" : "author")","role":"\(role)","phase":"\(me ? "local" : "connected")",
             "is_me":\(me),"is_creator":false}
            """
            return try decoder.decode(GroupResponse.Member.self, from: Data(data.utf8))
        }
        func scope(_ role: String, owner: UUID? = nil, ticket: UUID? = nil) throws -> GroupResponse.ReportScope {
            let room = try decoder.decode(GroupResponse.Room.self, from: Data("""
            {"id":"G","phase":"connected","role":"\(role)","can_invite":false,"can_post":false}
            """.utf8))
            return try XCTUnwrap(GroupResponse.ReportScope(account: owner ?? account, room: room,
                                                          session: ticket ?? session, members: [try member(role, me: true)]))
        }
        func row(_ fields: String, text: String = "Olá") throws -> GroupResponse.Row {
            try decoder.decode(GroupResponse.Row.self, from: Data("""
            {"id":"R","author":"author","name":"Ana","text":"\(text)","outgoing":false,
             "deleted":false,"edited":false,\(fields)}
            """.utf8))
        }
        func target(_ item: GroupResponse.Row) -> GroupResponse.MessageTarget {
            .init(account: account, room: "G", session: session, row: item)
        }
        let viewer = try scope("observer"), moderator = try scope("moderator")
        let item = try row(#""can_report":true"#)
        let author = try member("member", me: false), promoted = try member("admin", me: false)
        XCTAssertEqual(viewer.destination(for: target(item), live: item, members: [author]), .moderators)
        XCTAssertNil(viewer.destination(for: target(item), live: item, members: [promoted]))
        let changed = try row(#""report_to_support":true"#)
        XCTAssertNil(viewer.destination(for: target(item), live: changed, members: [promoted]))
        XCTAssertEqual(viewer.destination(for: target(changed), live: changed, members: [promoted]), .support)
        let draft = GroupResponse.ReportDraft(scope: viewer, target: target(item), reason: .other)
        let command = try draft.command(comment: "Nota", current: viewer, live: item)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: String]
        XCTAssertEqual(wire, ["op":"group_report", "id":"G", "row":"R", "reason":"other",
                              "expected":"Olá", "comment":"Nota"])
        for stale in [nil, moderator, try scope("observer", owner: UUID()), try scope("observer", ticket: UUID())] {
            XCTAssertThrowsError(try draft.command(comment: "Nota", current: stale, live: item))
        }
        XCTAssertThrowsError(try draft.command(comment: "Nota", current: viewer, live: changed))
        XCTAssertThrowsError(try draft.command(comment: " \n", current: viewer, live: item))
        XCTAssertFalse(GroupResponse.ReportReason.spam.accepts(String(repeating: "á", count: 513)))
        XCTAssertFalse(GroupResponse.ReportReason.content.accepts("xauxat-code-lock:v1:"))
        let updated = try row(#""can_report":true,"can_moderate":true"#, text: "Ola\u{301}")
        XCTAssertThrowsError(try draft.command(comment: "Nota", current: viewer, live: updated))

        let list = try decoder.decode(GroupResponse.ReportList.self, from: Data("""
        {"reports":[{"id":"D","row":"R","text":"Olá","name":"Eva","author_name":"Ana","outgoing":false,
        "reason":"content","comment":"Nota","archived":false,"state":null,"time_ms":1000}]}
        """.utf8))
        XCTAssertThrowsError(try list.validated(for: viewer))
        let report = try XCTUnwrap(list.validated(for: moderator).first)
        XCTAssertNil(report.original(in: [updated]))
        XCTAssertNil(report.moderation(in: [item], scope: moderator))
        let original = try row(#""can_moderate":true"#)
        XCTAssertEqual(report.moderation(in: [original], scope: moderator)?.id, "R")
        XCTAssertNil(report.moderation(in: [original], scope: viewer))
        XCTAssertThrowsError(try report.archive(in: viewer))
        let archive = try JSONEncoder().encode(report.archive(in: moderator))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: archive) as? [String: String],
                       ["op":"group_archive_report", "id":"G", "report":"D"])
    }
}
