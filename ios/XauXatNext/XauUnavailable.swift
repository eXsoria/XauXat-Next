// Keep unavailable actions visible without opening a simulated flow.
import SwiftUI

extension View {
    func xauUnavailable(_ isPresented: Binding<Bool>) -> some View {
        alert("not implemented", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        }
    }
}
