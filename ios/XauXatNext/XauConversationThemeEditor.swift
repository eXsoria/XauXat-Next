// UI from eXsoria/XauXat 8d263036, UserSettings/AppearanceSettings.swift (WallpaperPresetSelector) and Helpers/ThemeModeEditor.swift. AGPL-3.0, see ios/NOTICE.md.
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
                XauConversationThemeEditor(source: chat, original: current, scheme: scheme,
                                            inherited: chat.profileTheme(in: bookmark), current: {
                    chat.themeAccess(in: bookmark) != nil
                }, persist: { value, original in
                    try await appearance.save(value, replacing: original, chat: chat, in: bookmark)
                })
                .id(ObjectIdentifier(bookmark))
            }
        }
    }
}

@MainActor
struct XauProfileThemeButton: View {
    @ObservedObject var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var show = false
    @State private var retrying = false

    var body: some View {
        if let owner = profile.slotID {
            let ticket = profile.identityGeneration
            let theme = profile.theme(for: owner)
            let palette = XauXatPalette(scheme)
            XauXatSettingsCard(palette: palette) {
                Button {
                    guard scene == .active, ticket == profile.identityGeneration, profile.slotID == owner else { return }
                    if theme != nil { show = true }
                    else {
                        retrying = true
                        Task {
                            await profile.reloadTheme(owner: owner, ticket: ticket)
                            retrying = false
                        }
                    }
                } label: {
                    XauXatSettingsRow(palette: palette, symbol: "photo",
                                      title: theme == nil ? "Tema indisponível · Tentar novamente" : "Tema das conversas",
                                      showSeparator: false)
                }
                .disabled(profile.busy || retrying || scene != .active)
                .accessibilityIdentifier("appearance.chatTheme")
            }
            .padding(.top, 14)
            .sheet(isPresented: $show) {
                if let theme {
                    XauConversationThemeEditor(source: profile, original: theme, scheme: scheme,
                                               profileWide: true, current: {
                        profile.identityGeneration == ticket && profile.theme(for: owner) != nil
                    }, persist: { value, original in
                        try await profile.saveTheme(value, replacing: original, owner: owner, ticket: ticket)
                    })
                    .id(ticket)
                }
            }
            .onChange(of: ticket) { _ in show = false }
        }
    }
}

@MainActor
private struct XauConversationThemeEditor<Source: ObservableObject>: View {
    @ObservedObject var source: Source
    let profileWide: Bool
    let inherited: ConversationTheme?
    let current: () -> Bool
    let persist: (ConversationTheme, ConversationTheme) async throws -> Void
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

    init(source: Source, original: ConversationTheme, scheme: ColorScheme,
         profileWide: Bool = false, inherited: ConversationTheme? = nil, current: @escaping () -> Bool,
         persist: @escaping (ConversationTheme, ConversationTheme) async throws -> Void) {
        self.source = source
        self.profileWide = profileWide
        self.inherited = inherited
        self.current = current
        self.persist = persist
        _original = State(initialValue: original)
        _draft = State(initialValue: original)
        _mode = State(initialValue: original.light == original.dark ? .both : scheme == .dark ? .dark : .light)
    }

    private var title: LocalizedStringKey { profileWide ? "Tema das conversas" : "Tema da conversa" }
    private var active: Bool { scene == .active && current() }
    private var dark: Bool { mode == .both ? scheme == .dark : mode == .dark }
    private var previewScheme: ColorScheme { dark ? .dark : .light }
    private var style: ConversationTheme.Style { draft.style(dark: dark) }

