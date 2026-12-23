import Foundation

extension XauShareInbox {
    enum Store {
        static func directory(_ path: URL, create: Bool) throws {
            let manager = FileManager.default
            var url = path
            if create && !manager.fileExists(atPath: path.path) {
                try manager.createDirectory(at: path, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.complete])
            }
            url.removeAllCachedResourceValues()
            let flags = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard flags.isDirectory == true, flags.isSymbolicLink == false else { throw Failure.unavailable }
            if create {
                try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
                url.removeAllCachedResourceValues()
            }
            guard try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
            else { throw Failure.unavailable }
        }

        // All changes to the marker and queues take the same exclusive directory
        // coordination. There is no network work or UI inside an accessor.
        static func coordinate<T>(_ root: URL, _ operation: () throws -> T) throws -> T {
            try directory(root, create: false)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var error: NSError?
            var result: Result<T, Error>?
            coordinator.coordinate(writingItemAt: root, options: [], error: &error) { url in
                guard url.standardizedFileURL == root.standardizedFileURL else { return }
                result = Result { try operation() }
            }
            guard let result else { throw Failure.unavailable }
            return try result.get()
        }

        static func encode<T: Encodable>(_ value: T) throws -> Data {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return try encoder.encode(value)
        }

        static func read(_ path: URL, limit: Int) throws -> Data {
            var url = path
            url.removeAllCachedResourceValues()
            let flags = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink == false, let size = flags.fileSize,
                  (1...limit).contains(size) else { throw Failure.unavailable }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: limit + 1), data.count == size else {
                throw Failure.unavailable
            }
            return data
        }

        static func write(_ data: Data, to path: URL) throws {
            // The parent directory is already excluded from backup. Only
            // ciphertext or the public destination may reach this function.
            try data.write(to: path, options: [.atomic, .completeFileProtection])
        }
    }
}
