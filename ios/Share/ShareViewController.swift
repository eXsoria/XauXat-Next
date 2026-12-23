// Adapted from eXsoria/XauXat b69f3e3b6, SimpleX SE/ShareViewController.swift.
// Created by Levitating Pineapple on 08/07/2024.
// Copyright © 2024 SimpleX Chat. All rights reserved.
// 2026-12-23 · Local encrypted handoff. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI
import UIKit

@MainActor
final class ShareViewController: UIViewController {
    private let state = ShareState()
    private var target: XauShareInbox.Destination?
    private var loading: Progress?
    private var saving: Task<Void, Never>?
    private var finished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let content = ShareView(state: state, cancel: { [weak self] in self?.cancel() },
                                save: { [weak self] in self?.save() })
        let host = UIHostingController(rootView: content)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        // Never ask the host for input items or even provider metadata until
        // a consenting profile has published its receiving key.
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let destination = try XauShareInbox.destination()
                await self?.prepare(destination)
            } catch {
                await self?.unavailable(error as? XauShareInbox.Failure)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || parent?.isBeingDismissed == true { cancel() }
    }

    private func unavailable(_ failure: XauShareInbox.Failure?) {
        guard !finished else { return }
        target = nil
        if case .full = failure {
            state.failed("A caixa de partilha está cheia. Abre o XauXat e revê os itens guardados.")
        } else {
            state.unavailable()
        }
    }

    private func prepare(_ destination: XauShareInbox.Destination) {
        guard !finished else { return }
        target = destination
        guard let items = extensionContext?.inputItems, items.count == 1,
              let item = items.first as? NSExtensionItem, (item.attachments?.count ?? 0) <= 1 else {
            state.failed("Escolhe apenas um item para partilhar.")
            return
        }
        do {
            if let provider = item.attachments?.first {
                let representation = try ShareRepresentation(provider)
                loading = representation.load(provider) { [weak self] result in
                    Task { @MainActor in self?.received(result) }
                }
            } else if let value = item.attributedContentText {
                guard value.length <= XauSharedItem.maxTextBytes else { throw ShareInput.Issue.tooLong }
                let data = Data(value.string.utf8)
                guard data.count <= XauSharedItem.maxTextBytes else { throw ShareInput.Issue.tooLong }
                received(.success(try ShareDraft(kind: .text, data: data)))
            } else {
                throw ShareInput.Issue.unsupported
            }
        } catch {
            received(.failure(error as? ShareInput.Issue ?? .unsupported))
        }
    }

    private func received(_ result: Result<ShareDraft, ShareInput.Issue>) {
        guard !finished, state.draft == nil else { return }
        loading = nil
        switch result {
        case .success(let draft):
            state.draft = draft
        case .failure(let issue):
            switch issue {
            case .tooLarge: state.failed("Escolhe um ficheiro com até 8 MB.")
            case .tooLong: state.failed("O texto é demasiado longo. Partilha um trecho mais curto.")
            case .unsupported: state.failed("Escolhe um texto, uma ligação web, uma fotografia, um vídeo ou um documento.")
            case .unreadable: state.failed("Não foi possível abrir o item. Volta à aplicação de origem e tenta novamente.")
            }
        }
    }

    private func save() {
        guard !finished, saving == nil, let target, let draft = state.draft else { return }
        guard let item = try? draft.withComment(state.comment) else {
            state.problem = "Revê o comentário ou reduz o tamanho do texto."
            return
        }
        state.problem = nil
        state.saving = true
        isModalInPresentation = true
        saving = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try XauShareInbox.save(item, to: target)
                // A cancellation racing with commit cannot undo a saved item.
                await self?.finish(saved: true)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    await self?.finish(saved: false)
                } else {
                    await self?.failedSave(error as? XauShareInbox.Failure)
                }
            }
        }
    }

    private func failedSave(_ failure: XauShareInbox.Failure?) {
        guard !finished else { return }
        saving = nil
        isModalInPresentation = false
        state.saving = false
        switch failure {
        case .unavailable, .full:
            unavailable(failure)
        case .invalid:
            state.problem = "Revê o conteúdo e o comentário antes de guardares."
        default:
            state.problem = "Não foi possível guardar. Tenta novamente."
        }
    }

    private func cancel() {
        guard !finished else { return }
        if let saving {
            saving.cancel()
            return
        }
        finish(saved: false)
    }

    private func finish(saved: Bool) {
        guard !finished else { return }
        finished = true
        loading?.cancel()
        loading = nil
        saving = nil
        target = nil
        state.clear()
        if saved {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        } else {
            extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain,
                                                               code: NSUserCancelledError))
        }
    }
}
