// Adaptado do XauXat b69f3e3b (build 370), apps/ios/Shared/Views/Helpers/
// XauXatAvatarEditor.swift. Ver ios/NOTICE.md e LICENSE.reference.
// 2026-12-23 · A imagem chega já orientada e limitada pelo seletor do Next.
import SwiftUI
import UIKit

struct XauXatAvatarEditor: View {
    let image: UIImage
    let onCancel: () -> Void
    let onConfirm: (UIImage) -> Void

    @State private var crop = XauAvatarCrop()
    @State private var origin = XauAvatarCrop()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onCancel) {
                    Text("Cancelar")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("avatar.cancel")

                Spacer(minLength: 8)

                Text("Editar fotografia")
                    .font(.headline)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                Button {
                    if let result = renderCrop() { onConfirm(result) }
                } label: {
                    Text("Usar fotografia")
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("avatar.confirm")
            }
            .buttonStyle(.plain)
            .foregroundColor(Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255))
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.black)

            GeometryReader { geometry in
                let diameter = XauAvatarCrop.diameter(in: geometry.size)
                let size = crop.display(image.size, diameter: diameter)
                ZStack {
                    Color.black
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .offset(x: crop.offset.width * diameter, y: crop.offset.height * diameter)
                    avatarMask(diameter)
                        .allowsHitTesting(false)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                .clipped()
                .gesture(dragGesture(diameter))
                .simultaneousGesture(magnificationGesture)
                .onTapGesture(count: 2, perform: reset)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("avatar.crop")
                .accessibilityLabel("Enquadramento da fotografia")
                .accessibilityValue(Text("\(Int((crop.zoom * 100).rounded())) por cento"))
                .accessibilityHint("Ajusta a ampliação ou usa as ações para deslocar a fotografia.")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: crop.magnify(to: crop.zoom + 0.25, image: image.size)
                    case .decrement: crop.magnify(to: crop.zoom - 0.25, image: image.size)
                    @unknown default: return
                    }
                    origin = crop
                }
                .accessibilityAction(named: Text("Deslocar para a esquerda")) { move(-0.1, 0) }
                .accessibilityAction(named: Text("Deslocar para a direita")) { move(0.1, 0) }
                .accessibilityAction(named: Text("Deslocar para cima")) { move(0, -0.1) }
                .accessibilityAction(named: Text("Deslocar para baixo")) { move(0, 0.1) }
                .accessibilityAction(named: Text("Repor enquadramento")) { reset() }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    private func avatarMask(_ diameter: CGFloat) -> some View {
        ZStack {
            Color.black.opacity(0.58)
            Circle()
                .frame(width: diameter, height: diameter)
                .blendMode(.destinationOut)
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
                .frame(width: diameter, height: diameter)
        }
        .compositingGroup()
    }

    private func reset() {
        crop = XauAvatarCrop()
        origin = crop
    }

    private func move(_ x: CGFloat, _ y: CGFloat) {
        crop.pan(to: CGSize(width: crop.offset.width + x, height: crop.offset.height + y), image: image.size)
        origin = crop
    }

    private func dragGesture(_ diameter: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                crop.pan(to: CGSize(width: origin.offset.width + value.translation.width / diameter,
                                    height: origin.offset.height + value.translation.height / diameter),
                         image: image.size)
            }
            .onEnded { _ in origin = crop }
    }

    private var magnificationGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in crop.magnify(to: origin.zoom * value, image: image.size) }
            .onEnded { _ in origin = crop }
    }

    private func renderCrop() -> UIImage? {
        guard let source = image.cgImage,
              let selected = source.cropping(to: crop.pixels(in: CGSize(width: source.width, height: source.height)))
        else { return nil }
        return UIImage(cgImage: selected, scale: image.scale, orientation: .up)
    }
}
