import SwiftUI
import UIKit

/// Guía rápida para bloquear el táctil del iPhone dentro de Waze, Google Maps,
/// OsmAnd o DMD2 mientras compartes pantalla en Modo 1 sin tapar la imagen en la moto.
struct TouchLockGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("¿Por qué no puede ir como botón flotante?", systemImage: "info.circle.fill")
                            .font(.headline)
                            .foregroundStyle(Color.skyAccent)
                        Text("Apple (iOS) impide que cualquier app ponga botones flotantes o bloquee el táctil encima de otra app (como Waze, Google Maps, OsmAnd o DMD2). Además, si dibujáramos un candado negro encima de la pantalla en Modo 1, la moto también vería ese fondo negro.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(Color.cardDark)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 14) {
                        Label("La solución perfecta: Acceso Guiado de Apple", systemImage: "lock.shield.fill")
                            .font(.headline)
                            .foregroundStyle(Color.emeraldAccent)
                        Text("Bloquea el 100% del táctil del iPhone (agua, bolsillo, guantes) mientras la pantalla de tu moto sigue mostrando Waze o Google Maps nítido y sin nada encima.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        stepRow(number: "1", title: "Actívalo una sola vez", detail: "Ve a Ajustes → Accesibilidad → Acceso Guiado y actívalo (también puedes activar «Opciones → Tocar → desactivado»).")
                        stepRow(number: "2", title: "Atajo rápido (triple clic)", detail: "Mientras estés en Waze, Google Maps u OsmAnd compartiendo pantalla, pulsa 3 veces el botón lateral del iPhone para activar el candado.")
                        stepRow(number: "3", title: "Desactivar el táctil", detail: "En «Opciones» (abajo a la izquierda), desactiva «Tocar» y pulsa «Iniciar». Ya puedes guardar el iPhone o mojarlo sin toques fantasma.")
                        stepRow(number: "4", title: "Desbloquear cuando pares", detail: "Pulsa 3 veces el botón lateral e introduce tu código o Face ID.")
                    }
                    .padding()
                    .background(Color.cardDark)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Alternativa rápida en Modo 2", systemImage: "map.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("En Modo 2 (CarPlay) sí tienes nuestro botón «🔒 Candado» integrado: bloquea toda la pantalla en negro OLED (o translúcido) y se desbloquea con doble toque en cualquier zona.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            Image(systemName: "gear")
                            Text("Abrir Ajustes del iPhone")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.emeraldAccent)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding()
            }
            .background(Color.bgDark.ignoresSafeArea())
            .navigationTitle("Candado táctil (Modo 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Listo") {
                        dismiss()
                    }
                    .foregroundStyle(Color.emeraldAccent)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func stepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Color.emeraldAccent.opacity(0.22))
                .foregroundStyle(Color.emeraldAccent)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
