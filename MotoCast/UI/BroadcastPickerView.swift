import Foundation
import SwiftUI
import ReplayKit

/// Detecta dinámicamente en tiempo de ejecución la extensión ReplayKit real incrustada
/// dentro del `.app` (su bundleIdentifier puede cambiar al re-firmarla AltStore).
public enum BroadcastExtensionDetector {
    public static func findBroadcastExtensionBundleID() -> String? {
        guard let plugInsURL = Bundle.main.builtInPlugInsURL,
              let contents = try? FileManager.default.contentsOfDirectory(
                at: plugInsURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
              ) else {
            return nil
        }

        for url in contents where url.pathExtension == "appex" {
            guard let bundle = Bundle(url: url),
                  let nsExt = bundle.infoDictionary?["NSExtension"] as? [String: Any],
                  let pointID = nsExt["NSExtensionPointIdentifier"] as? String,
                  pointID == "com.apple.broadcast-services-upload" else {
                continue
            }
            return bundle.bundleIdentifier
        }
        return nil
    }

    public static func describe() -> String {
        if let id = findBroadcastExtensionBundleID() {
            return "OK (\(id))"
        }
        return "NO ENCONTRADA (reinstala en AltStore y pulsa Keep App Extensions)"
    }
}

/// Envuelve `RPSystemBroadcastPickerView` fijando `preferredExtension` al bundle ID real
/// en tiempo de ejecución, para que en el selector de iOS salga SOLO MotoCast (como Carbit Ride).
public struct BroadcastPickerView: UIViewRepresentable {
    public let preferredExtension: String?

    public init(preferredExtension: String? = BroadcastExtensionDetector.findBroadcastExtensionBundleID()) {
        self.preferredExtension = preferredExtension
    }

    public func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 220, height: 52))
        picker.showsMicrophoneButton = false
        picker.preferredExtension = preferredExtension
        picker.backgroundColor = .clear

        // Hacer el botón interno invisible pero ocupando toda el área pulsable
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
                button.tintColor = .clear
            }
        }
        return picker
    }

    public func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.showsMicrophoneButton = false
        uiView.preferredExtension = preferredExtension
        for subview in uiView.subviews {
            subview.frame = uiView.bounds
            if let button = subview as? UIButton {
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
            }
        }
    }
}
