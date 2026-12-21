// XauXat 141caa446 · comportamento de Helpers/AppSheet.swift.
// 21-12-2026 · A cobertura acompanha a janela do Next, incluindo folhas apresentadas.
import SwiftUI
import UIKit

struct SwitcherCover: UIViewRepresentable {
    func makeUIView(context: Context) -> CoverAnchor { CoverAnchor() }
    func updateUIView(_ uiView: CoverAnchor, context: Context) {}

    final class CoverAnchor: UIView {
        private let curtain = UIView()
        private let mark = UIImageView(image: UIImage(named: "xauxat-mask"))

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            curtain.removeFromSuperview()
            guard let scene = window?.windowScene else { return }
            center.addObserver(self, selector: #selector(conceal), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(conceal), name: UIScene.didEnterBackgroundNotification, object: scene)
            center.addObserver(self, selector: #selector(restore), name: UIScene.didActivateNotification, object: scene)
            if scene.activationState != .foregroundActive { conceal() }
        }

        @objc private func conceal() {
            guard let window else { return }
            curtain.backgroundColor = UIColor(red: 18/255, green: 16/255, blue: 12/255, alpha: 1)
            curtain.frame = window.bounds
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            curtain.isAccessibilityElement = true
            curtain.accessibilityViewIsModal = true
            curtain.accessibilityLabel = "XauXat oculto enquanto inativo"
            mark.frame = CGRect(x: 0, y: 0, width: 112, height: 88)
            mark.center = CGPoint(x: curtain.bounds.midX, y: curtain.bounds.midY)
            mark.contentMode = .scaleAspectFit
            mark.tintColor = UIColor(red: 222/255, green: 206/255, blue: 175/255, alpha: 1)
            mark.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
            curtain.addSubview(mark)
            window.addSubview(curtain)
        }

        @objc private func restore() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.windowScene?.activationState == .foregroundActive else { return }
                self.curtain.removeFromSuperview()
            }
        }
    }
}
