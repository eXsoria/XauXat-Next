// ChatWallpaperEditorSheet and ChatWallpaperEditor, XauXat 370.
// Adapted for local direct conversations. See ios/NOTICE.md.
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
struct XauConversationThemeButton: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let willPresent: () -> Void
    @EnvironmentObject private var appearance: XauChatAppearance
    @Environment(\.colorScheme) private var scheme
    @State private var showing = false

    var body: some View {
        let current = appearance.current(chat, in: bookmark)
        Button {
            willPresent()
            if appearance.failed {
                Task { await appearance.read(chat, in: bookmark) }
            } else if current != nil {
                showing = true
            }
        } label: {
            Label(appearance.failed ? "Tema da conversa · Tentar novamente" : "Tema da conversa",
                  systemImage: "photo")
                .foregroundColor(XauXatPalette(scheme).ink)
        }
        .disabled(current == nil && !appearance.failed)
        .accessibilityIdentifier("people.theme")
        .sheet(isPresented: $showing) {
            if let current {
                XauConversationThemeEditor(chat: chat, bookmark: bookmark, original: current, scheme: scheme)
                    .environmentObject(appearance)
                    .id(ObjectIdentifier(bookmark))
            }
        }
    }
}

@MainActor
private struct XauConversationThemeEditor: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @EnvironmentObject private var appearance: XauChatAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var original: ConversationTheme
    @State private var draft: ConversationTheme
    @State private var mode: ConversationTheme.Mode
    @State private var picker: Selection?
    @State private var progress: Progress?
    @State private var request: UUID?
    @State private var saving: Task<Void, Never>?
    @State private var issue: String?

    private struct Selection: Identifiable {
        let id = UUID()
        let mode: ConversationTheme.Mode
    }

    init(chat: PairedConversation, bookmark: ConversationBookmark, original: ConversationTheme, scheme: ColorScheme) {
        self.chat = chat
        self.bookmark = bookmark
        _original = State(initialValue: original)
        _draft = State(initialValue: original)
        _mode = State(initialValue: original.light == original.dark ? .both : scheme == .dark ? .dark : .light)
    }

    private var active: Bool { scene == .active && chat.themeAccess(in: bookmark) != nil }
    private var dark: Bool { mode == .both ? scheme == .dark : mode == .dark }
    private var previewScheme: ColorScheme { dark ? .dark : .light }
    private var style: ConversationTheme.Style { draft.style(dark: dark) }

    var body: some View {
        NavigationView {
            XauXatSettingsList {
                if active {
                    Section {
                        preview
                        Picker("Aplicar a", selection: $mode) {
                            Text("Ambos").tag(ConversationTheme.Mode.both)
                            Text("Claro").tag(ConversationTheme.Mode.light)
                            Text("Escuro").tag(ConversationTheme.Mode.dark)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("theme.mode")
                    } footer: {
                        Text("O tema fica só nesta conversa, neste dispositivo.")
                    }
                    wallpaper
                    colors
                    Section {
                        Button("Repor tema da aplicação") { draft.apply(to: mode) { $0 = .init() } }
                            .accessibilityIdentifier("theme.reset")
                    }
                }
            }
            .disabled(saving != nil || request != nil)
            .overlay { if saving != nil || request != nil { ProgressView() } }
            .navigationTitle("Tema da conversa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }.disabled(saving != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar", action: save)
                        .disabled(!active || draft == original || saving != nil || request != nil)
                        .accessibilityIdentifier("theme.save")
                }
            }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .interactiveDismissDisabled(saving != nil)
        .sheet(item: $picker) { selection in
            XauSinglePhotoPicker { provider in
                guard picker?.id == selection.id else { return }
                picker = nil
                if let provider, active { load(provider, selection: selection) }
            }
        }
        .alert("Tema da conversa", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(issue ?? "") }
        .onChange(of: active) { if !$0 { cancel() } }
        .onDisappear(perform: cancel)
    }

    private var preview: some View {
        VStack(spacing: 12) {
            Text("Mensagem recebida")
                .modifier(ChatBubbleFace(outgoing: false))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Mensagem enviada")
                .modifier(ChatBubbleFace(outgoing: true))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(22)
        .frame(minHeight: 160)
        .background(XauChatWallpaper(scheme: previewScheme, style: style))
        .environment(\.xauChatStyle, style.bubbleColors)
        .environment(\.colorScheme, previewScheme)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("theme.preview")
    }

    private var wallpaper: some View {
        Section {
            Button {
                draft.apply(to: mode) {
                    $0.wallpaper = .artwork
                    $0.background = nil
                    $0.layout = .fill
                    $0.tint = 0
                    $0.scale = 100
                }
            } label: { option("XauXat", icon: "photo", selected: style.wallpaper == .artwork) }
            Button {
                draft.apply(to: mode) {
                    $0.wallpaper = .solid
                    $0.layout = .fill
                    $0.tint = 0
                    $0.scale = 100
                }
            } label: { option("Cor lisa", icon: "square.fill", selected: style.wallpaper == .solid) }
            Button { picker = Selection(mode: mode) } label: {
                option("Escolher da fototeca", icon: "photo.on.rectangle", selected: hasPhoto)
            }
            .accessibilityIdentifier("theme.photo")
            if hasPhoto {
                Picker("Imagem", selection: field(\.layout)) {
                    Text("Preencher").tag(ConversationTheme.Layout.fill)
                    Text("Ajustar").tag(ConversationTheme.Layout.fit)
                    Text("Mosaico").tag(ConversationTheme.Layout.tile)
                }
                .pickerStyle(.segmented)
            }
            if style.wallpaper != .solid {
                slider("Escala", field: \.scale, range: 50...200)
                slider("Intensidade da cor", field: \.tint, range: 0...100)
            }
        } header: { Text("Fundo") }
    }

    private var hasPhoto: Bool {
        if case .photograph = style.wallpaper { return true }
        return false
    }

    private func option(_ title: LocalizedStringKey, icon: String, selected: Bool) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if selected { Image(systemName: "checkmark").accessibilityLabel("Selecionado") }
        }
    }

    private func field<Value>(_ path: WritableKeyPath<ConversationTheme.Style, Value>) -> Binding<Value> {
        Binding(get: { style[keyPath: path] }, set: { newValue in
            draft.apply(to: mode) { $0[keyPath: path] = newValue }
        })
    }

    private func slider(_ label: LocalizedStringKey, field path: WritableKeyPath<ConversationTheme.Style, Int>,
                        range: ClosedRange<Double>) -> some View {
        let amount = field(path)
        return VStack {
            HStack {
                Text(label)
                Spacer()
                Text("\(amount.wrappedValue)%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { Double(amount.wrappedValue) },
                                  set: { amount.wrappedValue = Int($0.rounded()) }),
                   in: range, step: 5) { Text(label) }
        }
    }

    private var colors: some View {
        Section {
            color("Cor do fundo", field: \.background, fallback: XauXatPalette(previewScheme).background)
            color("Mensagens recebidas", field: \.received,
                  fallback: ConversationTheme.Style.bubble(dark: dark, outgoing: false).color)
            color("Mensagens enviadas", field: \.sent,
                  fallback: ConversationTheme.Style.bubble(dark: dark, outgoing: true).color)
        } header: { Text("Cores") }
    }

    private func color(_ title: LocalizedStringKey, field path: WritableKeyPath<ConversationTheme.Style, ConversationTheme.RGB?>,
                       fallback: Color) -> some View {
        ColorPicker(title, selection: Binding(get: { style[keyPath: path]?.color ?? fallback }, set: { value in
            guard let rgb = ConversationTheme.RGB(value) else { return }
            draft.apply(to: mode) {
                $0[keyPath: path] = rgb
                if path == \.background, $0.wallpaper != .solid, $0.tint == 0 { $0.tint = 35 }
            }
        }), supportsOpacity: false)
    }

    private func load(_ provider: NSItemProvider, selection: Selection) {
        request = selection.id
        progress = XauAvatarPicker.load(provider) { result in
            guard active, request == selection.id else { return }
            progress = nil
            Task { @MainActor in
                let data = await Task.detached(priority: .userInitiated) {
                    result.flatMap(Self.encode)
                }.value
                guard active, request == selection.id else { return }
                request = nil
                guard let data else {
                    issue = "Não foi possível preparar a fotografia. Escolhe outra imagem."
                    return
                }
                draft.apply(to: selection.mode) {
                    $0.wallpaper = .photograph(data)
                    $0.layout = .fill
                    $0.scale = 100
                    $0.tint = 0
                }
            }
        }
    }

    // Re-encode just the selected, oriented thumbnail. Never copy the
    // provider's file, original name, EXIF or location into the theme.
    nonisolated private static func encode(_ image: CGImage) -> Data? {
        for quality in [0.8, 0.6, 0.4] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil
            ) else { return nil }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            if CGImageDestinationFinalize(destination), (1...ConversationTheme.photoLimit).contains(data.length) {
                return data as Data
            }
        }
        return nil
    }

    private func cancel() {
        request = nil
        progress?.cancel()
        progress = nil
        picker = nil
        saving?.cancel()
        saving = nil
    }

    private func save() {
        guard active, saving == nil, request == nil else { return }
        saving = Task { @MainActor in
            defer { saving = nil }
            do {
                try await appearance.save(draft, replacing: original, chat: chat, in: bookmark)
                if active, !Task.isCancelled { dismiss() }
            } catch {
                if active, !Task.isCancelled { issue = "Não foi possível guardar o tema. Volta a abrir a conversa." }
            }
        }
    }
}
