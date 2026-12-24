import AppKit
import SwiftUI

/// A native behind-window material with a fixed appearance, not interactive Liquid Glass.
/// `.active` deliberately opts out of following the window's key/active state.
final class WindowFrostEffectView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        applyFixedAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        applyFixedAppearance()
    }

    func applyFixedAppearance() {
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        isEmphasized = false
    }

    // The backdrop must not consume clicks meant for buttons or window dragging.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct WindowFrostSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowFrostEffectView {
        WindowFrostEffectView(frame: .zero)
    }

    func updateNSView(_ nsView: WindowFrostEffectView, context: Context) {
        nsView.applyFixedAppearance()
    }
}
