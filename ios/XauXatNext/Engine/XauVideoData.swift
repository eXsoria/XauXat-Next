import Foundation

/// AVFoundation can ask for overlapping ranges while inspecting a container,
/// then request the rest from the current offset while the user is seeking.
struct XauVideoData: Sendable {
    let bytes: Data
    let quickTime: Bool

    init?(_ bytes: Data) {
        guard bytes.count >= 16, bytes.count <= XauPickedAttachment.maxBytes,
              bytes.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else { return nil }
        self.bytes = bytes
        quickTime = bytes.dropFirst(8).prefix(4).elementsEqual("qt  ".utf8)
    }

    func slice(requested offset: Int64, length: Int, current: Int64, untilEnd: Bool) -> Data? {
        guard offset >= 0, current >= offset, current <= Int64(bytes.count), length >= 0 else { return nil }
        let start = Int(current)
        let remaining = bytes.count - Int(offset)
        let end = untilEnd ? bytes.count : Int(offset) + min(length, remaining)
        guard start <= end else { return nil }
        return bytes.subdata(in: (bytes.startIndex + start)..<(bytes.startIndex + end))
    }
}