    var body: some View {
        NavigationView {
            XauXatSettingsList {
                if active {
                    VStack {
                        preview
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                solidButton
                                artworkButton
                                photographButton
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 10)
                    .listRowInsets(.init())
                    .listRowBackground(Color.clear)
                    Section {
                        Picker("Aplicar a", selection: $mode) {
                            Text("Ambos").tag(ConversationTheme.Mode.both)
                            Text("Claro").tag(ConversationTheme.Mode.light)
                            Text("Escuro").tag(ConversationTheme.Mode.dark)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("theme.mode")
                    } footer: {
                        if profileWide {
                            Text("Aplica-se aos grupos e conversas deste perfil sem tema próprio. O fundo fica privado e não é enviado a ninguém.")
                        } else {
                            Text("Ao personalizar, substituis o tema deste perfil só nesta conversa e nos modos escolhidos.")
                        }
                    }
                    wallpaper
                    colors
                    Section {
                        Button(profileWide ? "Repor tema da aplicação" : "Usar tema do perfil") {
                            draft.apply(to: mode) { $0 = .init() }
                        }
                            .accessibilityIdentifier("theme.reset")
                    }
                }
            }
            .disabled(saving != nil || request != nil)
            .overlay { if saving != nil || request != nil { ProgressView() } }
            .navigationTitle(title)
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
        .alert(title, isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(issue ?? "") }
        .onChange(of: active) { if !$0 { cancel() } }
        .onDisappear(perform: cancel)
    }

    private var preview: some View {
        let preview = draft.style(dark: dark, inheriting: inherited)
        return VStack(spacing: 12) {
            Text("Mensagem recebida")
                .modifier(ChatBubbleFace(outgoing: false))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Mensagem enviada")
                .modifier(ChatBubbleFace(outgoing: true))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(22)
        .frame(minHeight: 160)
        .background(XauChatWallpaper(scheme: previewScheme, style: preview))
        .environment(\.xauChatStyle, preview.bubbleColors)
        .environment(\.colorScheme, previewScheme)
        .listRowInsets(EdgeInsets())
        .accessibilityIdentifier("theme.preview")
    }

    private var solidButton: some View {
        Button {
            draft.apply(to: mode) {
                $0.wallpaper = .solid
                $0.explicitArtwork = nil
                $0.layout = .fill
                $0.tint = 0
                $0.scale = 100
            }
        } label: {
            option("Cor lisa", selected: style.wallpaper == .solid) {
                Rectangle().fill(style.background?.color ?? XauXatPalette(previewScheme).background)
            }
        }
    }

    private var artworkButton: some View {
        let checked = style.wallpaper == .artwork &&
            (profileWide || style != .init() || inherited?.style(dark: dark).wallpaper == .artwork)
        return Button {
            draft.apply(to: mode) {
                $0.wallpaper = .artwork
                $0.explicitArtwork = profileWide ? nil : true
                $0.background = nil
                $0.layout = .fill
                $0.tint = 0
                $0.scale = 100
            }
        } label: {
            option("XauXat", selected: checked) {
                XauChatWallpaper(scheme: previewScheme, style: checked ? style : .init())
            }
        }
    }

    private var photographButton: some View {
        Button { picker = Selection(mode: mode) } label: {
            option("Escolher da fototeca", selected: hasPhoto) {
                if hasPhoto {
                    XauChatWallpaper(scheme: previewScheme, style: style)
                } else {
                    Image(systemName: "plus").foregroundColor(.accentColor).frame(width: 25, height: 25)
                }
            }
        }
        .accessibilityIdentifier("theme.photo")
    }

    @ViewBuilder private var wallpaper: some View {
        if style.wallpaper != .solid {
            Section {
                if hasPhoto {
                    Picker("Imagem", selection: field(\.layout)) {
                        Text("Preencher").tag(ConversationTheme.Layout.fill)
                        Text("Ajustar").tag(ConversationTheme.Layout.fit)
                        Text("Mosaico").tag(ConversationTheme.Layout.tile)
                    }
                    .pickerStyle(.segmented)
                }
                slider("Escala", field: \.scale, range: 50...200)
                slider("Intensidade da cor", field: \.tint, range: 0...100)
            } header: { Text("Fundo") }
        }
    }

    private var hasPhoto: Bool {
        if case .photograph = style.wallpaper { return true }
        return false
    }

    private func option<Content: View>(_ title: LocalizedStringKey, selected: Bool,
                                       @ViewBuilder content: () -> Content) -> some View {
        let width: CGFloat = 80
        let radius = width / 100 * 22.5
        let border = selected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(dark ? 0.2 : 0.1)
        return ZStack { content() }
            .frame(width: width, height: width)
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(selected ? .isSelected : [])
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
                    $0.explicitArtwork = nil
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
                guard active else { return }
                try await persist(draft, original)
                if active, !Task.isCancelled { dismiss() }
            } catch {
                if active, !Task.isCancelled { issue = "Não foi possível guardar o tema. Volta a abrir o editor." }
            }
        }
    }
}
