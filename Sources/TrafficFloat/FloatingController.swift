import SwiftUI
import AppKit

final class FloatPanel: NSPanel {
    // Must be key so SwiftUI buttons (expand/collapse, menu actions) receive clicks.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Bottom edge of the menu bar for a screen, taken from the system's own usable area, so notched
    /// Macs (where the menu bar is taller than the 22 pt status-bar thickness) are handled correctly.
    static func menuBarBottom(for screen: NSScreen) -> CGFloat {
        screen.visibleFrame.maxY
    }

    /// Let the window top reach the bottom of the menu bar (the glass has no top margin, so it touches).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard let target = screen ?? self.screen ?? NSScreen.main else { return frameRect }
        let full = target.frame
        var r = frameRect
        r.origin.y = min(r.origin.y, Self.menuBarBottom(for: target) - r.height)
        r.origin.y = max(r.origin.y, full.minY)
        r.origin.x = min(r.origin.x, full.maxX - 60)
        r.origin.x = max(r.origin.x, full.minX - r.width + 60)
        return r
    }
    /// Height of the draggable top bar, measured from the top edge of the panel.
    static let dragStripHeight: CGFloat = 36
    /// Width reserved on the trailing edge for the expand chevron button.
    static let trailingButtonsWidth: CGFloat = 26 + FloatView.glassMargin
    private var pendingDragEvent: NSEvent?
    private var isManualDragging = false
    private var dragStartMouse = NSPoint.zero
    private var dragStartOrigin = NSPoint.zero

    /// Single-click drag on the top compact bar moves the window; single-click without drag activates inline buttons (such as the countdown ring); double-click toggles the quick action choices.
    override func sendEvent(_ event: NSEvent) {
        // The panel never becomes key, so the first click must be handled here as well as forwarded.
        if let content = contentView {
            switch event.type {
            case .leftMouseDown:
                let point = content.convert(event.locationInWindow, from: nil)
                let fromTop = content.isFlipped ? point.y : content.bounds.height - point.y
                let inTitleDragArea = point.x >= 0 && point.x < content.bounds.width - Self.trailingButtonsWidth
                if fromTop >= 0, fromTop <= Self.dragStripHeight, inTitleDragArea {
                    if event.clickCount >= 2 {
                        pendingDragEvent = nil
                        Task { @MainActor in
                            AppDelegate.store.quickMenuOpen.toggle()
                        }
                        return
                    }
                    pendingDragEvent = event
                } else {
                    pendingDragEvent = nil
                }
            case .leftMouseDragged:
                if isManualDragging {
                    let m = NSEvent.mouseLocation
                    let proposed = NSRect(origin: NSPoint(x: dragStartOrigin.x + m.x - dragStartMouse.x,
                                                          y: dragStartOrigin.y + m.y - dragStartMouse.y),
                                          size: frame.size)
                    setFrameOrigin(constrainFrameRect(proposed, to: screen).origin)
                    return
                }
                if let start = pendingDragEvent {
                    let dx = event.locationInWindow.x - start.locationInWindow.x
                    let dy = event.locationInWindow.y - start.locationInWindow.y
                    if hypot(dx, dy) >= 2.5 {
                        pendingDragEvent = nil
                        dragStartMouse = NSEvent.mouseLocation
                        dragStartOrigin = frame.origin
                        isManualDragging = true
                    }
                }
            case .leftMouseUp:
                pendingDragEvent = nil
                isManualDragging = false
            default:
                break
            }
        }
        super.sendEvent(event)
    }

    private static func hitsButton(_ view: NSView?) -> Bool {
        var v = view
        while let current = v {
            if current is NSButton || current is NSPopUpButton || current is NSScrollView { return true }
            let role = current.accessibilityRole()
            if role == .button || role == .menuButton || role == .popUpButton || role == .checkBox { return true }
            v = current.superview
        }
        return false
    }
}

final class FittingHostingView<Content: View>: NSHostingView<Content> {
    var onFit: ((NSSize) -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        let size = fittingSize
        DispatchQueue.main.async { [weak self] in self?.onFit?(size) }
    }
    override func layout() {
        super.layout()
        let size = fittingSize
        DispatchQueue.main.async { [weak self] in self?.onFit?(size) }
    }
}

@MainActor
final class FloatingController: NSObject {
    static let shared = FloatingController()
    var panel: NSPanel?

