// XauXat 2.0. Invitation images are generated on the device.
import SwiftUI

struct XauInviteCode: View {
    @Environment(\.scenePhase) private var scene
    @State private var rendered: CGImage?
    @State private var renderedLink: String?
    @State private var sharing = false
    let link: String

    var body: some View {
        Color.white.aspectRatio(1, contentMode: .fit)
            .overlay {
                if scene == .active, renderedLink == link {
                    if let rendered {
                        Button { sharing = true } label: {
                            Image(decorative: rendered, scale: 1)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Código QR")
                        .accessibilityHint("Partilhar código QR como imagem")
                        .sheet(isPresented: $sharing) {
                            XauShareInviteImage(image: UIImage(cgImage: rendered))
                        }
                    } else {
                        Text("Não é possível mostrar este convite como código QR. Partilha o link.")
                            .font(.footnote).foregroundStyle(.black)
                            .multilineTextAlignment(.center).padding()
                    }
                } else if scene == .active {
                    ProgressView().tint(.black)
                }
            }
            .privacySensitive()
            .task(id: link) {
                sharing = false
                renderedLink = nil
                rendered = nil
                let image = await Task.detached(priority: .userInitiated) { [link] in
                    XauInviteQR.render(link)
                }.value
                guard !Task.isCancelled else { return }
                rendered = image
                renderedLink = link
            }
    }
}

private struct XauShareInviteImage: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// InviteView.qrCodeView · NewChatView.swift, eXsoria/XauXat 8d263036.
// AGPL-3.0-only. The caller supplies only the approved share URL.
struct XauInvitationImage: View {
    let link: String
    let palette: XauXatPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Partilha este código QR de utilização única")
                .font(.footnote)
                .foregroundColor(palette.muted)
                .textCase(.uppercase)
            XauInviteCode(link: link)
                .padding()
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(uiColor: .secondarySystemGroupedBackground))
                )
                .padding(.horizontal)
            Text("Toca no código QR para partilhar a imagem em privado. Também podes mostrá-lo pessoalmente ou numa videochamada.")
                .font(.footnote)
                .foregroundColor(palette.muted)
        }
        .multilineTextAlignment(.leading)
    }
}
