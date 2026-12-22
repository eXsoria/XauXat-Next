import SwiftUI
import UIKit

final class ShareViewController: UIViewController {
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        // Leave the host's data untouched until a signed, shared inbox exists.
        let host = UIHostingController(rootView: UnavailableShareView { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain,
                                                                    code: NSUserCancelledError))
        })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
}

private struct UnavailableShareView: View {
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Text("XauXat").font(.title2.bold())
                Text("A partilha para o XauXat ainda não está disponível nesta versão. Nada foi enviado.")
                    .multilineTextAlignment(.center)
                Button("Fechar", action: close)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }
}
