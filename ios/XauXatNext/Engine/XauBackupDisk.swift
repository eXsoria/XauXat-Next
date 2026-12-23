import CryptoKit
import Darwin
import Foundation

/// Only the authenticated archive leaves Application Support. All restored
/// file bodies are already sealed by the component that created them.
final class XauBackupDisk {
    typealias Package = XauBackupPackage
    private let manager = FileManager.default
    private let root: URL
    private var locks: [FileHandle] = []
    private var remaining = Package.maxBytes
    private(set) var files: [Package.File] = []

    init() throws {
        root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                           appropriateFor: nil, create: true)
    }

    private func attributes(_ url: URL) throws -> stat? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw XauBackupIssue.unavailable
        }
        let kind = info.st_mode & mode_t(S_IFMT)
        guard kind == mode_t(S_IFDIR) || (kind == mode_t(S_IFREG) && info.st_nlink == 1) else {
            throw XauBackupIssue.invalid
        }
        return info
    }

    private func directory(_ url: URL, create: Bool) throws -> Bool {
        if let info = try attributes(url) {
            guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw XauBackupIssue.invalid }
        } else {
            guard create else { return false }
            try manager.createDirectory(at: url, withIntermediateDirectories: false,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        }
        if create {
            var url = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            url.removeAllCachedResourceValues()
            guard try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
            else { throw XauBackupIssue.unavailable }
        }
        return true
    }

    func read(_ url: URL, limit: Int = Package.maxArchive) throws -> Data {
        guard url.isFileURL, let info = try attributes(url), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0 else { throw XauBackupIssue.incomplete }
        guard info.st_size <= limit else { throw XauBackupIssue.tooLarge }
        let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { throw XauBackupIssue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var actual = stat()
        guard fstat(fd, &actual) == 0, actual.st_dev == info.st_dev, actual.st_ino == info.st_ino,
              let data = try handle.read(upToCount: Int(info.st_size) + 1), data.count == info.st_size
        else { throw XauBackupIssue.incomplete }
        return data
    }

    func pick(_ file: URL) throws -> Data {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        return try read(file)
    }

    func space(_ bytes: Int) throws {
        let info = try manager.attributesOfFileSystem(forPath: root.path)
        guard let free = info[.systemFreeSize] as? NSNumber, free.intValue >= bytes + 2 * 1024 * 1024 else {
            throw XauBackupIssue.space
        }
    }

    func checkEmptyDestination() throws {
        for area in Package.Area.allCases {
            let folder = root.appendingPathComponent(area.rawValue, isDirectory: true)
            if try directory(folder, create: false), try !manager.contentsOfDirectory(atPath: folder.path).isEmpty {
                throw XauBackupIssue.occupied
            }
        }
    }

    /// Publish by a same-directory move without replacing any existing path.
    /// A killed process may leave a hidden temporary file, never half a row.
    private func store(_ data: Data, at url: URL) throws {
        guard try attributes(url) == nil else { throw XauBackupIssue.occupied }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".transfer-" + UUID().uuidString)
        try data.write(to: tmp, options: [.withoutOverwriting, .completeFileProtection])
        defer { try? manager.removeItem(at: tmp) }
        let handle = try FileHandle(forWritingTo: tmp)
        defer { try? handle.close() }
        try handle.synchronize()
        try manager.moveItem(at: tmp, to: url)
        guard try read(url) == data else { throw XauBackupIssue.incomplete }
    }

    private func location(_ id: UUID, create: Bool) throws -> URL {
        let folder = root.appendingPathComponent("XauNextTransfers-v1", isDirectory: true)
        guard try directory(folder, create: create) else { throw XauBackupIssue.incomplete }
        return folder.appendingPathComponent(id.uuidString + ".xau")
    }

    func stage(_ data: Data, id: UUID) throws -> XauBackupReceipt {
        let url = try location(id, create: true)
        if try attributes(url) == nil { try store(data, at: url) }
        else if try read(url) != data { throw XauBackupIssue.occupied }
        return XauBackupReceipt(id: id, digest: Data(SHA256.hash(data: data)))
    }

    func archive(_ receipt: XauBackupReceipt) throws -> URL {
        let url = try location(receipt.id, create: false)
        guard Data(SHA256.hash(data: try read(url))) == receipt.digest else { throw XauBackupIssue.incomplete }
        return url
    }

    private func append(_ area: Package.Area, _ path: String, _ url: URL) throws {
        guard Package.safePath(path), files.count < Package.maxCount else { throw XauBackupIssue.tooLarge }
        let data = try read(url, limit: remaining)
        remaining -= data.count
        files.append(.init(area: area, path: path, data: data))
    }

    private func collect(_ area: Package.Area, _ path: String, in url: URL) throws {
        try Task.checkCancellation()
        guard Package.safePath(path), let info = try attributes(url) else { throw XauBackupIssue.incomplete }
        if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) { return try append(area, path, url) }
        let children = try manager.contentsOfDirectory(atPath: url.path)
        // The Rust writer uses an exclusive advisory lock for each journal.
        // Keep shared locks until the account transition is durable. A worker
        // still in flight fails preparation instead of copying a stale state.
        if area == .paired, children.contains("writer.lock") {
            let lock = url.appendingPathComponent("writer.lock")
            guard let attrs = try attributes(lock), attrs.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
                throw XauBackupIssue.invalid
            }
            let fd = Darwin.open(lock.path, O_RDONLY | O_SHLOCK | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { throw XauBackupIssue.interrupted }
            locks.append(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
        }
        for child in children.sorted() {
            if area == .paired && (child == "notifications" || child == "writer.lock") { continue }
            // Only completed attachment caches belong in account transfers.
            // Unacknowledged chunks can be requested again on the new device.
            if area == .paired, !path.contains("/"), child.hasPrefix("xftp-"), child.hasSuffix(".resume") {
                let key = child.dropFirst(5).dropLast(7)
                guard key.utf8.count == 43, key.utf8.allSatisfy({
                    (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                }), let info = try attributes(url.appendingPathComponent(child)),
                info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw XauBackupIssue.invalid }
                continue
            }
            guard child != "pending", !child.hasSuffix(".part") else { throw XauBackupIssue.interrupted }
            try collect(area, path + "/" + child, in: url.appendingPathComponent(child))
        }
    }

    func capture(_ area: Package.Area, names: Set<String>) throws {
        guard !names.isEmpty else { return }
        let base = root.appendingPathComponent(area.rawValue, isDirectory: true)
        guard try directory(base, create: false) else { return }
        if area == .vault {
            for name in try manager.contentsOfDirectory(atPath: base.path).sorted() {
                let key = String(name.prefix(64))
                guard names.contains(key) else { continue }
                try collect(area, name, in: base.appendingPathComponent(name))
            }
        } else {
            for name in names.sorted() {
                guard Package.safePath(name), !name.contains("/") else { throw XauBackupIssue.invalid }
                let item = base.appendingPathComponent(name)
                if try attributes(item) != nil { try collect(area, name, in: item) }
            }
        }
    }

    @discardableResult
    func restore(_ files: [Package.File], resume: Bool, write: Bool, permit: ProfilePermit) throws -> Int {
        var missing = 0
        for item in files {
            try permit.check()
            try Task.checkCancellation()
            guard Package.safePath(item.path) else { throw XauBackupIssue.invalid }
            var directoryURL = root
            for part in [item.area.rawValue] + item.path.split(separator: "/").dropLast().map(String.init) {
                directoryURL.appendPathComponent(part, isDirectory: true)
                _ = try directory(directoryURL, create: write)
            }
            let url = root.appendingPathComponent(item.area.rawValue).appendingPathComponent(item.path)
            if try attributes(url) == nil {
                missing += item.data.count
                if write { try store(item.data, at: url) }
            } else {
                guard resume, try read(url) == item.data else { throw XauBackupIssue.occupied }
            }
        }
        return missing
    }
}

