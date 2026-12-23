import Foundation

/// A temporarily inaccessible slot is not evidence that a contact was
/// removed. Only a complete selection may replace an existing decision.
enum ProfileDestination: Equatable {
    case unresolved, excluded, contact(DirectIdentity)

    static func resolve(_ slots: [Self]) -> Set<DirectIdentity>? {
        var result = Set<DirectIdentity>()
        for slot in slots {
            switch slot {
            case .unresolved: return nil
            case .excluded: continue
            case .contact(let identity): result.insert(identity)
            }
        }
        return result
    }
}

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
    var previousSharedName: String?
    var details = ProfileDetails()

    var changedDetails: Bool { details != (current?.details ?? ProfileDetails()) }

    var changedPhoto: Bool {
        confirmPhotoAgain || ProfilePublication.canSave(photo, current: current, removeUnreadable: removeUnreadable)
    }

    var valid: Bool {
        guard ProfileName.valid(name), ProfileName.valid(previousName, legacy: true),
              recipients.count <= ProfileDelivery.limit, details == details.trimmed,
              details.fits(image: photo?.dataURL) else { return false }
        let needsPrevious = current?.awaitingPreviousName.isDisjoint(with: recipients) == false
        if needsPrevious {
            guard let previousSharedName, ProfileName.valid(previousSharedName) else { return false }
        } else if previousSharedName != nil { return false }
        if let current {
            return current.account == account && ProfileName.same(current.name, previousName) &&
                !removeUnreadable && (needsPrevious || changedPhoto || changedDetails || !ProfileName.same(previousName, name))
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
            current.awaitingPreviousName == publication.awaitingPreviousName &&
            current.details == publication.details &&
            ProfileName.same(current.name, publication.name) && current.photo == publication.photo
    }

    var disclosure: String {
        guard !recipients.isEmpty else {
            return "O perfil de «\(name)», incluindo a fotografia e os textos escolhidos, fica guardado neste dispositivo para os próximos contactos."
        }
        let sharingPhoto = changedPhoto || previousSharedName != nil
        let picture = photo == nil
            ? (sharingPhoto ? "A fotografia será removida." : "O perfil continua sem fotografia.")
            : (sharingPhoto ? "A fotografia selecionada será partilhada." : "A fotografia partilhada será mantida.")
        let comparison = previousSharedName.map {
            " O nome anterior «\($0)» será verificado neste dispositivo apenas para as ligações pendentes."
        } ?? ""
        let sequence = (sharingPhoto || changedDetails) && (!ProfileName.same(previousName, name) || previousSharedName != nil)
            ? " O contacto pode receber primeiro o perfil com o nome anterior."
            : ""
        var text = details.isEmpty ? "" : " Vais partilhar \(details.sharedFields)."
        if details.bio.isEmpty && current?.details.bio.isEmpty == false { text += " A bio será removida." }
        if details.description.isEmpty && current?.details.description.isEmpty == false { text += " A descrição será removida." }
        if current == nil { text += " Os textos anteriores indisponíveis serão substituídos." }
        return "O nome «\(name)» será partilhado com os teus contactos diretos.\(comparison) \(picture)\(text)\(sequence) As ligações incógnitas ficam excluídas."
    }
}

/// One encrypted, atomically replaced decision per account. Only the current
/// decision may create new engine packets. Previously committed packets remain
/// in the engine's outbox and must be flushed before taking another step.
struct ProfileDelivery: Codable, Sendable {
    static let limit = XauContactSlots.count
    // Repairing legacy names can retain a previous 10,400-byte image per
    // recipient, including JSON escaping, until the corresponding rename.
    static let maxBytes = limit * 32 * 1024
    enum Outcome: Equatable { case complete, more, refresh, retry, attention, previousName }

    private enum Recovery: Codable, Equatable {
        case check(String), required, verified
    }

    private struct Recipient: Codable, Sendable {
        let identity: DirectIdentity
        var expected: String
        var photoPending: Bool
        // Only correcting an invalid legacy name can require renaming before
        // replacing its photo. Preserve the exact old JPEG until that step.
        var previousImage: String?
        var previousDetails: ProfileDetails?
        // A crash between an engine commit and our checkpoint can leave
        // either this name or "expected" current on this one connection.
        var attempting: String?
        // Missing on earlier decisions. The initial Keychain display name
        // does not prove which name the connection currently knows.
        var recovery: Recovery?
    }

