import AppKit
import SwiftUI

/// Her pencere ve panel içeriği buradan geçer (WindowCoordinator.makeWindow, MenuBarController). Sistemin mavi odak
/// halkası hiçbir denetimde çizilmez; klavye odağı denetimlerin kendi zemin tonuyla gösterilir (`keyboardFocusTone`).
struct GateGlanceRoot: ViewModifier {
    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .onAppear { KeyboardFocusVisibility.shared.install() }
    }
}

extension View {
    func gateGlanceRoot() -> some View {
        modifier(GateGlanceRoot())
    }
}

/// Pencere: AppKit'in odak halkası da kapalı (SwiftUI ayarının ulaşmadığı alan düzenleyicisi ve gömülü AppKit
/// denetimleri için). İlk yanıtlayıcı değişince bir kez ayarlanır; boşta iş yapmaz.
final class FocusRinglessWindow: NSWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, let view = firstResponder as? NSView {
            view.focusRingType = .none
            if let text = view as? NSTextView, text.isFieldEditor, let owner = text.delegate as? NSView {
                owner.focusRingType = .none
            }
        }
        return accepted
    }
}
