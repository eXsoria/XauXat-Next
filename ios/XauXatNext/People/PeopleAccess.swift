// Independent adaptation of NewChatView and GroupLinkView, XauXat 141caa446 (368).
// 2026-12-21 · In-memory examples only. See ios/LICENSE.reference and People.md.

import SwiftUI

struct PeopleAccess: View {
    @Binding var inbox: DemoInbox
    let groupID: String?
    @State private var incognito = false
    @State private var protected = false
    @State private var timed = false
    @State private var deadline = Date().addingTimeInterval(86400)
    @State private var batch = false
    @State private var count = 1
    @State private var failed = false
    @State private var revoking: UUID?
    @State private var showCode: UUID?

    private var group: DemoThread? { inbox.threads.first { $0.id == groupID } }
    private var invites: [PeopleInvite] { inbox.peopleInvites.filter { $0.groupID == groupID } }
    private var available: Int {
        let reserved = invites.filter { $0.refusal(at: Date()) == nil }.reduce(0) { $0 + $1.limit - $1.uses }
        return max(0, (group?.people.available ?? 1) - reserved)
    }

    var body: some View {
        XauXatSettingsList {
            if groupID != nil && (group?.people.mayInvite != true || group?.isArchived == true || group?.isLocked == true) {
                Text("O acesso a este grupo está indisponível.")
            } else {
                if let group {
                    Section {
                        Text(group.name).font(.headline)
                        Text("Vagas disponíveis no grupo de exemplo: \(available)")
                    }
                }
                Section {
                    controls
                } footer: {
                    Text("Estes convites só funcionam na sessão atual. Para testar, abre Ler código QR e escolhe o convite.")
                }
                ForEach(invites) { invite in
                    Section {
                        Text("Acesso \(String(invite.id.uuidString.prefix(8)))")
                        Text("\(invite.uses) de \(invite.limit) utilizações")
                        if let expiry = invite.expiry {
                            Text("Validade: \(expiry.formatted(date: .abbreviated, time: .shortened))")
                        }
                        if let refusal = invite.refusal(at: Date()) {
                            Text(refusal).foregroundStyle(.secondary)
                        } else {
                            PeopleQR(payload: invite.payload, shareLink: invite.demoLink)
                            if let code = invite.code {
                                Button(showCode == invite.id ? "Ocultar código" : "Ver código") {
                                    showCode = showCode == invite.id ? nil : invite.id
                                }
                                if showCode == invite.id {
                                    Text(code).monospacedDigit().textSelection(.enabled).privacySensitive()
                                    Text("Partilha o código separadamente.").font(.footnote)
                                }
                            }
                            Button("Revogar convite", role: .destructive) { revoking = invite.id }
                        }
                    }
                }
            }
        }
        .navigationTitle(groupID == nil ? "Código QR privado" : "Convites do grupo")
        .alert("Revogar convite?", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
               presenting: revoking) { id in
            Button("Revogar", role: .destructive) {
                if let i = inbox.peopleInvites.firstIndex(where: { $0.id == id }) {
                    inbox.peopleInvites[i].revoked = true
                    inbox.peopleInvites[i].code = nil
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("Deixará de ser possível usar este convite.")
        }
        .alert("Verifica a validade e a capacidade disponível.", isPresented: $failed) {
            Button("Fechar", role: .cancel) {}
        }
    }

    @ViewBuilder private var controls: some View {
        if groupID == nil {
            Toggle("Incógnito", isOn: $incognito)
        } else {
            Toggle("Gerar acessos individuais", isOn: $batch)
                .disabled(!batch && available < 2)
                .onChange(of: batch) { enabled in count = enabled ? 2 : 1 }
            Stepper(batch ? "Acessos: \(count)" : "Utilizações máximas: \(count)",
                    value: $count, in: (batch ? 2 : 1)...max(batch ? 2 : 1, available))
        }
        Toggle("Definir validade", isOn: $timed)
        if timed {
            DatePicker("Válido até", selection: $deadline, in: Date()...)
            if deadline <= Date() { Text("Escolhe uma data futura.").foregroundStyle(.red) }
        }
        Toggle("Exigir código de acesso", isOn: $protected)
        Button(batch ? "Criar acessos individuais" : "Criar convite") {
            if inbox.createAccess(groupID: groupID, incognito: incognito, limit: count, batch: batch,
                                  expiry: timed ? deadline : nil, protected: protected) {
                showCode = nil
                batch = false
                count = 1
            } else { failed = true }
        }
        .accessibilityIdentifier("people.makeInvite")
        .disabled((timed && deadline <= Date()) || (groupID != nil && count > available))
    }
}
