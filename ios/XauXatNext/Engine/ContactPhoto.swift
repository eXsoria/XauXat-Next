import Foundation
import CoreGraphics
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// One optional photo per active conversation. Decode on the snapshot lane.
/// A bad image must never make the contact or its messages unreadable.
struct ContactPhoto: Sendable {
    struct Field: Decodable {
        let value: String?

        init(from decoder: Decoder) {
            value = try? decoder.singleValueContainer().decode(String.self)
        }
    }

    private let digest: Data
    let thumbnail: CGImage?

    init?(_ field: Field?, reusing previous: Self?) {
        guard let value = field?.value, !value.isEmpty, value.utf8.count <= 12_500 else { return nil }
        let key = Data(SHA256.hash(data: Data(value.utf8)))
        // Reuse even a failed decode. The only cache is this contact's last
        // snapshot, discarded on lock. Never retain the complete data URL.
        if let previous, previous.digest == key {
            self = previous
            return
        }
        digest = key
        thumbnail = Self.decode(value)
    }

    static func decode(_ value: String) -> CGImage? {
        guard value.utf8.count <= 12_500, let comma = value.firstIndex(of: ",") else { return nil }
        let type: UTType
        switch value[..<comma] {
        case "data:image/png;base64": type = .png
        case "data:image/jpg;base64", "data:image/jpeg;base64": type = .jpeg
        default: return nil
        }
        let body = String(value[value.index(after: comma)...])
        guard let bytes = Data(base64Encoded: body), bytes.base64EncodedString() == body else { return nil }
        if type == .png {
            guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        } else {
            guard bytes.starts(with: [255, 216, 255]), bytes.suffix(2).elementsEqual([255, 217]) else { return nil }
        }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let identifier = CGImageSourceGetType(source), identifier as String == type.identifier,
              CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...2048).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...2048).contains(height) else {
            return nil
        }
        // Largest presentation is 192 points at 3x. Ignore embedded previews.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 576,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
