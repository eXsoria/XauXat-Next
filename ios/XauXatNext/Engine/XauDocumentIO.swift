import Foundation

/// A protected, app-private workspace. Only a user-selected export needs a
/// name after creation. Unlink the upload snapshot as soon as its fd is open.
private enum XauDocumentScratch {
    static let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("XauDirectDocuments", isDirectory: true)

    static let cleanPreviousSession: Void = {
        try? FileManager.default.removeItem(at: directory)
    }()

    static func makeDirectory() throws -> URL {
        _ = cleanPreviousSession
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete,
                                                             .posixPermissions: 0o700])
        return folder
    }

    static func create(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete,
                                                          .posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try FileHandle(forUpdating: url)
    }
}

/// Keep exactly the bytes selected, even if a provider later replaces its
/// source. Multiple attempts share the descriptor but never its cursor.
final class XauDocumentInput: @unchecked Sendable {
    let size: Int
    private let file: FileHandle
    private let lock = NSLock()

    init(copying url: URL, size: Int, progress: Progress?) throws {
        guard size > XauPickedAttachment.maxBytes, size <= XauPickedAttachment.maxDocumentBytes else {
            throw XauPickedAttachment.Failure.tooLargeDocument
        }
        let source = try FileHandle(forReadingFrom: url)
        defer { try? source.close() }
        let folder = try XauDocumentScratch.makeDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let scratch = folder.appendingPathComponent("selection")
        let snapshot = try XauDocumentScratch.create(scratch)
        do {
            try FileManager.default.removeItem(at: scratch)
            var remaining = size
            while remaining > 0 {
                guard progress?.isCancelled != true else { throw CancellationError() }
                try autoreleasepool {
                    guard let block = try source.read(upToCount: min(remaining, XauDocumentIO.maxBlock)),
                          !block.isEmpty else { throw XauPickedAttachment.Failure.unreadable }
                    try snapshot.write(contentsOf: block)
                    remaining -= block.count
                }
            }
            guard (try source.read(upToCount: 1))?.isEmpty != false else {
                throw XauPickedAttachment.Failure.unreadable
            }
        } catch {
            try? snapshot.close()
            throw error
        }
        self.size = size
        file = snapshot
    }

    deinit { try? file.close() }

    func read(_ operation: (XauDocumentIO) throws -> Void) throws {
        guard lock.try() else { throw PairedFailure.refused }
        defer { lock.unlock() }
        try file.seek(toOffset: 0)
        try operation(XauDocumentIO(.read(file), size: size))
    }
}

/// Exists only while the system picker is copying a verified export.
/// On error or cancellation the partial file must never reach the picker.
final class XauDocumentExport: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    private let directory: URL

    static func cleanPreviousSession() {
        _ = XauDocumentScratch.cleanPreviousSession
    }

    init(file: ConversationAttachment, writing: (XauDocumentIO) throws -> Void) throws {
        guard file.largeDocument, file.available else { throw PairedFailure.refused }
        let folder = try XauDocumentScratch.makeDirectory()
        let target = folder.appendingPathComponent(file.name, isDirectory: false)
        do {
            guard target.lastPathComponent == file.name else { throw PairedFailure.invalid }
            let handle = try XauDocumentScratch.create(target)
            defer { try? handle.close() }
            let io = XauDocumentIO(.write(handle), size: Int(file.size))
            try writing(io)
            guard io.complete, try handle.seekToEnd() == file.size else { throw PairedFailure.invalid }
            try handle.synchronize()
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        directory = folder
        url = target
    }

    func discard() { try? FileManager.default.removeItem(at: directory) }

    deinit { discard() }
}

/// Called synchronously on the engine's file lane. Never retain a native
/// buffer. Ordinary downloads can populate the authenticated cache without
/// first making an export or holding a second full copy in memory.
final class XauDocumentIO {
    enum Mode { case read(FileHandle), write(FileHandle), cacheOnly }

    static let maxBlock = 256 * 1024
    private let mode: Mode
    private var remaining: Int
    var complete: Bool { remaining == 0 }

    init(_ mode: Mode, size: Int) {
        self.mode = mode
        remaining = size
    }

    func transfer(_ bytes: UnsafeMutablePointer<UInt8>, count: Int) -> Int64 {
        guard (1...Self.maxBlock).contains(count) else { return -1 }
        return autoreleasepool {
            do {
                switch mode {
                case let .read(file):
                    if complete { return 0 }
                    guard let block = try file.read(upToCount: min(count, remaining)),
                          !block.isEmpty else { return -1 }
                    block.copyBytes(to: bytes, count: block.count)
                    remaining -= block.count
                    return Int64(block.count)
                case .cacheOnly, .write:
                    guard count <= remaining else { return -1 }
                    if case let .write(file) = mode {
                        try file.write(contentsOf: Data(bytesNoCopy: bytes, count: count, deallocator: .none))
                    }
                    remaining -= count
                    return Int64(count)
                }
            } catch { return -1 }
        }
    }
}

func xauDocumentTransfer(_ context: UnsafeMutableRawPointer?, _ bytes: UnsafeMutablePointer<UInt8>?,
                         _ count: Int) -> Int64 {
    guard let context, let bytes else { return -1 }
    return Unmanaged<XauDocumentIO>.fromOpaque(context).takeUnretainedValue().transfer(bytes, count: count)
}
