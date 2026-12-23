import Foundation

/// Keep the engine's exact scalar and UTF-8 limits. A profile loaded from
/// an old invitation may be used as "expected" even if it now needs repair.
enum ProfileName {
    static func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    static func editing(_ input: String) -> String {
        input.trimmingCharacters(in: CharacterSet.whitespaces.subtracting(.controlCharacters))
    }

    static func valid(_ value: String, legacy: Bool = false) -> Bool {
        let scalars = value.unicodeScalars
        guard !value.isEmpty, value.utf8.count <= 200, value.utf8.count <= 128 || scalars.count <= 50,
              scalars.first?.properties.isWhitespace == false,
              scalars.last?.properties.isWhitespace == false else { return false }
        for scalar in scalars {
            switch scalar.value {
            case 0...0x1F, 0x7F...0x9F, 0x202A...0x202E, 0x2066...0x2069: return false
            case 0x061C, 0x200E, 0x200F, 0x2028, 0x2029:
                if !legacy { return false }
            default: continue
            }
        }
        return true
    }

    static func singleLine(_ value: String) -> String {
        var text = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x061C, 0x200E, 0x200F, 0x2028, 0x2029: text.append("\u{FFFD}")
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text
    }
}

/// Capture exactly the profile, destinations, and choice shown in the save
/// confirmation. A lock, account change, or replacement contact invalidates it.
struct ProfileEdit: Identifiable, Sendable {
    let id = UUID()
    let session: UUID
    let account: UUID
    let previousName: String
    let current: ProfilePublication?
    let name: String
    let photo: ProfilePhoto?
    let recipients: Set<DirectIdentity>
    let removeUnreadable: Bool
    let confirmPhotoAgain: Bool

    var changedPhoto: Bool {
        confirmPhotoAgain || ProfilePublication.canSave(photo, current: current, removeUnreadable: removeUnreadable)
    }

    var valid: Bool {
        guard ProfileName.valid(name), ProfileName.valid(previousName, legacy: true),
              recipients.count <= ProfileDelivery.limit else { return false }
        if let current {
            return current.account == account && ProfileName.same(current.name, previousName) &&
                !removeUnreadable && (changedPhoto || !ProfileName.same(previousName, name))
        }
        // A missing file result is not consent to remove the image.
        return !confirmPhotoAgain && ProfilePublication.canSave(photo, current: nil, removeUnreadable: removeUnreadable)
    }

    func authorized(session: UUID, owner: UUID?, previous: String?, publication: ProfilePublication?,
                    destinations: Set<DirectIdentity>?) -> Bool {
        guard valid, self.session == session, owner == account, let previous,
              ProfileName.same(previousName, previous), recipients == destinations else { return false }
        return matches(publication)
    }

    func matches(_ publication: ProfilePublication?) -> Bool {
        guard let current, let publication else { return current == nil && publication == nil }
        return current.account == publication.account && current.revision == publication.revision &&
            ProfileName.same(current.name, publication.name) && current.photo == publication.photo
    }

    var disclosure: String {
        guard !recipients.isEmpty else {
            return "O nome «\(name)» e a escolha de fotografia ficam guardados neste dispositivo para os próximos contactos."
        }
        let picture = photo == nil
            ? (changedPhoto ? "A fotografia será removida." : "O perfil continua sem fotografia.")
            : (changedPhoto ? "A fotografia selecionada será partilhada." : "A fotografia partilhada será mantida.")
        let sequence = changedPhoto && !ProfileName.same(previousName, name)
            ? " O contacto pode receber primeiro a alteração da fotografia com o nome anterior."
            : ""
        return "O nome «\(name)» será partilhado com os teus contactos diretos. \(picture)\(sequence) As ligações incógnitas ficam excluídas."
    }
}

/// One encrypted, atomically replaced decision per account. Only the current
/// decision may create new engine packets. Previously committed packets remain
/// in the engine's outbox and must be flushed before taking another step.
struct ProfileDelivery: Codable, Sendable {
    static let limit = 8
    static let maxBytes = 256 * 1024
    enum Outcome: Equatable { case complete, more, refresh, retry, attention }