    func show(store: TrafficStore) {
        if let panel { panel.orderFrontRegardless(); return }
        let host = FittingHostingView(rootView: FloatView(
            store: store,
            openEvents: { WindowManager.shared.show(.events, store: store) },
            openSettings: { WindowManager.shared.show(.settings, store: store) },
            onHide: { store.setShowFloatingWindow(false) }
        ))
        host.sizingOptions = [.intrinsicContentSize]
        host.safeAreaRegions = []
        host.onFit = { [weak self] size in self?.fit(to: size) }
        let panel = FloatPanel(contentRect: NSRect(x: 0, y: 0, width: 330, height: 230),
                            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
                            backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.setFrameAutosaveName("TrafficFloatPanel")
        if !panel.setFrameUsingName("TrafficFloatPanel"), let s = NSScreen.main {
            panel.setFrameTopLeftPoint(NSPoint(x: s.visibleFrame.maxX - 300, y: s.visibleFrame.maxY - 24))
        }
        keepOnScreen(panel)
        self.panel = panel
        fit(to: host.fittingSize)
        applyLevel(store.settings.alwaysOnTop)
        panel.orderFrontRegardless()
    }

    func fit(to size: NSSize) {
        guard let panel, size.width > 50, size.height > 20 else { return }
        let current = panel.frame
        guard abs(current.height - size.height) > 0.5 || abs(current.width - size.width) > 0.5 else { return }
        let top = current.maxY
        let screen = panel.screen ?? NSScreen.main
        let anchorRight = screen.map { current.midX > $0.visibleFrame.midX } ?? true
        let x = anchorRight ? (current.maxX - size.width) : current.minX
        var frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        if let v = screen?.visibleFrame, let target = screen {
            if frame.minY < v.minY { frame.origin.y = v.minY }
            let ceiling = FloatPanel.menuBarBottom(for: target)
            if frame.maxY > ceiling { frame.origin.y = ceiling - frame.height }
            if frame.minX < v.minX { frame.origin.x = v.minX }
            if frame.maxX > v.maxX { frame.origin.x = v.maxX - frame.width }
        }
        panel.setFrame(frame, display: true, animate: false)
    }

    func applyLevel(_ top: Bool) { panel?.level = top ? .floating : .normal }
    func hide() { panel?.orderOut(nil) }
    func syncVisibility(store: TrafficStore) {
        if store.settings.showFloatingWindow {
            show(store: store)
        } else {
            hide()
        }
    }
    func toggle(store: TrafficStore) {
        if let p = panel, p.isVisible { p.orderOut(nil) } else { show(store: store); panel?.orderFrontRegardless() }
    }
    func keepOnScreen(_ panel: NSPanel) {
        let frames = NSScreen.screens.map(\.visibleFrame)
        if !frames.contains(where: { $0.intersects(panel.frame) }), let s = NSScreen.main {
            panel.setFrameTopLeftPoint(NSPoint(x: s.visibleFrame.maxX - 300, y: s.visibleFrame.maxY - 24))
        }
    }
}

final class AlertBannerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AlertPopupController {
    static let shared = AlertPopupController()
    private var panel: NSPanel?

    func show(store: TrafficStore) {
        if let panel {
            position(panel, size: panel.frame.size)
            panel.orderFrontRegardless()
            return
        }
        let host = FittingHostingView(rootView: AlertPopupView(
            store: store,
            openEvents: {
                store.dismissAlert()
                WindowManager.shared.show(.events, store: store)
            }
        ))
        host.sizingOptions = [.intrinsicContentSize]
        host.onFit = { [weak self] size in
            guard let self, let p = self.panel, size.width > 50, size.height > 40 else { return }
            self.position(p, size: size)
        }
        let panel = AlertBannerPanel(
            contentRect: NSRect(x: 0, y: 0, width: AlertPopupView.width, height: 120),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel
        let fitted = host.fittingSize
        position(panel, size: fitted.width > 50 ? fitted : NSRect(x: 0, y: 0, width: AlertPopupView.width, height: 120).size)
        panel.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
    }

    private func position(_ panel: NSPanel, size: NSSize) {
        guard let s = FloatingController.shared.panel?.screen ?? NSScreen.main else { return }
        let v = s.visibleFrame
        let x = max(v.minX + 16, min(v.maxX - size.width - 16, v.midX - size.width / 2))
        let y = max(v.minY + 16, v.maxY - size.height - 20)
        let next = NSRect(x: x, y: y, width: size.width, height: size.height)
        if abs(panel.frame.minX - next.minX) > 0.5 || abs(panel.frame.minY - next.minY) > 0.5
            || abs(panel.frame.width - next.width) > 0.5 || abs(panel.frame.height - next.height) > 0.5 {
            panel.setFrame(next, display: true, animate: false)
        }
    }
}

@MainActor
final class WindowManager {
    enum Kind { case events, settings }
    static let shared = WindowManager()
    private var windows: [String: NSWindow] = [:]

    func show(_ kind: Kind, store: TrafficStore) {
        let key = kind == .events ? "events" : "settings"
        if let w = windows[key] { NSApp.activate(); w.makeKeyAndOrderFront(nil); return }
        let view: NSView = kind == .events ? NSHostingView(rootView: EventsView(store: store)) : NSHostingView(rootView: SettingsView(store: store))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = kind == .events ? "提醒记录" : "FLOW 设置"
        w.contentView = view
        w.isReleasedWhenClosed = false
        w.center()
        windows[key] = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
    }
}