    let revision: UUID
    let account: UUID
    let name: String
    let image: String?
    private let details: ProfileDetails?
    private var pending: [Recipient]
    var includesDetails: Bool { details != nil || pending.contains { $0.previousDetails != nil } }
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
        details = edit.details.isEmpty ? nil : edit.details
        pending = edit.recipients.map { identity in
            let prior = old?.pending.first { $0.identity == identity }
            let expected = prior?.expected ?? edit.previousName
            // The profile command replaces all three fields together. The
            // old photoPending key remains readable across upgrades.
            let changePhoto = edit.changedPhoto || edit.changedDetails || prior?.photoPending == true
            let previous = prior?.photoPending == true ? prior?.previousImage : edit.current?.photo?.dataURL
            let priorDetails = prior?.photoPending == true ? prior?.previousDetails : edit.current?.details
            let recovery: Recovery?
            if prior?.recovery == .required, let supplied = edit.previousSharedName {
                recovery = .check(supplied)
            } else if edit.current == nil || prior?.recovery != nil && prior?.recovery != .verified {
                recovery = .check(edit.name)
            } else { recovery = prior?.recovery }
            return Recipient(identity: identity, expected: expected, photoPending: changePhoto,
                             previousImage: changePhoto && !ProfileName.valid(expected) ? previous : nil,
                             previousDetails: changePhoto && !ProfileName.valid(expected) ? priorDetails : nil,
                             attempting: prior?.attempting, recovery: recovery)
        }
    }

    func publication(for owner: UUID) throws -> ProfilePublication {
        var awaiting = Set<DirectIdentity>()
        for item in pending {
            if item.recovery != nil && !item.photoPending { throw PairedFailure.invalid }
            if let old = item.previousDetails {
                guard item.photoPending, old.fits(image: item.previousImage) else { throw PairedFailure.invalid }
            }
            if case let .check(proposed) = item.recovery, !ProfileName.valid(proposed) { throw PairedFailure.invalid }
            if item.recovery == .required { awaiting.insert(item.identity) }
        }
        guard owner == account, ProfileName.valid(name),
              pending.count <= Self.limit, destinations.count == pending.count,
              pending.allSatisfy({ recipient in
                  ProfileName.valid(recipient.expected, legacy: true) &&
                  (recipient.attempting.map { ProfileName.valid($0) } ?? true) &&
                  (recipient.previousImage.map { ProfilePhoto(dataURL: $0) != nil } ?? true)
              }) else { throw PairedFailure.invalid }
        let photo = image.flatMap(ProfilePhoto.init(dataURL:))
        let text = details ?? ProfileDetails()
        guard image == nil || photo != nil, text == text.trimmed, text.fits(image: image) else {
            throw PairedFailure.invalid
        }
        return ProfilePublication(account: account, name: name, photo: photo,
                                  revision: revision, destinations: destinations, awaitingPreviousName: awaiting,
                                  details: text)
    }

    /// Run at most one local ABI mutation between outbox drains. The caller
    /// serializes this whole step with all other writes to the profile file.
    mutating func advance(identity: DirectIdentity, legacy: Bool,
                          perform: ([String: String]) throws -> Void,
                          checkpoint: (Self) throws -> Void) throws -> Outcome {
        guard let index = pending.firstIndex(where: { $0.identity == identity }) else { return .complete }
        var item = pending[index]
        if item.recovery == .required { return .previousName }
        if case let .check(proposed) = item.recovery {
            // Equal names are a local comparison only after initialization.
            // A legacy connection must instead confirm the selected account
            // name and reload its snapshot before attempting any photo change.
            let candidate = legacy ? name : proposed
            do {
                try perform(["op": "publish_name", "expected": candidate, "name": candidate])
            } catch PairedFailure.invalid where !legacy {
                pending[index].recovery = .required
                try checkpoint(self)
                return .previousName
            }
            item.expected = candidate
            item.attempting = nil
            item.previousImage = nil
            item.previousDetails = nil
            item.recovery = .verified
            pending[index] = item
            try checkpoint(self)
            return legacy ? .refresh : .more
        } else if let attempted = item.attempting {
            // Equal names are an idempotent comparison on an existing U2,
            // never a publication. Do not initialize a legacy baseline here.
            if !legacy {
                do {
                    try perform(["op": "publish_name", "expected": attempted, "name": attempted])
                    item.expected = attempted
                    item.previousImage = nil
                    item.previousDetails = nil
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
            details?.add(to: &command)
            do {
                try perform(command)
            } catch PairedFailure.invalid where item.recovery == nil {
                // Older recovery records may already contain an unverified
                // expected name. Check the confirmed selection once locally.
                pending[index].recovery = .check(name)
                try checkpoint(self)
                return .more
            }
            item.photoPending = false
            item.recovery = nil
        } else if !ProfileName.same(item.expected, name) {
            var command = ["op": "publish_name", "expected": item.expected, "name": name]
            command["image"] = item.photoPending ? item.previousImage : image
            (item.photoPending ? item.previousDetails : details)?.add(to: &command)
            pending[index].attempting = name
            try checkpoint(self)
            try perform(command)
            item.expected = name
            item.previousImage = nil
            item.previousDetails = nil
        }
        let complete = !item.photoPending && ProfileName.same(item.expected, name)
        if complete { pending.remove(at: index) }
        else { pending[index] = item }
        try checkpoint(self)
        return complete ? .complete : .more
    }
}
