import SwiftUI
import UIKit

/// Candado táctil para Modo 2 (CarPlay).
/// Permite alternar entre **OLED Negro Total** (0% brillo para ahorrar batería)
/// y **Candado Translúcido** (sigue mostrando un indicador sutil).
/// Solo se desbloquea haciendo **doble toque** en cualquier zona de la pantalla.
struct OLEDBlackoutView: View {
    @Binding var isPresented: Bool
    @State private var previousBrightness: CGFloat = 0.5
    @State private var pureOLED: Bool = true
    @State private var showHint = true

    var body: some View {
        ZStack {
            if pureOLED {
                Color.black.ignoresSafeArea()
            } else {
                Color.black.opacity(0.92).ignoresSafeArea()
            }

            VStack(spacing: 16) {
                Image(systemName: "lock.fill")
                    .font(.system(size: pureOLED ? 36 : 44))
                    .foregroundStyle(pureOLED ? Color.white.opacity(0.24) : Color.emeraldAccent.opacity(0.85))

                if showHint || !pureOLED {
                    Text("Táctil bloqueado")
                        .font(.headline)
                        .foregroundStyle(Color.white.opacity(pureOLED ? 0.30 : 0.85))
                    Text("Doble toque en cualquier zona para desbloquear")
                        .font(.subheadline)
                        .foregroundStyle(Color.white.opacity(pureOLED ? 0.24 : 0.65))
                        .multilineTextAlignment(.center)
                    Text("MotoCast sigue proyectando a tu moto")
                        .font(.caption)
                        .foregroundStyle(Color.emeraldAccent.opacity(pureOLED ? 0.40 : 0.80))

                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            pureOLED.toggle()
                            UIScreen.main.brightness = pureOLED ? 0.0 : 0.08
                        }
                    } label: {
                        Label(
                            pureOLED ? "Mostrar candado" : "Modo OLED negro",
                            systemImage: pureOLED ? "eye" : "moon.fill"
                        )
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.10))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .clipShape(Capsule())
                    }
                    .padding(.top, 8)
                }
            }
            .padding(32)
        }
        .statusBarHidden(true)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            isPresented = false
        }
        .onTapGesture(count: 1) {
            withAnimation(.easeInOut(duration: 0.2)) {
                showHint = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if pureOLED {
                    withAnimation(.easeOut(duration: 0.6)) {
                        showHint = false
                    }
                }
            }
        }
        .onAppear {
            previousBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = pureOLED ? 0.0 : 0.08
            UIApplication.shared.isIdleTimerDisabled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                if pureOLED {
                    withAnimation(.easeOut(duration: 0.8)) {
                        showHint = false
                    }
                }
            }
        }
        .onDisappear {
            UIScreen.main.brightness = previousBrightness
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
