// Adapted from eXsoria/XauXat 8d263036, SimpleX SE/ShareView.swift.
// Created by Levitating Pineapple on 09/07/2024.
// Copyright © 2024 SimpleX Chat. All rights reserved.
// 2026-12-23 · Local encrypted handoff. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI
import UIKit

@MainActor
final class ShareState: ObservableObject {
    @Published var draft: ShareDraft?
    @Published var comment = ""
    @Published var saving = false
    @Published var problem: String?
    @Published var blocked: String?

    func clear() {
        draft = nil
        comment = ""
        saving = false
        problem = nil
    }

    func unavailable() {
        failed("Abre o XauXat, desbloqueia o perfil e ativa «Partilha de outras apps» em Definições → Privacidade e segurança. Se a opção não aparecer, esta versão não suporta a caixa de partilha.")
    }

    func failed(_ reason: String) {
        clear()
        blocked = reason
    }
}

@MainActor
struct ShareView: View {
    @ObservedObject var state: ShareState
    let cancel: () -> Void
    let save: () -> Void
    @State private var confirming = false
    @Environment(\.colorScheme) private var scheme

    private var accent: Color {
        scheme == .dark ? Color(red: 0.84, green: 0.72, blue: 0.51)
                        : Color(red: 0.49, green: 0.35, blue: 0.15)
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 20) {
                    if let blocked = state.blocked {
                        Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(.secondary)
                        Text(verbatim: blocked).multilineTextAlignment(.center)
                            .accessibilityIdentifier("share.unavailable")
                    } else if let draft = state.draft {
                        if draft.item.name == nil && draft.preview == nil { preview(draft) }
                        Label("Depois de guardar, abre o XauXat e desbloqueia o perfil para escolheres o destinatário e confirmares o envio.",
                              systemImage: "lock.fill")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let problem = state.problem {
                            Text(verbatim: problem).font(.footnote).foregroundStyle(.red)
                                .accessibilityIdentifier("share.problem")
                        }
                    } else {
                        ProgressView("A preparar a partilha…")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Partilhar")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", action: cancel)
                        .accessibilityIdentifier("share.cancel")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let draft = state.draft { compose(draft) }
            }
            .alert("Guardar para o XauXat?", isPresented: $confirming) {
                Button("Guardar", action: save)
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("O conteúdo e o comentário ficam cifrados neste dispositivo até os abrires na aplicação. Ainda não será enviada nenhuma mensagem.")
            }
        }
        .navigationViewStyle(.stack)
        .tint(accent)
        .accessibilityAction(.escape) { cancel() }
    }

    private func preview(_ draft: ShareDraft) -> some View {
        VStack(spacing: 12) {
            if draft.item.kind == .link {
                Label("Ligação", systemImage: "link").foregroundStyle(.secondary)
            }
            Text(verbatim: String(decoding: draft.item.data, as: UTF8.self))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("share.preview")
    }

    private func compose(_ draft: ShareDraft) -> some View {
        let valid = (try? draft.withComment(state.comment)) != nil
        return VStack(spacing: 0) {
            Divider()
            if draft.item.name != nil || draft.preview != nil {
                HStack(alignment: .center, spacing: 8) {
                    if let bitmap = draft.preview {
                        Image(decorative: bitmap, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(minHeight: 40, maxHeight: 60)
                            .overlay {
                                if draft.item.kind == .video {
                                    Image(systemName: "film").foregroundStyle(.white).shadow(radius: 2)
                                }
                            }
                    } else {
                        Image(systemName: "doc.fill")
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 30, height: 30)
                            .foregroundColor(Color(uiColor: .tertiaryLabel))
                            .padding(.leading, 4)
                    }
                    if let name = draft.item.name {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: name).lineLimit(2)
                            Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(draft.item.data.count),
                                                                     countStyle: .file))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(.vertical, 1)
                .frame(minHeight: 54)
                .background(Color(.tertiarySystemBackground))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("share.preview")
                Divider()
            }
            if !valid {
                Text("Reduz o comentário para o conteúdo caber numa mensagem.")
                    .font(.footnote).foregroundStyle(.red)
            }
            HStack {
                comment
                    .contentShape(Rectangle())
                    .disabled(state.saving)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("share.comment")
                Group {
                    if state.saving {
                        ProgressView().accessibilityLabel("A guardar…")
                    } else {
                        Button { confirming = true } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .resizable()
                        }
                        .disabled(!valid)
                        .accessibilityLabel("Guardar para o XauXat")
                        .accessibilityIdentifier("share.save")
                    }
                }
                .frame(width: 28, height: 28)
                .padding(6)
            }
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(.secondary, lineWidth: 0.5).opacity(0.7)
            )
            .padding(8)
        }
        .background(.thinMaterial)
    }

    @ViewBuilder private var comment: some View {
        let value = Binding(get: { state.comment }, set: { next in
            guard next.utf8.count <= XauSharedItem.maxCommentBytes else {
                state.problem = "Não foi possível inserir o comentário. Escolhe um texto mais curto."
                return
            }
            state.problem = nil
            state.comment = next
        })
        if #available(iOSApplicationExtension 16.0, *) {
            TextField("Comentário", text: value, axis: .vertical).lineLimit(6)
        } else {
            TextField("Comentário", text: value)
        }
    }
}
