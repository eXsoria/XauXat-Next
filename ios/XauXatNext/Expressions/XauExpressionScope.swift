import CryptoKit
import Foundation

/// One library per unlocked profile. Switching conversations shares the
/// collection, locking the profile revokes any in-flight import.
@MainActor
final class XauExpressionScope {
    let owner: UUID
    let session = UUID()
    private let key: SymmetricKey
    private let permit: ProfilePermit
    private weak var active: XauXatExpressionLibrary?

    init(owner: UUID, key: SymmetricKey, salt: Data, permit: ProfilePermit) {
        self.owner = owner
        self.permit = permit
        let context = Data("pt.exsoria.xauxat.next.expressions.v1/\(owner.uuidString)".utf8)
        self.key = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: context, outputByteCount: 32)
    }

    func open() throws -> XauXatExpressionLibrary {
        try permit.check()
        if let active { return active }
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let directory = root.appendingPathComponent("XauExpressions", isDirectory: true)
            .appendingPathComponent(owner.uuidString, isDirectory: true)
        let library = try XauXatExpressionLibrary(directory: directory, key: key, permit: permit)
        active = library
        return library
    }
}
