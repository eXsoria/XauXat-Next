// Adaptado de XauXatNotesView, apps/ios/Shared/Views/XauXatHomeView.swift,
// eXsoria/XauXat 141caa446 (build 368). Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

struct XauXatVaultView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var unavailable = false
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                primaryVault
                Button { unavailable = true } label: {
                    Label("Adicionar cofre", systemImage: "plus.circle")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                }
                .accessibilityIdentifier("xauxat.vault.add")

                Divider().padding(.vertical, 10)
                Text("Cofres partilhados")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button { unavailable = true } label: {
                    HStack {
                        Label("Criar cofre partilhado", systemImage: "person.2.badge.plus")
                        Spacer()
                        Text(verbatim: "Plus").font(.caption.bold()).foregroundStyle(palette.muted)
                    }
                    .font(.headline)
                    .padding(.vertical, 16)
                }
                .accessibilityIdentifier("xauxat.vault.createShared")
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 22)
        }
        .xauUnavailable($unavailable)
    }

    // The primary entry is a menu, never a stored folder or a PIN prompt.
    private var primaryVault: some View {
        HStack(spacing: 12) {
            Button { unavailable = true } label: {
                HStack(spacing: 14) {
                    Image(systemName: "lock.square.fill")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(palette.ivoryInk)
                        .frame(width: 50, height: 50)
                        .background(palette.ivory, in: Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Cofre")
                            .font(.headline)
                            .lineLimit(1)
                        Text("Cofre indisponível")
                            .font(.subheadline)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("xauxat.vault.primary")
            .contextMenu {
                Button { unavailable = true } label: {
                    Label("Selecionar mais", systemImage: "checkmark.circle")
                }
            }
            Menu {
                Button { unavailable = true } label: {
                    Label("Editar cofre", systemImage: "pencil")
                }
                Button { unavailable = true } label: {
                    Label("Alterar PIN do cofre", systemImage: "key")
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Opções do cofre")
            .accessibilityIdentifier("xauxat.vault.options")
        }
    }
}
