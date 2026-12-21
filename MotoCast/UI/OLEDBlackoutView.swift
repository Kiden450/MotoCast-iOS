import SwiftUI
import UIKit

/// Capa OLED negra absoluta (#000000) con brillo al mínimo para usar mientras conduces
/// si prefieres no bloquear el botón lateral. Doble toque para salir.
struct OLEDBlackoutView: View {
    @Binding var isPresented: Bool
    @State private var previousBrightness: CGFloat = 0.5
    @State private var showHint = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if showHint {
                VStack(spacing: 12) {
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text("Doble toque para volver")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(0.28))
                    Text("MotoCast sigue proyectando a tu moto")
                        .font(.caption)
                        .foregroundStyle(Color.emeraldAccent.opacity(0.4))
                }
            }
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            isPresented = false
        }
        .onAppear {
            previousBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 0.0
            UIApplication.shared.isIdleTimerDisabled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                withAnimation(.easeOut(duration: 0.8)) {
                    showHint = false
                }
            }
        }
        .onDisappear {
            UIScreen.main.brightness = previousBrightness
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
