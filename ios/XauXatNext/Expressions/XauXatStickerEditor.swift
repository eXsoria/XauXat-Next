// eXsoria/XauXat 8d263036 · Helpers/XauXatAvatarEditor.swift · AGPL-3.0
import SwiftUI
import UIKit

fileprivate func xauXatUprightImage(_ image: UIImage) -> UIImage {
    if image.imageOrientation == .up {
        return image
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1

    return UIGraphicsImageRenderer(
        size: image.size,
        format: format
    ).image { _ in
        image.draw(in: CGRect(origin: .zero, size: image.size))
    }
}

enum XauXatStickerShape: CaseIterable, Identifiable {
    case free, square, portrait, landscape, circle

    var id: Self { self }

    /// Width divided by height, or nil when each side moves on its own.
    var ratio: CGFloat? {
        switch self {
        case .free: nil
        case .square, .circle: 1
        case .portrait: 3 / 4
        case .landscape: 4 / 3
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .free: "Livre"
        case .square: "Quadrado"
        case .portrait: "Vertical"
        case .landscape: "Horizontal"
        case .circle: "Círculo"
        }
    }

    var icon: String {
        switch self {
        case .free: "crop"
        case .square: "square"
        case .portrait: "rectangle.portrait"
        case .landscape: "rectangle"
        case .circle: "circle"
        }
    }
}

/// The part of a picture that becomes a sticker, in points of the shown picture.
struct XauXatStickerCrop {
    static let minimumSide: CGFloat = 56

    let bounds: CGSize

    private var minimum: CGFloat { min(Self.minimumSide, bounds.width, bounds.height) }

    /// The largest centred area of a shape, scaled by `fill`.
    func centred(_ ratio: CGFloat, fill: CGFloat = 1) -> CGRect {
        let width = min(bounds.width, bounds.height * ratio) * fill
        let size = CGSize(width: width, height: width / ratio)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    func moved(_ rect: CGRect, by translation: CGSize) -> CGRect {
        CGRect(
            x: min(max(0, rect.minX + translation.width), bounds.width - rect.width),
            y: min(max(0, rect.minY + translation.height), bounds.height - rect.height),
            width: rect.width, height: rect.height
        )
    }

    /// Moves one corner or side. `x` and `y` are -1, 0 or 1 from the centre.
    /// The opposite corner or side stays where it is.
    func resized(_ rect: CGRect, x: CGFloat, y: CGFloat, by translation: CGSize, ratio: CGFloat?) -> CGRect {
        guard let ratio else {
            var (left, right, top, bottom) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
            if x < 0 { left = min(max(0, left + translation.width), right - minimum) }
            if x > 0 { right = max(min(bounds.width, right + translation.width), left + minimum) }
            if y < 0 { top = min(max(0, top + translation.height), bottom - minimum) }
            if y > 0 { bottom = max(min(bounds.height, bottom + translation.height), top + minimum) }
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }
        let byWidth = x * translation.width, byHeight = y * translation.height * ratio
        let change = abs(byWidth) > abs(byHeight) ? byWidth : byHeight
        let room = min(x > 0 ? bounds.width - rect.minX : rect.maxX,
                       (y > 0 ? bounds.height - rect.minY : rect.maxY) * ratio)
        let width = max(min(rect.width + change, room), min(minimum * max(1, ratio), room))
        let height = width / ratio
        return CGRect(x: x > 0 ? rect.minX : rect.maxX - width, y: y > 0 ? rect.minY : rect.maxY - height, width: width, height: height)
    }

    /// Grows or shrinks around the centre, keeping the proportions.
    func scaled(_ rect: CGRect, by factor: CGFloat) -> CGRect {
        let largest = min(bounds.width / rect.width, bounds.height / rect.height)
        let smallest = min(minimum / min(rect.width, rect.height), largest)
        let factor = min(max(factor, smallest), largest)
        let size = CGSize(width: rect.width * factor, height: rect.height * factor)
        let grown = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        return moved(grown, by: .zero)
    }

    /// The selected pixels, at most 512 on the longer side. A circle is transparent outside.
    static func render(_ image: UIImage, area: CGRect, circle: Bool) -> UIImage? {
        guard let pixels = xauXatUprightImage(image).cgImage else { return nil }
        let full = CGSize(width: pixels.width, height: pixels.height)
        let width = min(max(1, (area.width * full.width).rounded()), full.width)
        var height = min(max(1, (area.height * full.height).rounded()), full.height)
        // Rounding must not make a square one pixel taller than wide.
        if abs(width - height) <= 1 { height = min(width, full.height) }
        let rect = CGRect(
            x: min(max(0, (area.minX * full.width).rounded()), full.width - width),
            y: min(max(0, (area.minY * full.height).rounded()), full.height - height),
            width: width, height: height
        )
        guard let cropped = pixels.cropping(to: rect) else { return nil }
        let fit = min(1, 512 / max(width, height))
        if fit == 1 && !circle { return UIImage(cgImage: cropped) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let size = CGSize(width: max(1, (width * fit).rounded()), height: max(1, (height * fit).rounded()))
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let target = CGRect(origin: .zero, size: size)
            if circle { UIBezierPath(ovalIn: target).addClip() }
            UIImage(cgImage: cropped).draw(in: target)
        }
    }
}

struct XauXatStickerEditor: View {
    let image: UIImage
    let onCancel: () -> Void
    let onConfirm: (UIImage) -> Void

    private static let gold = Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255)

    @State private var shape = XauXatStickerShape.free
    // Fractions of the picture, so that the choice survives a new layout.
    @State private var area: CGRect?
    @State private var dragStart: CGRect?

    var body: some View {
        VStack(spacing: 0) {
            Text("Editar sticker")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .padding(.vertical, 14)

            GeometryReader { geometry in
                let shown = shownSize(in: geometry.size)
                let crop = XauXatStickerCrop(bounds: shown)
                let rect = selection(crop)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: shown.width, height: shown.height)
                        .accessibilityHidden(true)
                    shade(rect, shown)
                    selectionArea(crop, rect)
                    ForEach(handles, id: \.self) { handle in
                        resizeHandle(handle, crop, rect)
                    }
                }
                .frame(width: shown.width, height: shown.height, alignment: .topLeading)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            }

            shapePicker
            actions
        }
        .foregroundColor(Self.gold)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    // At the bottom, clear of the Dynamic Island and within reach of the thumb.
    private var actions: some View {
        HStack(spacing: 12) {
            Button(action: onCancel) {
                Text("Cancelar")
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().stroke(Self.gold.opacity(0.5), lineWidth: 1))
                    .contentShape(Capsule())
            }
            .accessibilityIdentifier("avatar.cancel")

            Button {
                guard let sticker = XauXatStickerCrop.render(image, area: currentArea, circle: shape == .circle) else { return }
                onConfirm(sticker)
            } label: {
                Text("Guardar sticker")
                    .fontWeight(.semibold)
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(Self.gold))
                    .contentShape(Capsule())
            }
            .accessibilityIdentifier("avatar.confirm")
        }
        .buttonStyle(.plain)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var shapePicker: some View {
        HStack(spacing: 0) {
            ForEach(XauXatStickerShape.allCases) { option in
                Button {
                    // Free shape goes on from the current area.
                    area = option == .free ? currentArea : nil
                    shape = option
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: option.icon).font(.system(size: 20)).frame(height: 24)
                        Text(option.name).font(.caption).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(option == shape ? Self.gold : .white.opacity(0.65))
                .accessibilityAddTraits(option == shape ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func shownSize(in viewport: CGSize) -> CGSize {
        // Room for the handles beside the picture.
        let space = CGSize(width: max(1, viewport.width - 40), height: max(1, viewport.height - 40))
        let scale = min(space.width / image.size.width, space.height / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    private func selection(_ crop: XauXatStickerCrop) -> CGRect {
        let area = currentArea
        return CGRect(x: area.minX * crop.bounds.width, y: area.minY * crop.bounds.height,
                      width: area.width * crop.bounds.width, height: area.height * crop.bounds.height)
    }

    private func select(_ rect: CGRect, _ crop: XauXatStickerCrop) {
        area = fractions(rect, of: crop.bounds)
    }

    private var currentArea: CGRect {
        area ?? fractions(XauXatStickerCrop(bounds: image.size).centred(shape.ratio ?? 1, fill: 0.8), of: image.size)
    }

    private func fractions(_ rect: CGRect, of size: CGSize) -> CGRect {
        CGRect(x: rect.minX / size.width, y: rect.minY / size.height, width: rect.width / size.width, height: rect.height / size.height)
    }

    private func outline(_ rect: CGRect) -> Path {
        shape == .circle ? Path(ellipseIn: rect) : Path(rect)
    }

    private func shade(_ rect: CGRect, _ shown: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: shown))
                path.addPath(outline(rect))
            }
            .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
            outline(rect).stroke(Color.white.opacity(0.9), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func selectionArea(_ crop: XauXatStickerCrop, _ rect: CGRect) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: rect.width, height: rect.height)
            .gesture(drag(crop, rect) { crop.moved($0, by: $1) })
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let start = dragStart ?? rect
                        dragStart = start
                        select(crop.scaled(start, by: value), crop)
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .accessibilityElement()
            .accessibilityLabel("Área do sticker")
            .accessibilityHint("Desliza para cima ou para baixo para mudar o tamanho.")
            .accessibilityValue(Text(verbatim: "\(Int((rect.width / crop.bounds.width * 100).rounded())) × \(Int((rect.height / crop.bounds.height * 100).rounded())) %"))
            .accessibilityAdjustableAction { direction in
                select(crop.scaled(rect, by: direction == .increment ? 1.15 : 1 / 1.15), crop)
            }
            .accessibilityIdentifier("sticker.area")
            .position(x: rect.midX, y: rect.midY)
    }

    private struct Handle: Hashable {
        let x: CGFloat, y: CGFloat
        var isCorner: Bool { x != 0 && y != 0 }
    }

    // A fixed shape is resized from its corners.
    private var handles: [Handle] {
        let corners = [Handle(x: -1, y: -1), Handle(x: 1, y: -1), Handle(x: -1, y: 1), Handle(x: 1, y: 1)]
        let sides = [Handle(x: 0, y: -1), Handle(x: 0, y: 1), Handle(x: -1, y: 0), Handle(x: 1, y: 0)]
        return shape == .free ? sides + corners : corners
    }

    private func resizeHandle(_ handle: Handle, _ crop: XauXatStickerCrop, _ rect: CGRect) -> some View {
        Capsule()
            .fill(Color.white)
            .frame(width: handle.isCorner ? 18 : (handle.x == 0 ? 28 : 6), height: handle.isCorner ? 18 : (handle.y == 0 ? 28 : 6))
            .shadow(color: .black.opacity(0.5), radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(drag(crop, rect) { crop.resized($0, x: handle.x, y: handle.y, by: $1, ratio: shape.ratio) })
            .accessibilityHidden(true)
            .position(x: rect.midX + handle.x * rect.width / 2, y: rect.midY + handle.y * rect.height / 2)
    }

    // Global coordinates: the views that own these gestures move with the area.
    private func drag(_ crop: XauXatStickerCrop, _ rect: CGRect, _ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let start = dragStart ?? rect
                dragStart = start
                select(change(start, value.translation), crop)
            }
            .onEnded { _ in dragStart = nil }
    }
}
