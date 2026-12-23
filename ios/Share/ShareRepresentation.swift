import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ShareDraft {
    let item: XauSharedItem
    let preview: CGImage?

    init(kind: XauSharedItem.Kind, data: Data, name: String? = nil, preview: CGImage? = nil) throws {
        item = XauSharedItem(kind: kind, name: name, data: data)
        try item.validate()
        self.preview = preview
    }

    func withComment(_ value: String) throws -> XauSharedItem {
        let result = XauSharedItem(kind: item.kind, name: item.name, data: item.data, comment: value)
        try result.validate()
        return result
    }
}

/// Pick one representation of the selected item. All file bytes are read
/// synchronously inside loadFileRepresentation's temporary-file callback.
struct ShareRepresentation {
    private let type: UTType
    private let kind: XauSharedItem.Kind
    private let suggestion: String?

    init(_ provider: NSItemProvider) throws {
        let ids = provider.registeredTypeIdentifiers
        guard ids.count <= 64, ids.allSatisfy({ $0.utf8.count <= 255 }) else {
            throw ShareInput.Issue.unsupported
        }
        let types = ids.compactMap { UTType($0) }
        let isFile = types.contains(.fileURL)
        if let movie = types.first(where: { $0.conforms(to: .movie) || $0.conforms(to: .video) }) {
            type = movie
            kind = .video
        } else if let image = types.first(where: { $0.conforms(to: .image) }) {
            type = image
            kind = .image
        } else if !isFile, let link = types.first(where: { $0.conforms(to: .url) }) {
            type = link
            kind = .link
        } else if !isFile, let text = types.first(where: { $0.conforms(to: .plainText) || $0 == .text }) {
            type = text
            kind = .text
        } else if let data = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) {
            type = data
            kind = .file
        } else if isFile {
            type = .fileURL
            kind = .file
        } else {
            throw ShareInput.Issue.unsupported
        }
        suggestion = kind == .file ? provider.suggestedName : nil
        guard (suggestion?.utf8.count ?? 0) <= 255 else { throw ShareInput.Issue.unsupported }
    }

    func load(_ provider: NSItemProvider,
              completion: @escaping (Result<ShareDraft, ShareInput.Issue>) -> Void) -> Progress {
        let permit = Progress(totalUnitCount: 1)
        let operation = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { [weak permit] url, error in
            // Some hosts can still provide their file after cancellation.
            guard let permit, !permit.isCancelled else { return }
            guard error == nil, let url else {
                completion(.failure(.unreadable))
                return
            }
            do {
                let draft = try autoreleasepool { try self.read(url) }
                if !permit.isCancelled { completion(.success(draft)) }
            } catch {
                completion(.failure(error as? ShareInput.Issue ?? .unsupported))
            }
        }
        permit.cancellationHandler = { operation.cancel() }
        return permit
    }

    private func read(_ url: URL) throws -> ShareDraft {
        if kind == .text || kind == .link {
            let limit = XauSharedItem.maxTextBytes
            let utf16 = type.identifier == "public.utf16-plain-text" || type.identifier == "public.utf16-external-plain-text"
            let bytes: Data
            if kind == .link, !url.isFileURL {
                // A URL is content. No link preview service or network read.
                let text = url.absoluteString
                guard text.utf8.count <= limit else { throw ShareInput.Issue.tooLong }
                bytes = Data(text.utf8)
            } else {
                do { bytes = try ShareInput.read(url, limit: utf16 ? 2 * limit + 2 : limit) }
                catch ShareInput.Issue.tooLarge { throw ShareInput.Issue.tooLong }
            }
            return try ShareDraft(kind: kind, data: ShareInput.text(bytes, utf16: utf16, limit: limit))
        }

        let bytes = try ShareInput.read(url, limit: XauSharedItem.maxBytes)
        switch kind {
        case .image:
            return try Self.photo(bytes)
        case .video:
            return try Self.movie(bytes, at: url)
        case .file:
            // A file-URL representation may contain a pointer instead of the
            // file itself. Do not follow it or share the source's local path.
            if type == .fileURL && (bytes.starts(with: "file:".utf8) || bytes.starts(with: "bplist".utf8)) {
                throw ShareInput.Issue.unsupported
            }
            let name = try ShareInput.fileName(suggestion, fallback: url.lastPathComponent,
                                               suffix: type.preferredFilenameExtension ?? url.pathExtension)
            return try ShareDraft(kind: .file, data: bytes, name: name)
        default:
            throw ShareInput.Issue.unsupported
        }
    }

    private static func photo(_ bytes: Data) throws -> ShareDraft {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(bytes as CFData, options),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String), type.conforms(to: .image),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...16_384).contains(width), (1...16_384).contains(height),
              width * height <= 50_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 480,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw ShareInput.Issue.unreadable }
        let name = try ShareInput.fileName(nil, fallback: "Fotografia", suffix: type.preferredFilenameExtension)
        return try ShareDraft(kind: .image, data: bytes, name: name, preview: image)
    }

    private static func movie(_ bytes: Data, at url: URL) throws -> ShareDraft {
        guard bytes.count >= 16, bytes.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else {
            throw ShareInput.Issue.unsupported
        }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        guard asset.isPlayable, !asset.hasProtectedContent, asset.duration.seconds.isFinite,
              asset.duration.seconds > 0, asset.duration.seconds <= 86_400,
              let track = asset.tracks(withMediaType: .video).first,
              (1...4096).contains(track.naturalSize.width), (1...4096).contains(track.naturalSize.height)
        else { throw ShareInput.Issue.unsupported }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let poster = try generator.copyCGImage(at: .zero, actualTime: nil)
        let name = bytes.dropFirst(8).prefix(4).elementsEqual("qt  ".utf8) ? "Vídeo.mov" : "Vídeo.mp4"
        return try ShareDraft(kind: .video, data: bytes, name: name, preview: poster)
    }
}
