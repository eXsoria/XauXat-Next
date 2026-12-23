import Foundation

/// Display text for a direct profile. The 370 calls these shortDescr and
/// description. Preserve exact UTF-8 bytes when checking an approval.
struct ProfileDetails: Codable, Equatable, Sendable {
    var bio = ""
    var description = ""

    static let bioLimit = 160
    static let descriptionLimit = 2_048

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bio.utf8.elementsEqual(rhs.bio.utf8) && lhs.description.utf8.elementsEqual(rhs.description.utf8)
    }

    var isEmpty: Bool { bio.isEmpty && description.isEmpty }

    var trimmed: Self {
        Self(bio: bio.trimmingCharacters(in: .whitespaces),
             description: description.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// JSON string size, excluding the enclosing quotes. The direct wire
    /// leaves slashes unescaped. No other ASCII controls are accepted.
    private static func bytes(_ text: String) -> Int {
        text.utf8.reduce(0) { count, byte in
            switch byte {
            case 9, 10, 13, 34, 92: return count + 2
            default: return count + 1
            }
        }
    }

    var bioBytes: Int { Self.bytes(bio) }
    var descriptionBytes: Int { Self.bytes(description) }

    private static func valid(_ text: String, multiline: Bool) -> Bool {
        text.unicodeScalars.allSatisfy {
            switch $0.value {
            case 9, 10, 13: return multiline
            case 0...31, 127...159, 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069: return false
            default: return true
            }
        }
    }

    var validBio: Bool { bioBytes <= Self.bioLimit && Self.valid(bio, multiline: false) }
    var validDescription: Bool {
        descriptionBytes <= Self.descriptionLimit && Self.valid(description, multiline: true)
    }

    var imageLimit: Int {
        ProfilePhoto.limit - (isEmpty ? 0 : bioBytes + descriptionBytes + 40)
    }

    func fits(image: String?) -> Bool {
        validBio && validDescription && (image?.utf8.count ?? 0) <= imageLimit
    }

    static func received(bio: String?, description: String?) -> Self {
        var text = Self(bio: bio ?? "", description: description ?? "")
        if !text.validBio { text.bio = "" }
        if !text.validDescription { text.description = "" }
        return text
    }

    func add(to command: inout [String: String]) {
        if !bio.isEmpty { command["bio"] = bio }
        if !description.isEmpty { command["description"] = description }
    }

    var sharedFields: String {
        if !bio.isEmpty && !description.isEmpty { return "a tua bio e a tua descrição" }
        if !bio.isEmpty { return "a tua bio" }
        if !description.isEmpty { return "a tua descrição" }
        return ""
    }
}
