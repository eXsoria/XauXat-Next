import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// The selection owns an immutable snapshot until confirmation or dismissal.
/// A document keeps its contents. A photograph never keeps its source name or metadata.
struct XauPickedAttachment: Sendable {
    let name: String
    let kind: String
    let data: Data
    let preview: String?
    var duration: Int?
    var single: XauSingleMode?
    var allowSave = false

    var largeDocument: XauDocumentInput?
    var byteCount: Int { largeDocument?.size ?? data.count }

    static let maxBytes = 8 * 1024 * 1024
    static let maxDocumentBytes = 64 * 1024 * 1024

    enum Failure: Error {
        case invalidName, empty, tooLarge, tooLargeDocument, unreadable

        var message: String {
            switch self {
            case .invalidName: return "O nome do ficheiro é inválido. Muda o nome e tenta novamente."
            case .empty: return "O ficheiro está vazio."
            case .tooLarge: return "Escolhe um ficheiro com até 8 MB."
            case .tooLargeDocument: return "Escolhe um documento com até 64 MB."
            case .unreadable: return "Não foi possível abrir o ficheiro."
            }
        }
    }

    static func document(at url: URL, largeDocuments: Bool = false, progress: Progress? = nil) throws -> Self {
        guard url.isFileURL else { throw Failure.unreadable }
        let name = url.lastPathComponent
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !["", ".", ".."].contains(trimmed), name.utf8.count <= 255,
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              !name.contains(where: { "/\\:".contains($0) }) else { throw Failure.invalidName }
        // URL caches resource values. A size read before the file changed
        // would otherwise reject the document or misreport why.
        var url = url
        url.removeAllCachedResourceValues()
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize else {
            throw Failure.unreadable
        }
        guard size > 0 else { throw Failure.empty }
        if size > maxBytes {
            guard largeDocuments else { throw Failure.tooLarge }
            guard size <= maxDocumentBytes else { throw Failure.tooLargeDocument }
            let source = try XauDocumentInput(copying: url, size: size, progress: progress)
            return Self(name: name, kind: "file", data: Data(), preview: nil, largeDocument: source)
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let data = try input.read(upToCount: maxBytes + 1), data.count == size else {
            throw Failure.unreadable
        }
        return Self(name: name, kind: "file", data: data, preview: nil)
    }

    // Work on the selected file in place, including iCloud Drive. Keep the
    // security scope only for this read and never create a persistent bookmark.
    static func read(_ url: URL, coordinator: NSFileCoordinator, largeDocuments: Bool = false,
                     progress: Progress? = nil) -> Result<Self, Failure> {
        guard url.isFileURL else { return .failure(.unreadable) }
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        var issue: NSError?
        var result: Result<Self, Failure> = .failure(.unreadable)
        coordinator.coordinate(readingItemAt: url, options: [], error: &issue) { local in
            do { result = .success(try document(at: local, largeDocuments: largeDocuments, progress: progress)) }
            catch { result = .failure(error as? Failure ?? .unreadable) }
        }
        return issue == nil ? result : .failure(.unreadable)
    }

    // Encode only freshly rendered pixels. Avoid copying any source image
    // properties, EXIF, filenames or coordinates to the file or thumbnail.
    @MainActor private static func jpeg(_ image: UIImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let pixels = image.cgImage, let encoder = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(encoder, pixels, [
            kCGImageDestinationLossyCompressionQuality: quality
        ] as CFDictionary)
        return CGImageDestinationFinalize(encoder) ? output as Data : nil
    }

    @MainActor static func photo(_ image: UIImage) -> Self? {
        guard let frame = XauAvatarPicker.prepared(image),
              let data = jpeg(frame, quality: 0.88),
              (1...maxBytes).contains(data.count) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        for side: CGFloat in [240, 160, 96, 64] {
            let factor = min(1, side / max(frame.size.width, frame.size.height))
            let size = CGSize(width: max(1, (frame.size.width * factor).rounded()),
                              height: max(1, (frame.size.height * factor).rounded()))
            let rect = CGRect(origin: .zero, size: size)
            let thumb = UIGraphicsImageRenderer(size: size, format: format).image { context in
                context.cgContext.setFillColor(UIColor.black.cgColor)
                context.cgContext.fill(rect)
                frame.draw(in: rect)
            }
            if let jpeg = Self.jpeg(thumb, quality: 0.68), jpeg.count <= 6 * 1024 {
                return Self(name: "IMG_\(UUID().uuidString).jpg", kind: "image", data: data,
                            preview: "data:image/jpg;base64," + jpeg.base64EncodedString())
            }
        }
        return nil
    }
}
