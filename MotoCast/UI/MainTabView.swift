import SwiftUI

extension Color {
    static let bgDark = Color(red: 0.04, green: 0.06, blue: 0.09)
    static let cardDark = Color(red: 0.09, green: 0.12, blue: 0.17)
    static let cardBorder = Color.white.opacity(0.08)
    static let emeraldAccent = Color(red: 0.06, green: 0.73, blue: 0.51)
    static let skyAccent = Color(red: 0.22, green: 0.74, blue: 0.97)
}

struct MainTabView: View {
    @EnvironmentObject private var store: MotoCastStore

    var body: some View {
        ZStack {
            TabView {
                HomeView()
                    .tabItem {
                        Label("Conectar", systemImage: "dot.radiowaves.left.and.right")
                    }

                DisplaySettingsView()
                    .tabItem {
                        Label("Pantalla", systemImage: "rectangle.arrowtriangle.2.outward")
                    }

                DiagnosticsView()
                    .tabItem {
                        Label("Diagnóstico", systemImage: "waveform.path.ecg")
                    }
            }
            .tint(.emeraldAccent)

            if store.isBlackoutActive {
                OLEDBlackoutView(isPresented: $store.isBlackoutActive)
                    .transition(.opacity)
                    .zIndex(99)
            }
        }
    }
}
