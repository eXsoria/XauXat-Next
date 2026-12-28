// Geometry adapted from XauXat 370, ChatItemClipShape and ImageUtils.
// These device preferences contain only display choices. See ios/NOTICE.md.
import Foundation

enum XauChatShape {
    static let roundnessKey = "chatItemRoundness"
    static let tailKey = "chatItemTail"
    static let photoKey = "profileImageCornerRadius"
    static let defaultRoundness = 0.75
    static let defaultPhoto = 22.5

    static func roundness(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : defaultRoundness
    }

    /// Short, unformatted emoji messages use the two sizes of EmojiItemView.
    static func emojiSize(_ text: String) -> CGFloat? {
        guard text.utf8.count <= 512 else { return nil }
        let value = text.trimmingCharacters(in: .whitespaces)
        guard (1...5).contains(value.count), value.allSatisfy({ character in
            guard let first = character.unicodeScalars.first, first.properties.isEmoji else { return false }
            return first.value > 0x238C || character.unicodeScalars.count > 1
        }) else { return nil }
        return value.count < 4 ? 48 : 36
    }

    static func photo(_ value: Double) -> Double {
        value.isFinite ? min(50, max(0, value)) : defaultPhoto
    }

    struct Portrait {
        let edge: CGFloat
        let radius: CGFloat
        let circular: Bool

        init(size: CGFloat, percent: Double) {
            let percent = CGFloat(XauChatShape.photo(percent))
            edge = size * (0.935 + 0.065 * percent / 50)
            radius = edge * percent / 100
            circular = percent == 50
        }
    }

    struct Bubble {
        let radiusX: CGFloat
        let radiusY: CGFloat
        let tailWidth: CGFloat
        let tailHeight: CGFloat
        let control: CGFloat

        /// - Parameters:
        ///   - tail: the user's setting, which also picks the radius.
        ///   - shown: whether this bubble, the last of its group, draws it.
        init(size: CGSize, roundness: Double, tail: Bool, shown: Bool = true) {
            let ratio = CGFloat(XauChatShape.roundness(roundness))
            let radius: CGFloat = tail ? 21.6 : 18
            radiusX = min(radius, size.width / 2) * ratio
            radiusY = min(radius, size.height / 2) * ratio
            tailWidth = tail && shown ? 9 : 0
            tailHeight = min(size.height / 2, tailWidth * (1.254 + ratio * (1.732 - 1.254)))
            let distance = tailHeight > 0 ? max(0, tailHeight - tailWidth * tailWidth / tailHeight) : 0
            control = distance * ratio.squareRoot()
        }
    }
}
