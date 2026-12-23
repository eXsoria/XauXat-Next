import SwiftUI

struct XauCodeTextButton: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label("Mensagem protegida", systemImage: "lock.fill")
                .frame(minHeight: 34)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre o formulário do código")
        .accessibilityIdentifier("code.message")
    }
}

/// Keep clear text inside the temporary authorisation. It never replaces
/// the history row, which is also the source of search and export actions.
private struct XauCodeTextPreview: View {
    let payload: XauCodePayload
    @State private var visible = false

    var body: some View {
        ScrollView {
            Button { visible.toggle() } label: {
                if visible, let text = payload.text {
                    Text(verbatim: text).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.disabled)
                        .accessibilityHint("Toca para ocultar")
                } else {
                    Label("Toca para ver", systemImage: "lock.open.fill")
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
            }
            .buttonStyle(.plain)
            .padding()
            .accessibilityIdentifier("code.preview")
        }
        .onDisappear { visible = false }
    }
}

@MainActor
private struct XauCodeTextSheet: View {
    let envelope: XauCodeEnvelope?
    let owner: UUID
    let current: @MainActor () -> Bool
    let send: @MainActor (XauCodeEnvelope, ProfilePermit) async throws -> Void

    var body: some View {
        if let envelope {
            XauCodeUnlock(envelope: envelope, owner: owner, current: current) { payload in
                XauCodeTextPreview(payload: payload)
            }
        } else {
            XauCodeSetup(current: current, send: send)
        }
    }
}

@MainActor
struct XauDirectCodeSheet: View {
    @ObservedObject var chat: PairedConversation
    let request: XauDirectCodeText
    let presented: () -> Bool

    var body: some View {
        XauCodeTextSheet(envelope: request.envelope, owner: request.owner,
                         current: { presented() && chat.acceptsCodeText(request) }) { envelope, permit in
            try await chat.sendCodeText(envelope, to: request, permit: permit)
        }
    }
}

@MainActor
struct XauGroupCodeSheet: View {
    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    let request: XauGroupCodeText
    let presented: () -> Bool

    var body: some View {
        XauCodeTextSheet(envelope: request.envelope, owner: request.owner, current: {
            presented() && profile.slotID == request.owner && groups.acceptsCodeText(request)
        }) { envelope, permit in
            try await groups.sendCodeText(envelope, to: request, profile: profile, permit: permit)
        }
    }
}
