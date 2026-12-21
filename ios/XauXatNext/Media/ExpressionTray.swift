// Adapted from XauXatExpressionsView and XauXatExpressionLibrary 141caa446.
// Profile-scoped samples and keyboard layout, without Photos, Files or network.
import SwiftUI

struct ExpressionTray: View {
    @Binding var library: DemoExpressions
    @Binding var kind: DemoAsset.Kind?
    let player: DemoPlayer
    let choose: (DemoAsset) -> Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var pack = 0
    @State private var query = ""
    @State private var adding = false
    private let icons = ["square.grid.2x2", "clock", "star", "face.smiling", "square.stack"]
    private let labels: [LocalizedStringKey] = ["Todos", "Recentes", "Favoritos", "XauXat", "O meu pacote"]

    private var visible: [DemoAsset] {
        let items = library.items.filter { $0.kind == kind && (query.isEmpty || $0.label.localizedStandardContains(query)) }
        switch pack {
        case 1: return library.recent.compactMap { id in items.first { $0.id == id } }
        case 2: return items.filter { library.favorites.contains($0.id) }
        case 3: return items.filter { !$0.personal }
        case 4: return items.filter { $0.personal }
        default: return items
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(icons.indices, id: \.self) { i in
                            Button { pack = i } label: {
                                Image(systemName: icons[i]).frame(width: 32, height: 32)
                                    .background(Color.secondary.opacity(i == pack ? 0.18 : 0), in: Circle())
                            }
                            .accessibilityLabel(Text(labels[i]))
                            .accessibilityAddTraits(i == pack ? .isSelected : [])
                        }
                    }
                }
                Button { adding = true } label: { Image(systemName: "plus.circle").font(.title3) }
                    .accessibilityLabel("Adicionar amostra")
                    .disabled(library.items.count >= 100)
                Button { kind = nil } label: { Image(systemName: "chevron.down") }
                    .accessibilityLabel("Fechar autocolantes e sons")
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Pesquisar neste dispositivo", text: $query)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("Limpar pesquisa")
                }
            }
            .padding(8).background(Color.secondary.opacity(0.08)).cornerRadius(10)
            .padding(.horizontal, 12).padding(.vertical, 6)
            ScrollView {
                if visible.isEmpty { Text("Sem itens. Usa + para adicionar.").font(.subheadline).padding() }
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visible) { item in tile(item) }
                }.padding(.horizontal, 12).padding(.vertical, 8)
            }.accessibilityIdentifier("expression-items")
            Divider()
            HStack(spacing: 24) {
                Button { kind = .sticker; pack = 0 } label: { Label("Autocolantes", systemImage: "square.on.square") }
                Button { kind = .sound; pack = 0 } label: { Label("Sons", systemImage: "waveform") }
            }
            .frame(maxWidth: .infinity).padding(.vertical, 8)
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .frame(height: 288)
        .onDisappear { player.stop() }
        .sheet(isPresented: $adding) {
            DemoPicker(panel: kind == .sticker ? .gallery : .file) { samples in
                for item in samples where library.items.count < 100 {
                    let sticker = kind == .sticker
                    let label = sticker ? item.label : "Som \(library.items.count + 1)"
                    library.items.append(DemoAsset(kind: sticker ? .sticker : .sound, label: label,
                                                   symbol: sticker ? item.symbol : "waveform", personal: true))
                }
                pack = 4
                query = ""
            }
        }
    }

    private var columns: [GridItem] {
        if kind == .sound && dynamicTypeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: kind == .sticker ? 76 : 120))]
    }

    private func tile(_ item: DemoAsset) -> some View {
        let favorite = library.favorites.contains(item.id)
        return VStack(spacing: 6) {
            if item.kind == .sound {
                Button { player.play(item.label) } label: { Label(item.label, systemImage: "play.circle") }
                    .accessibilityLabel("Ouvir \(item.label)")
            }
            Button {
                player.stop()
                if choose(item) {
                    library.record(item)
                    kind = nil
                }
            } label: {
                if item.kind == .sound { Text("Selecionar").font(.caption) }
                else if item.symbol.isEmpty { Text(item.label).font(.system(size: 42)) }
                else { SampleThumbnail(asset: item).frame(width: 58, height: 58) }
            }
            .accessibilityIdentifier("expression.\(item.label)")
            Button {
                if favorite { library.favorites.remove(item.id) }
                else { library.favorites.insert(item.id) }
            } label: { Image(systemName: favorite ? "star.fill" : "star").font(.caption) }
            .accessibilityLabel(favorite ? "Retirar dos favoritos" : "Adicionar aos favoritos")
        }
    }
}