extension XauBackupDisk {
    func retireHistory(_ history: HistoryScope) throws {
        let parent = root.appendingPathComponent(Package.Area.paired.rawValue, isDirectory: true)
        guard history.paired, try directory(parent, create: false) else { return }
        try retire(parent.appendingPathComponent(history.account, isDirectory: true), depth: 2)
    }

    func retirePersonalFiles(owner: UUID, vaults: Set<String>) throws {
        for folder in [Package.Area.photo.rawValue, Package.Area.theme.rawValue,
                       Package.Area.expressions.rawValue, "XauNextShareKeys-v1"] {
            let parent = root.appendingPathComponent(folder, isDirectory: true)
            guard try directory(parent, create: false) else { continue }
            try retire(parent.appendingPathComponent(owner.uuidString),
                       depth: folder == Package.Area.expressions.rawValue ? 1 : 0)
        }
        let folder = root.appendingPathComponent(Package.Area.vault.rawValue, isDirectory: true)
        guard !vaults.isEmpty, try directory(folder, create: false) else { return }
        for name in try manager.contentsOfDirectory(atPath: folder.path) {
            let parts = name.components(separatedBy: ".")
            guard vaults.contains(parts[0]), parts.count == 1 ||
                (parts.count == 2 && UUID(uuidString: parts[1]) != nil) else { continue }
            try retire(folder.appendingPathComponent(name), depth: 0)
        }
    }

    /// The named root is derived from a retired UUID or history key scope.
    /// Reject links and special files. Never recursively remove a container.
    private func retire(_ path: URL, depth: Int) throws {
        guard let info = try attributes(path) else { return }
        if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) {
            guard Darwin.unlink(path.path) == 0 || errno == ENOENT else { throw XauBackupIssue.unavailable }
            return
        }
        guard depth > 0 else { throw XauBackupIssue.unavailable }
        let children = try manager.contentsOfDirectory(atPath: path.path)
        if children.contains("writer.lock") {
            let file = path.appendingPathComponent("writer.lock")
            let fd = Darwin.open(file.path, O_RDONLY | O_SHLOCK | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw XauBackupIssue.interrupted }
            locks.append(FileHandle(fileDescriptor: fd, closeOnDealloc: true))
        }
        for name in children {
            try retire(path.appendingPathComponent(name), depth: depth - 1)
        }
        guard Darwin.rmdir(path.path) == 0 || errno == ENOENT else { throw XauBackupIssue.unavailable }
    }
}
