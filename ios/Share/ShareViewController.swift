// Adapted from eXsoria/XauXat 141caa446, SimpleX SE/ShareView.swift.
// Created by Levitating Pineapple on 09/07/2024.
// Copyright © 2024 SimpleX Chat. All rights reserved.
// 2026-12-22 · Standalone extension UI. See ios/NOTICE.md and LICENSE.reference.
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
    @State private var unavailable = false

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                search
                List {
                    Text("A partilha para o XauXat ainda não está disponível nesta versão. Nada foi enviado.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.insetGrouped)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Partilhar")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", action: close)
                        .accessibilityIdentifier("share.cancel")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { compose }
            .alert("not implemented", isPresented: $unavailable) {
                Button("OK", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
        .accessibilityAction(.escape) { close() }
    }

    // Keep unavailable actions as buttons so no search or comment is collected.
    private var search: some View {
        Button { unavailable = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                Text("Pesquisar")
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityIdentifier("share.search")
    }

    private var compose: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button { unavailable = true } label: {
                    Text("Comentário")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("share.comment")
                Button { unavailable = true } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .resizable()
                        .frame(width: 28, height: 28)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Enviar")
                .accessibilityIdentifier("share.send")
            }
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.secondary, lineWidth: 0.5).opacity(0.7))
            .padding(8)
        }
        .background(.thinMaterial)
    }
}
