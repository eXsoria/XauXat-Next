// Interface de partilha da build 368, eXsoria/XauXat 141caa446, SimpleX SE/ShareView.swift.
// Created by Levitating Pineapple on 09/07/2024.
// Copyright © 2024 SimpleX Chat. All rights reserved.
// 21-12-2026 · Adaptação isolada ao Next. Ver ios/LICENSE.reference.
import SwiftUI
import UniformTypeIdentifiers
import UIKit

final class ShareViewController: UIViewController {
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        // Only inspect the declared type. Do not fetch a URL, copy a file or load the provider.
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let kind = ShareKind.detect(providers)
        let host = UIHostingController(rootView: ShareView(kind: kind) { [weak self] in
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

private enum ShareKind: String {
    case text = "Texto", link = "Ligação", image = "Fotografia", movie = "Vídeo", file = "Ficheiro"
    case invalid = "Partilha indisponível"

    static func detect(_ providers: [NSItemProvider]) -> Self {
        guard providers.count <= 1 else { return .invalid }
        guard let provider = providers.first else { return .text }
        let kinds: [(UTType, ShareKind)] = [(.image, .image), (.movie, .movie), (.fileURL, .file),
                                            (.url, .link), (.text, .text), (.data, .file)]
        return kinds.first { provider.hasItemConformingToTypeIdentifier($0.0.identifier) }?.1 ?? .invalid
    }

    var symbol: String {
        switch self {
        case .image: return "photo"
        case .movie: return "film"
        case .link: return "link"
        case .text: return "text.alignleft"
        case .file: return "doc"
        case .invalid: return "exclamationmark.triangle"
        }
    }
}

private struct ShareView: View {
    let kind: ShareKind
    let cancel: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var search = ""
    @State private var comment = ""
    @State private var selected: String?
    @State private var prohibited = false
    private let targets = ["Inês Lopes", "Tiago Silva", "Trilhos de domingo", "Cofre principal"]

    private var matches: [String] {
        targets.filter { search.isEmpty || $0.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(matches, id: \.self) { name in
                        Button {
                            guard name != "Cofre principal", kind != .invalid else {
                                prohibited = true
                                return
                            }
                            selected = selected == name ? nil : name
                        } label: {
                            HStack {
                                Image(systemName: icon(name))
                                    .resizable().scaledToFit().frame(width: 30, height: 30)
                                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                                Text(name).foregroundColor(name == "Cofre principal" ? .secondary : .primary)
                                Spacer()
                                Image(systemName: selected == name ? "checkmark.circle.fill" : "circle")
                                    .imageScale(.large)
                                    .foregroundStyle(selected == name ? Color.accentColor : Color(uiColor: .tertiaryLabel))
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected == name ? .isSelected : [])
                    }
                } header: {
                    Text("Destinos de exemplo")
                } footer: {
                    Text("Demonstração local. O conteúdo partilhado não é lido, guardado ou enviado.")
                }
            }
            .navigationTitle("Partilhar")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Pesquisar")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar", action: cancel) } }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    Label(kind.rawValue, systemImage: kind.symbol)
                        .padding(.horizontal)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                    Divider()
                    HStack {
                        TextField("Comentário de exemplo", text: $comment)
                            .padding(.horizontal, 12)
                        Button { prohibited = true } label: {
                            Image(systemName: "arrow.up.circle.fill").resizable().frame(width: 28, height: 28)
                        }
                        .accessibilityLabel("Enviar")
                        .padding(6).disabled(true)
                    }
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 20))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.secondary, lineWidth: 0.5))
                    .padding(8)
                }
                .background(.thinMaterial)
            }
        }
        .navigationViewStyle(.stack)
        .alert("Não é possível partilhar", isPresented: $prohibited) {
            Button("Fechar", role: .cancel) {}
        } message: {
            Text("O destino ou conteúdo está indisponível nesta demonstração.")
        }
        .onChange(of: phase) { phase in
            if phase == .background { selected = nil; comment = ""; search = "" }
        }
    }

    private func icon(_ name: String) -> String {
        if name == "Cofre principal" { return "lock.square.fill" }
        return name == "Trilhos de domingo" ? "person.3.fill" : "person.crop.circle.fill"
    }
}
