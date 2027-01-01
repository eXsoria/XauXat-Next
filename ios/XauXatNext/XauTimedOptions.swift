// UI from eXsoria/XauXat 8d263036, Helpers/CustomTimePicker.swift (spaced4ndy, SimpleX Chat 2023) and Chat/ComposeMessage/SendMessageView.swift. AGPL-3.0, see ios/NOTICE.md.
// XauXat 0.0.1 (370) SendMessageView and CustomTimePicker.
// See ios/NOTICE.md for provenance. Only a duration is persisted here.
import SwiftUI

struct XauTimedOptions: ViewModifier {
    typealias Selection = ConversationTimed.Selection
    @Binding var prompt: Selection?
    @Binding var custom: Selection?
    @AppStorage("XauTimedMessageDuration") private var lastDuration = 0
    let suggestion: Int?
    let enabled: Bool
    let send: (Selection, Int) -> Void

    init(prompt: Binding<Selection?>, custom: Binding<Selection?>, suggestion: Int?,
         enabled: Bool, send: @escaping (Selection, Int) -> Void) {
        _prompt = prompt
        _custom = custom
        self.suggestion = suggestion
        self.enabled = enabled
        self.send = send
    }

    private var choosing: Binding<Bool> {
        Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Enviar mensagem temporária", isPresented: choosing,
                                titleVisibility: .visible, presenting: prompt) { selection in
                Button("30 segundos") { send(selection, 30) }.disabled(!enabled)
                Button("1 minuto") { send(selection, 60) }.disabled(!enabled)
                Button("5 minutos") { send(selection, 300) }.disabled(!enabled)
                Button("Tempo personalizado") { custom = selection }.disabled(!enabled)
                Button("Cancelar", role: .cancel) {}
            }
            .sheet(item: $custom) { selection in
                let picker = XauTimedPicker(seconds: lastDuration > 0 ? lastDuration : suggestion ?? 300,
                                            enabled: enabled) { seconds in
                    lastDuration = seconds
                    send(selection, seconds)
                }
                if #available(iOS 16, *) {
                    picker.presentationDetents([.medium])
                } else {
                    picker
                }
            }
    }
}

struct XauTimedPicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var count: Int
    @State private var unit: TimedUnit
    private let suggestion: Int
    let enabled: Bool
    let send: (Int) -> Void

    init(seconds: Int, enabled: Bool, send: @escaping (Int) -> Void) {
        let value = TimedUnit.components(seconds)
        _count = State(initialValue: value.count)
        _unit = State(initialValue: value.unit)
        suggestion = seconds
        self.enabled = enabled
        self.send = send
    }

    private var selectedUnit: Binding<TimedUnit> {
        Binding(get: { unit }, set: { next in
            count = min(count, next.maximum)
            unit = next
        })
    }

    var body: some View {
        NavigationView {
            List {
                Section("Apagar após") {
                    HStack(spacing: 0) {
                        Picker("Duração", selection: $count) {
                            ForEach(unit.choices(suggestion: suggestion), id: \.self) { value in
                                Text(verbatim: String(value)).tag(value)
                            }
                        }
                        .accessibilityLabel("Duração")
                        .accessibilityIdentifier("composer.timed.count")
                        .id(unit)
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .compositingGroup()
                        .clipped()
                        Picker("Unidade de tempo", selection: selectedUnit) {
                            ForEach(TimedUnit.allCases, id: \.self) { value in
                                Text(verbatim: value.label(count)).tag(value)
                            }
                        }
                        .accessibilityLabel("Unidade de tempo")
                        .accessibilityIdentifier("composer.timed.unit")
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .compositingGroup()
                        .clipped()
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
            .listStyle(.insetGrouped)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        guard enabled, unit.choices(suggestion: suggestion).contains(count) else { return }
                        let seconds = count * unit.rawValue
                        send(seconds)
                        dismiss()
                    } label: {
                        Text("Enviar").fontWeight(.medium)
                    }
                    .disabled(!enabled || !unit.choices(suggestion: suggestion).contains(count))
                    .accessibilityIdentifier("composer.timed.send")
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