    private struct Recipient: Codable, Sendable {
        let identity: DirectIdentity
        var expected: String
        var photoPending: Bool
        // Only correcting an invalid legacy name can require renaming before
        // replacing its photo. Preserve the exact old JPEG until that step.
        var previousImage: String?
        // A crash between an engine commit and our checkpoint can leave
        // either this name or "expected" current on this one connection.
        var attempting: String?
    }

    let revision: UUID
    let account: UUID
    let name: String
    let image: String?
    private var pending: [Recipient]
    var destinations: Set<DirectIdentity> { Set(pending.map(\.identity)) }

    mutating func discard(_ retired: Set<DirectIdentity>) {
        pending.removeAll { retired.contains($0.identity) }
    }

    init(_ edit: ProfileEdit, replacing old: Self?) throws {
        guard edit.valid, old?.account == nil || old?.account == edit.account,
              old?.revision == edit.current?.revision else { throw PairedFailure.invalid }
        revision = edit.id
        account = edit.account
        name = edit.name
        image = edit.photo?.dataURL
        pending = edit.recipients.map { identity in
            let prior = old?.pending.first { $0.identity == identity }
            let expected = prior?.expected ?? edit.previousName
            let changePhoto = edit.changedPhoto || prior?.photoPending == true
            let previous = prior?.photoPending == true ? prior?.previousImage : edit.current?.photo?.dataURL
            return Recipient(identity: identity, expected: expected, photoPending: changePhoto,
                             previousImage: changePhoto && !ProfileName.valid(expected) ? previous : nil,
                             attempting: prior?.attempting)
        }
    }

    func publication(for owner: UUID) throws -> ProfilePublication {
        guard owner == account, ProfileName.valid(name),
              pending.count <= Self.limit, destinations.count == pending.count,
              pending.allSatisfy({ recipient in
                  ProfileName.valid(recipient.expected, legacy: true) &&
                  (recipient.attempting.map { ProfileName.valid($0) } ?? true) &&
                  (recipient.previousImage.map { ProfilePhoto(dataURL: $0) != nil } ?? true)
              }) else { throw PairedFailure.invalid }
        let photo = image.flatMap(ProfilePhoto.init(dataURL:))
        guard image == nil || photo != nil else { throw PairedFailure.invalid }
        return ProfilePublication(account: account, name: name, photo: photo,
                                  revision: revision, destinations: destinations)
    }

    /// Run at most one local ABI mutation between outbox drains. The caller
    /// serializes this whole step with all other writes to the profile file.
    mutating func advance(identity: DirectIdentity, legacy: Bool,
                          perform: ([String: String]) throws -> Void,
                          checkpoint: (Self) throws -> Void) throws -> Outcome {
        guard let index = pending.firstIndex(where: { $0.identity == identity }) else { return .complete }
        var item = pending[index]
        if let attempted = item.attempting {
            // Equal names are an idempotent comparison on an existing U2,
            // never a publication. Do not initialize a legacy baseline here.
            if !legacy {
                do {
                    try perform(["op": "publish_name", "expected": attempted, "name": attempted])
                    item.expected = attempted
                    item.previousImage = nil
                } catch PairedFailure.invalid {
                    // This attempt did not commit. The previous name still applies.
                }
            }
            item.attempting = nil
        } else if item.photoPending && ProfileName.valid(item.expected) {
            if legacy {
                try perform(["op": "publish_name", "expected": item.expected, "name": item.expected])
                return .refresh
            }
            var command = ["op": "profile", "name": item.expected]
            command["image"] = image
            try perform(command)
            item.photoPending = false
        } else if !ProfileName.same(item.expected, name) {
            var command = ["op": "publish_name", "expected": item.expected, "name": name]
            command["image"] = item.photoPending ? item.previousImage : image
            pending[index].attempting = name
            try checkpoint(self)
            try perform(command)
            item.expected = name
            item.previousImage = nil
        }
        let complete = !item.photoPending && ProfileName.same(item.expected, name)
        if complete { pending.remove(at: index) }
        else { pending[index] = item }
        try checkpoint(self)
        return complete ? .complete : .more
    }
}
