import Foundation

/// Exactly one user-confirmed item. File names are display metadata, never paths.
struct XauSharedItem: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case text, link, image, video, file }

    static let maxBytes = 8 * 1024 * 1024
    static let maxTextBytes = 13_380
    static let maxCommentBytes = 4096

    let id: UUID
    let kind: Kind
    let name: String?
    let data: Data
    let comment: String

    init(kind: Kind, name: String? = nil, data: Data, comment: String = "") {
        id = UUID()
        self.kind = kind
        self.name = name
        self.data = data
        self.comment = comment
    }

    var message: String {
        switch kind {
        case .text, .link:
            let text = String(decoding: data, as: UTF8.self)
            return comment.isEmpty ? text : text + "\n\n" + comment
        case .image, .video, .file:
            return comment
        }
    }

    func validate() throws {
        let invalid = XauShareInbox.Failure.invalid
        guard !data.isEmpty, data.count <= Self.maxBytes,
              comment.utf8.count <= Self.maxCommentBytes, !comment.utf8.contains(0) else { throw invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard try encoder.encode(comment).count <= Self.maxCommentBytes + 2 else { throw invalid }
        switch kind {
        case .text, .link:
            guard name == nil, data.count <= Self.maxTextBytes, !data.contains(0),
                  let text = String(data: data, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  message.utf8.count <= Self.maxTextBytes else { throw invalid }
            if kind == .link {
                guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                      let url = URLComponents(string: text), let scheme = url.scheme?.lowercased(),
                      ["https", "http"].contains(scheme), url.host?.isEmpty == false,
                      url.user == nil, url.password == nil, url.url != nil else { throw invalid }
            }
        case .image, .video, .file:
            guard let name, name.utf8.count <= 255,
                  !["", ".", ".."].contains(name.trimmingCharacters(in: .whitespacesAndNewlines)),
                  name.rangeOfCharacter(from: .controlCharacters) == nil,
                  !name.contains(where: { "/\\:".contains($0) }) else { throw invalid }
        }
    }
}
