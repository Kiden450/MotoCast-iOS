import SwiftUI

struct DisplaySettingsView: View {
    @EnvironmentObject private var store: MotoCastStore

    var body: some View {
        NavigationStack {
            Form {
                Section("Ajuste para pantalla de la moto") {
                    Picker("Modo de escalado", selection: $store.config.scaleMode) {
                        ForEach(StreamScaleMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Button {
                        store.applyQJMotorVerticalPreset()
                    } label: {
                        Label("Aplicar preset QJMotor SRT 450 RX (Estirar)", systemImage: "wand.and.stars")
                            .foregroundStyle(Color.emeraldAccent)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Compensación horizontal (CarPlay)")
                            Spacer()
                            Text(String(format: "%.2fx", store.config.aspectCompensation))
                                .monospacedDigit()
                                .foregroundStyle(Color.emeraldAccent)
                        }
                        Slider(value: $store.config.aspectCompensation, in: 0.50...2.00, step: 0.02)
                            .tint(.emeraldAccent)
                        Text("Si en tu moto el mapa o las letras se ven achatados a lo ancho o estrechos, ajusta este valor hasta que las calles y círculos se vean redondos.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Resolución de salida", selection: $store.config.resolutionPreset) {
                        ForEach(ResolutionPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    Picker("Rotación", selection: $store.config.rotation) {
                        ForEach(StreamRotation.allCases) { rot in
                            Text(rot.displayName).tag(rot)
                        }
                    }
                }

                Section("Márgenes (px)") {
                    Stepper("Arriba: \(store.config.margins.top) px", value: $store.config.margins.top, in: 0...120, step: 2)
                    Stepper("Abajo: \(store.config.margins.bottom) px", value: $store.config.margins.bottom, in: 0...120, step: 2)
                    Stepper("Izquierda: \(store.config.margins.left) px", value: $store.config.margins.left, in: 0...120, step: 2)
                    Stepper("Derecha: \(store.config.margins.right) px", value: $store.config.margins.right, in: 0...120, step: 2)
                }

                Section("Opciones de modo CarPlay") {
                    Picker("Estilo del mapa (gratis, sin API key)", selection: $store.config.mapStyle) {
                        ForEach(CarPlayMapStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    Toggle("Mapa orientado a la marcha", isOn: $store.config.headingUp)
                    Toggle("Mostrar barra inferior (reloj y música)", isOn: $store.config.showBottomDock)
                    Toggle("Indicaciones por voz (es-ES)", isOn: $store.config.voiceGuidanceEnabled)
                }

                Section("Rendimiento H.264") {
                    Stepper("FPS Compartir pantalla: \(store.config.mirrorFPS)", value: $store.config.mirrorFPS, in: 15...30, step: 5)
                    Stepper("FPS CarPlay: \(store.config.carPlayFPS)", value: $store.config.carPlayFPS, in: 10...25, step: 1)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Bitrate")
                            Spacer()
                            Text(String(format: "%.1f Mbps", store.config.bitrateMbps))
                                .monospacedDigit()
                        }
                        Slider(value: $store.config.bitrateMbps, in: 1.0...8.0, step: 0.5)
                            .tint(.emeraldAccent)
                    }
                    Toggle("Perfil H.264 Baseline (compatibilidad)", isOn: $store.config.useBaselineProfile)
                    Text("Deja Baseline desactivado (perfil Main) para máxima nitidez en tu QJMotor SRT 450 RX. Actívalo solo si ves fallos de imagen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.bgDark.ignoresSafeArea())
            .navigationTitle("Pantalla")
        }
    }
}
