// Compile with Sources/TrafficFloat/WindowFrostSurface.swift; test panel stays offscreen.
// This checks configuration and key-window transitions, not the rendered blur pixels.
import AppKit
import SwiftUI

@main
@MainActor
struct WindowFrostCheck {
    static func main() {
        NSApplication.shared.setActivationPolicy(.accessory)
        let effect = WindowFrostEffectView(frame: NSRect(x: 0, y: 0, width: 248, height: 34))
        func checkFixedState() {
            precondition(effect.material == .hudWindow, "Wrong material")
            precondition(effect.blendingMode == .behindWindow, "Must blur real window backdrop")
            precondition(effect.state == .active, "Must not follow key-window state")
            precondition(!effect.isEmphasized, "Must not use focused/emphasized appearance")
            precondition(effect.appearance?.name == .darkAqua, "Appearance must remain dark")
            precondition(effect.hitTest(NSPoint(x: 12, y: 12)) == nil, "Backdrop must pass clicks through")
        }
        checkFixedState()

        // A hidden panel cannot become key; order an offscreen, nonactivating one instead.
        let window = CheckPanel(contentRect: effect.frame,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = effect
        window.setFrameOrigin(NSPoint(x: 100_000, y: 100_000))
        window.orderFrontRegardless()
        checkFixedState()
        window.makeKey()
        precondition(window.isKeyWindow, "Key-window transition was not exercised")
        checkFixedState()
        window.resignKey()
        precondition(!window.isKeyWindow, "Resign-key transition was not exercised")
        checkFixedState()
        window.orderOut(nil)
        window.close()

        // A SwiftUI update reapplies the same fixed policy.
        effect.state = .followsWindowActiveState
        effect.isEmphasized = true
        effect.applyFixedAppearance()
        checkFixedState()

        for size in [NSSize(width: 248, height: 34), NSSize(width: 320, height: 300)] {
            let host = NSHostingView(rootView: Color.clear
                .frame(width: size.width, height: size.height)
                .background { WindowFrostSurface() })
            precondition(host.fittingSize == size, "Backdrop must not change content size")
        }
        print("PASS: fixed backdrop properties across key/resign-key, click passthrough, update, and compact/expanded sizing.")
        print("Not tested: rendered blur, real mouse press/drag, or corner appearance.")
    }
}

private final class CheckPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
