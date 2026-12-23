import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Runs while the provider's temporary representation is still valid.
/// Never dereference a URL contained in the shared bytes.
enum ShareInput {
    enum Issue: Error {
        case unreadable, unsupported, tooLarge, tooLong
    }

    static func read(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
              limit > 0 else { throw Issue.unreadable }
        #if canImport(Darwin)
        // Inspect the opened descriptor. A symlink or FIFO must not turn
        // provider input into a read of another file or a blocking stream.
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw Issue.unreadable }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              let size = Int(exactly: info.st_size) else { throw Issue.unreadable }
        #else
        // Portable fixture runner outside the iOS app.
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize else { throw Issue.unreadable }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        #endif
        guard size > 0 else { throw Issue.unreadable }
        guard size <= limit else { throw Issue.tooLarge }
        var result = Data(capacity: size)
        while result.count < size {
            guard let block = try file.read(upToCount: min(64 * 1024, size - result.count)),
                  !block.isEmpty else { throw Issue.unreadable }
            result.append(block)
        }
        guard try file.read(upToCount: 1)?.isEmpty != false else { throw Issue.unreadable }
        return result
    }

    static func text(_ data: Data, utf16: Bool, limit: Int) throws -> Data {
        guard let value = String(data: data, encoding: utf16 ? .utf16 : .utf8),
              !value.contains("\0") else { throw Issue.unsupported }
        guard value.utf8.count <= limit else { throw Issue.tooLong }
        return Data(value.utf8)
    }

    static func fileName(_ suggestion: String?, fallback: String, suffix: String?) throws -> String {
        var name = suggestion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if name.isEmpty { name = fallback }
        if (name as NSString).pathExtension.isEmpty, let suffix, !suffix.isEmpty {
            name += "." + suffix
        }
        guard name.utf8.count <= 255, !["", ".", ".."].contains(name),
              !name.contains(where: { "/\\:".contains($0) }),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.unsupported }
        return name
    }
}
