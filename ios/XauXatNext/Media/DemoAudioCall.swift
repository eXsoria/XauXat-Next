// XauXat Next · audio-only visual session, based on the 368 ActiveCallView
// and IncomingCallView. No CallKit, microphone, camera, relay or remote party.
import SwiftUI

struct DemoAudioCall: View {
    let name: String
    let incoming: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var started: Date?
    @State private var muted = false
    @State private var route = "Auscultador"
    @State private var showEffects = false
    @State private var mask: DemoPreset = .original
    @State private var ambience = "Desligado"
    @State private var expired = false

    var body: some View {
        ZStack {
            Color(red: 0.09, green: 0.075, blue: 0.055).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Chamada de áudio · Demonstração").font(.footnote)
                Text("Sem ligação nem microfone").font(.caption).opacity(0.75)
                Spacer()
                XauXatAvatar(name: name, size: 110)
                Text(name).font(.title.bold())
                if let started {
                    Text(started, style: .timer).monospacedDigit()
                } else {
                    Text(expired ? "Chamada expirada" : incoming ? "Chamada recebida" : "A ligar…")
                }
                Spacer()
                if started != nil {
                    HStack(spacing: 20) {
                        Button { muted.toggle() } label: { symbol(muted ? "mic.slash.fill" : "mic.fill") }
                            .accessibilityLabel(muted ? "Reativar microfone" : "Silenciar")
                        Button { showEffects = true } label: {
                            Image("xauxat-mask").resizable().scaledToFit().frame(width: 34, height: 34)
                                .frame(width: 60, height: 60).background(Color.white.opacity(0.2), in: Circle())
                        }.accessibilityLabel("Efeitos de voz")
                        Menu {
                            Picker("Saída de áudio", selection: $route) {
                                ForEach(["Auscultador", "Altifalante", "Bluetooth"], id: \.self) { Text($0) }
                            }
                        } label: { symbol(route == "Auscultador" ? "speaker.wave.1.fill" : "speaker.wave.2.fill") }
                        .accessibilityLabel("Saída de áudio")
                    }
                    Text("\(route) · \(mask.rawValue) · \(ambience)").font(.caption)
                }
                HStack(spacing: 50) {
                    Button { dismiss() } label: { symbol("phone.down.fill", .red) }
                        .accessibilityIdentifier("call.end")
                        .accessibilityLabel("Terminar")
                    if incoming && started == nil && !expired {
                        Button { started = Date() } label: { symbol("phone.fill", .green) }.accessibilityLabel("Atender")
                    }
                }.padding(.vertical, 24)
            }.foregroundColor(.white)
        }
        .task {
            do { try await Task.sleep(nanoseconds: incoming ? 20_000_000_000 : 1_000_000_000) } catch { return }
            if incoming { expired = started == nil } else { started = Date() }
        }
        .onChange(of: phase) { if $0 == .background { dismiss() } }
        .sheet(isPresented: $showEffects) {
            NavigationView {
                XauXatSettingsList(isForm: true) {
                    Picker("Máscara", selection: $mask) {
                        ForEach(DemoPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline).accessibilityIdentifier("call.voiceMask.enabled")
                    Picker("Ambiente", selection: $ambience) {
                        ForEach(["Desligado", "Chuva", "Trânsito"], id: \.self) { Text($0) }
                    }.accessibilityIdentifier("call.ambience")
                    Text("Só altera os controlos da chamada simulada.").font(.footnote)
                }
                .navigationTitle("Efeitos de voz")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { showEffects = false } } }
            }.navigationViewStyle(.stack)
        }
    }

    private func symbol(_ name: String, _ fill: Color = .white.opacity(0.2)) -> some View {
        Image(systemName: name).font(.title2).frame(width: 60, height: 60).background(fill, in: Circle())
    }
}
