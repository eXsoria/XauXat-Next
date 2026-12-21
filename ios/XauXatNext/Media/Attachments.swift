// XauXat 141caa446 · ComposeView, ComposeImageView and ComposeFileView.
// Local sample gallery and sheet flow. See Media.md for provenance.
import SwiftUI

enum MediaPanel: String, Identifiable {
    case gallery, camera, file, video, code, files, mask, share
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .camera: return "Câmara"
        case .video: return "Vídeo"
        case .file: return "Documento"
        case .gallery: return "Fotografias"
        case .code: return "Código do conteúdo"
        case .files: return "Ficheiros"
        case .mask: return "Efeitos de voz"
        case .share: return "Partilhar"
        }
    }
}

struct SampleThumbnail: View {
    let asset: DemoAsset
    var body: some View {
        let color: Color = asset.label == "Ilha" || asset.label == "Bosque" ? .green :
            asset.label == "Noite" ? .indigo : .blue
        ZStack {
            LinearGradient(colors: [color.opacity(0.55), color.opacity(0.95)], startPoint: .top, endPoint: .bottomTrailing)
            if asset.kind == .sticker && asset.symbol.isEmpty {
                Text(asset.label).font(.system(size: 42))
            } else {
                Image(systemName: asset.symbol).font(.largeTitle).foregroundColor(.white)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityLabel(asset.label)
    }
}

struct DemoPicker: View {
    let panel: MediaPanel
    let choose: ([DemoAsset]) -> Void
    @State private var selected = [DemoAsset]()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var assets: [DemoAsset] {
        switch panel {
        case .file: return [DemoAsset(kind: .file, label: "Percurso.pdf", symbol: "doc.fill"),
                            DemoAsset(kind: .file, label: "Lista.txt", symbol: "doc.text.fill")]
        case .video: return [DemoAsset(kind: .video, label: "Passeio.mov", symbol: "play.circle.fill", duration: 12)]
        case .camera: return Array(DemoAsset.gallery.prefix(1))
        default: return DemoAsset.gallery
        }
    }

    var body: some View {
        NavigationView {
            XauXatSettingsPage(spacing: 12) {
                Text("Amostras locais. Esta demonstração não acede à câmara, à galeria ou aos teus ficheiros.")
                    .font(.footnote).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: panel == .camera ? 250 : 120))]) {
                    ForEach(assets) { item in
                        Button {
                            if panel != .gallery { choose([item]); dismiss(); return }
                            if let i = selected.firstIndex(of: item) { selected.remove(at: i) }
                            else { selected.append(item) }
                        } label: {
                            VStack {
                                SampleThumbnail(asset: item).aspectRatio(1, contentMode: .fit)
                                    .overlay(alignment: .topTrailing) {
                                        if let i = selected.firstIndex(of: item) {
                                            Text("\(i + 1)").bold().padding(8)
                                                .background(.regularMaterial, in: Circle()).padding(6)
                                        }
                                    }
                                Text(item.label).font(.footnote)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("media.sample.\(item.label)")
                    }
                }
            }
            .navigationTitle(panel.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if panel == .gallery {
                        Button("Adicionar (\(selected.count))") { choose(selected); dismiss() }
                            .disabled(selected.isEmpty)
                            .accessibilityIdentifier("media.pick")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct AttachmentStrip: View {
    let assets: [DemoAsset]
    let locked: Bool
    @Binding var policy: DemoMedia.Policy
    let cancel: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(assets) { item in
                            SampleThumbnail(asset: item).frame(width: 76, height: 60)
                            if item.kind != .photo { Text(item.label).font(.callout) }
                        }
                    }
                }
                Button(action: cancel) { Image(systemName: "multiply").frame(width: 44, height: 44) }
                    .accessibilityLabel("Remover anexo")
            }
            if assets.first?.kind == .photo && !locked {
                HStack {
                    Text("Modo de fotografia").font(.subheadline.weight(.medium))
                    Spacer()
                    Menu {
                        Button { policy = .normal } label: { Label("Normal", systemImage: "photo") }
                        Button { policy = .once(save: false) } label: { Label("Ver uma vez", systemImage: "1.circle") }
                        Button { policy = .hold } label: { Label("Manter premido", systemImage: "hand.tap") }
                    } label: {
                        switch policy {
                        case .normal: Label("Normal", systemImage: "photo")
                        case .once: Label("Ver uma vez", systemImage: "1.circle")
                        case .hold: Label("Manter premido", systemImage: "hand.tap")
                        }
                    }
                    .accessibilityIdentifier("media.mode")
                }
                if case .once(let save) = policy {
                    Toggle("Permitir guardar", isOn: Binding(get: { save }, set: { policy = .once(save: $0) }))
                        .font(.subheadline)
                }
            }
        }
        .padding(12)
        .background(XauXatPalette(scheme).surface)
    }
}

struct ContentCodeSheet: View {
    let save: (DemoCode) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var confirmation = ""
    @State private var limit: Int? = 5
    @State private var erase = false

    var body: some View {
        NavigationView {
            XauXatSettingsList(isForm: true) {
                Section {
                    SecureField("Código", text: $value).privacySensitive().accessibilityIdentifier("media.code")
                    SecureField("Confirmar código", text: $confirmation).privacySensitive().accessibilityIdentifier("media.confirm")
                } header: {
                    Text("Proteger conteúdo")
                } footer: {
                    Text("Usa um código fictício de 4 a 128 bytes. O conteúdo e o código ficam apenas em memória, sem cifragem.")
                }
                Section {
                    Picker("Máximo de tentativas", selection: $limit) {
                        ForEach([3,5,10], id: \.self) { Text("\($0) tentativas").tag(Optional($0)) }
                        Text("Sem limite").tag(nil as Int?)
                    }
                    Toggle("Destruir após a última tentativa falhada", isOn: $erase)
                        .disabled(limit == nil)
                        .onChange(of: limit) { if $0 == nil { erase = false } }
                } footer: {
                    Text("Apenas se aplica ao exemplo desta sessão.")
                }
                if !confirmation.isEmpty && value != confirmation {
                    Text("Os códigos não coincidem.").foregroundColor(.red)
                }
            }
            .navigationTitle("Código do conteúdo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Proteger") {
                        save(DemoCode(value: value, limit: limit, erase: erase))
                        dismiss()
                    }
                    .disabled(value != confirmation || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(4...128).contains(value.utf8.count))
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(!value.isEmpty || !confirmation.isEmpty)
    }
}
