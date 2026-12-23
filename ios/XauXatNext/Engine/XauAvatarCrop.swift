// Recorte da fotografia do perfil, adaptado do editor do XauXat 370.
// O deslocamento é uma fração do diâmetro, independente da orientação.
import Foundation

struct XauAvatarCrop: Equatable {
    private(set) var zoom: CGFloat = 1
    private(set) var offset = CGSize.zero

    static func diameter(in space: CGSize) -> CGFloat {
        max(1, min(300, min(space.width, space.height) - 16))
    }

    func display(_ image: CGSize, diameter: CGFloat) -> CGSize {
        let factor = zoom * diameter / max(1, min(image.width, image.height))
        return CGSize(width: image.width * factor, height: image.height * factor)
    }

    mutating func magnify(to value: CGFloat, image: CGSize) {
        zoom = min(5, max(1, value))
        pan(to: offset, image: image)
    }

    mutating func pan(to position: CGSize, image: CGSize) {
        let bounds = display(image, diameter: 1)
        let x = max(0, (bounds.width - 1) / 2)
        let y = max(0, (bounds.height - 1) / 2)
        offset = CGSize(width: min(x, max(-x, position.width)), height: min(y, max(-y, position.height)))
    }

    func pixels(in image: CGSize) -> CGRect {
        let side = min(image.width, image.height) / zoom
        let integral = max(1, side.rounded())
        func origin(_ length: CGFloat, _ shift: CGFloat) -> CGFloat {
            min(length - integral, max(0, ((length - side) / 2 - shift * side).rounded()))
        }
        return CGRect(x: origin(image.width, offset.width), y: origin(image.height, offset.height),
                      width: integral, height: integral)
    }
}
