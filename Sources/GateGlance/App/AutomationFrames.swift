import AppKit
import SwiftUI

/// Denetim için: önemli denetimlerin çerçevesini ve değerini kaydeder. Yalnız `GATEGLANCE_SELF_CHECK` verilmişse
/// çalışır; normal kullanımda görünüme hiçbir şey eklenmez. SwiftUI erişilebilirlik ağacı bir yardımcı teknoloji
/// bağlanmadan kurulmadığı için tıklanacak yer buradan okunur.
@MainActor
final class AutomationFrames {
    static let shared = AutomationFrames()
    static let isEnabled = ProcessInfo.processInfo.environment["GATEGLANCE_SELF_CHECK"] != nil
    /// Soldaki açma anahtarı (kartın gösterdiği profilin satırı).
    static let vpnSwitch = "vpn-anahtari"
    /// Panelin kök görünümündeki adlı koordinat alanı; kök, barındıran görünümde güvenli alan kadar içeridedir.
    static let rootSpace = "gg-panel-kok"

    /// Barındıran görünümün koordinatında (sol üst köken).
    var frames: [String: CGRect] = [:]
    var values: [String: String] = [:]
}

private struct AutomationFrameModifier: ViewModifier {
    let id: String
    let value: String?

    func body(content: Content) -> some View {
        if AutomationFrames.isEnabled {
            content.background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(AutomationFrames.rootSpace))
                    Color.clear
                        .onAppear { record(frame) }
                        .onChange(of: frame) { _, new in record(new) }
                        .onChange(of: value) { _, _ in record(frame) }
                }
            )
        } else {
            content
        }
    }

    private func record(_ frame: CGRect) {
        AutomationFrames.shared.frames[id] = frame
        AutomationFrames.shared.values[id] = value
    }
}

extension View {
    func automationFrame(_ id: String, value: String? = nil) -> some View {
        modifier(AutomationFrameModifier(id: id, value: value))
    }
}
