import AppKit
import Combine
import SwiftUI
import TrafficCore

private final class StatusBarHoverTrackerView: NSView {
    var onHoverEnterOrMove: ((NSPoint, CGFloat) -> Void)?
    var onHoverExit: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func mouseEntered(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        onHoverEnterOrMove?(local, bounds.width)
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        onHoverEnterOrMove?(local, bounds.width)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverExit?()
    }
}

private final class HoverPanelTrackingContainer: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?
    private var isInside = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if !isInside {
            isInside = true
            onHoverChange?(true)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if isInside {
            isInside = false
            onHoverChange?(false)
        }
    }
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    static let shared = MenuBarController()

    private static let statusItemAutosaveName = "TrafficFloatStatusItem"

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []
    private var lastVisualState: MenuBarVisualState?
    private weak var store: TrafficStore?
    private let hoverState = StatusBarHoverState()
    private var hoverPanel: NSPanel?
    private var hoverHost: NSHostingController<StatusBarHoverCardView>?
    private var hoverShowTask: Task<Void, Never>?
    private var hoverHideTask: Task<Void, Never>?
    private var hoverWatchdog: Timer?
    private var isPointerInStatusButton = false
    private var isPointerInHoverPanel = false
    private var isHoverBadgeMode = false
    private weak var hoverTracker: StatusBarHoverTrackerView?

    private struct LampItem: Equatable {
        let badge: String
        let state: AgentLightState
        let activeCount: Int
        let shortBucket: Int?
        let longBucket: Int?
        /// 0 = normal, 1 = >=90% warning, 2 = >=95% severe (kept on this ring instead of replacing all 4 rings).
        let quotaWarnLevel: Int
    }

    private enum MenuBarVisualState: Equatable {
        case lamps(items: [LampItem], isDark: Bool, tooltip: String, accessibility: String)
        case badge(text: String, severe: Bool, symbol: String, tooltip: String)
    }

    func install(store: TrafficStore) {
        self.store = store
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = Self.statusItemAutosaveName
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(handleStatusClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                button.imagePosition = .imageOnly
                button.toolTip = nil
                let tracker = StatusBarHoverTrackerView(frame: button.bounds)
                tracker.autoresizingMask = [.width, .height]
                tracker.onHoverEnterOrMove = { [weak self] point, width in
                    self?.handleStatusBarHover(point: point, buttonWidth: width)
                }
                tracker.onHoverExit = { [weak self] in
                    self?.handleStatusBarHoverExit()
                }
                button.addSubview(tracker)
                self.hoverTracker = tracker
            }
            self.statusItem = item
        }
        if popover == nil {
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            pop.delegate = self
            let host = NSHostingController(rootView: MenuBarPopoverView(
                store: store,
                openEvents: { [weak self] in
                    self?.closePopover()
                    WindowManager.shared.show(.events, store: store)
                },
                openSettings: { [weak self] in
                    self?.closePopover()
                    WindowManager.shared.show(.settings, store: store)
                }
            ))
            host.sizingOptions = [.preferredContentSize]
            pop.contentViewController = host
            self.popover = pop
        }

        cancellables.removeAll()
        let baseState = store.$codexHealth.combineLatest(store.$plan, store.$quotas, store.$settings)
        let ambientState = store.$agentAmbient.combineLatest(store.$ambientDemoState, store.$ambientDemoTarget)
        baseState.combineLatest(ambientState)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _ in
                self?.refreshAppearance()
            }
            .store(in: &cancellables)

        if let button = statusItem?.button {
            button.publisher(for: \.effectiveAppearance)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.refreshAppearance()
                }
                .store(in: &cancellables)
        }

        refreshAppearance()
    }

    func togglePopover() {
        if let pop = popover, pop.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        hideHoverCard(immediate: true)
        guard let button = statusItem?.button, let pop = popover else { return }
        if !pop.isShown {
            store?.refreshCodexIfStale(minInterval: 10)
            store?.checkEgressIfNeeded()
            refreshAppearance()
            NSApp.activate()
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            pop.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        } else {
            NSApp.activate()
            pop.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
        }
    }

    func closePopover() {
        popover?.performClose(nil)
    }

    private func providerForHover(point: NSPoint, buttonWidth: CGFloat) -> String {
        guard let store else { return "factory" }
        let slots = store.enabledModelSlots
        if isHoverBadgeMode {
            if let ch = store.codexHealth, ch.severity != .healthy, slots.contains(where: { $0.provider == "codex" }) {
                return "codex"
            }
            return slots.first?.provider ?? "factory"
        }
        guard !slots.isEmpty else { return "factory" }
        let idx = MenuBarRingLayout.ringIndex(atX: Double(point.x), buttonWidth: Double(buttonWidth), ringCount: slots.count)
        return slots[idx].provider
    }

    private func handleStatusBarHover(point: NSPoint, buttonWidth: CGFloat) {
        isPointerInStatusButton = true
        hoverHideTask?.cancel()
        hoverHideTask = nil
        if popover?.isShown == true {
            hideHoverCard(immediate: true)
            return
        }
        let provider = providerForHover(point: point, buttonWidth: buttonWidth)
        if hoverPanel?.isVisible == true {
            if hoverState.provider != provider {
                hoverState.provider = provider
                DispatchQueue.main.async { [weak self] in
                    self?.repositionHoverCard()
                }
            }
            return
        }
        hoverState.provider = provider
        if hoverShowTask == nil {
            hoverShowTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled else { return }
                self.hoverShowTask = nil
                guard self.isPointerInStatusButton, self.popover?.isShown != true else { return }
                self.presentHoverCard()
            }
        }
    }

    private func handleStatusBarHoverExit() {
        isPointerInStatusButton = false
        hoverShowTask?.cancel()
        hoverShowTask = nil
        scheduleHideHoverCard(delayMs: 260)
    }

    private func scheduleHideHoverCard(delayMs: Int) {
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled else { return }
            self.hoverHideTask = nil
            if !self.isPointerInStatusButton && !self.isPointerInHoverPanel {
                self.hideHoverCard(immediate: true)
            }
        }
    }

    private func ensureHoverPanel() -> NSPanel? {
        if let hoverPanel {
            return hoverPanel
        }
        guard let store else { return nil }
        let cardView = StatusBarHoverCardView(
            store: store,
            hoverState: hoverState,
            onSelectProvider: { [weak self] provider in
                guard let self else { return }
                self.hoverState.provider = provider
                DispatchQueue.main.async { [weak self] in
                    self?.repositionHoverCard()
                }
            },
            onActivateThread: { [weak self] item in
                self?.hideHoverCard(immediate: true)
                self?.store?.activateApp(for: item)
            }
        )
        let host = NSHostingController(rootView: cardView)
        host.sizingOptions = [.preferredContentSize]
        let container = HoverPanelTrackingContainer(frame: NSRect(x: 0, y: 0, width: StatusBarHoverCardView.width, height: 180))
        container.autoresizesSubviews = true
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.width, .height]
        container.addSubview(host.view)
        container.onHoverChange = { [weak self] inside in
            guard let self else { return }
            self.isPointerInHoverPanel = inside
            if inside {
                self.hoverHideTask?.cancel()
                self.hoverHideTask = nil
            } else {
                self.scheduleHideHoverCard(delayMs: 200)
            }
        }

        let panel = NSPanel(
            contentRect: container.bounds,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = container
        self.hoverHost = host
        self.hoverPanel = panel
        return panel
    }

    private func presentHoverCard() {
        guard popover?.isShown != true, let panel = ensureHoverPanel() else { return }
        store?.refreshCodexIfStale(minInterval: 10)
        repositionHoverCard()
        panel.orderFrontRegardless()
        hoverWatchdog?.invalidate()
        hoverWatchdog = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkHoverWatchdog()
            }
        }
    }

    private func repositionHoverCard() {
        guard let panel = hoverPanel, let host = hoverHost,
              let button = statusItem?.button, let buttonWindow = button.window else { return }
        let targetWidth = StatusBarHoverCardView.width
        let measured = host.sizeThatFits(in: CGSize(width: targetWidth, height: 600))
        let height = max(90, min(600, ceil(measured.height)))
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = buttonRect.midX - targetWidth / 2
        x = max(screenFrame.minX + 8, min(x, screenFrame.maxX - targetWidth - 8))
        let y = max(screenFrame.minY + 8, buttonRect.minY - 4 - height)
        panel.setFrame(NSRect(x: round(x), y: round(y), width: targetWidth, height: height), display: true)
    }

    private func checkHoverWatchdog() {
        guard let panel = hoverPanel, panel.isVisible else {
            hoverWatchdog?.invalidate()
            hoverWatchdog = nil
            return
        }
        guard let button = statusItem?.button, let buttonWindow = button.window else {
            hideHoverCard(immediate: true)
            return
        }
        let mouse = NSEvent.mouseLocation
        let buttonRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -8, dy: -8)
        let panelRect = panel.frame.insetBy(dx: -8, dy: -8)
        let bridgeMinX = min(buttonRect.minX, panelRect.minX)
        let bridgeMaxX = max(buttonRect.maxX, panelRect.maxX)
        let bridgeMinY = min(panelRect.maxY, buttonRect.minY)
        let bridgeMaxY = max(panelRect.maxY, buttonRect.minY)
        let bridgeRect = NSRect(x: bridgeMinX, y: bridgeMinY, width: max(0, bridgeMaxX - bridgeMinX), height: max(0, bridgeMaxY - bridgeMinY))
        if !buttonRect.contains(mouse) && !panelRect.contains(mouse) && !bridgeRect.contains(mouse) {
            hideHoverCard(immediate: true)
        }
    }

    private func hideHoverCard(immediate: Bool) {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = nil
        hoverWatchdog?.invalidate()
        hoverWatchdog = nil
        if immediate {
            isPointerInStatusButton = false
            isPointerInHoverPanel = false
            hoverPanel?.orderOut(nil)
        } else {
            scheduleHideHoverCard(delayMs: 200)
        }
    }

    @objc private func handleStatusClick(_ sender: NSStatusBarButton) {
        let eventType = NSApp.currentEvent?.type
        if eventType == .rightMouseUp || (NSApp.currentEvent?.modifierFlags.contains(.control) == true) {
            showContextMenu(from: sender)
        } else {
            togglePopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        guard let store else { return }
        let lang = store.settings.language
        hideHoverCard(immediate: true)
        closePopover()
        let menu = NSMenu()

        let openItem = NSMenuItem(title: L10n.t("展开详情面板", "Open Dashboard", lang), action: #selector(menuOpenPopover), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let floatItem = NSMenuItem(title: L10n.t("显示桌面浮窗", "Show Desktop Float", lang), action: #selector(menuToggleFloat), keyEquivalent: "")
        floatItem.target = self
        floatItem.state = store.settings.showFloatingWindow ? .on : .off
        menu.addItem(floatItem)

        let refreshItem = NSMenuItem(title: L10n.t("立即刷新数据", "Refresh Now", lang), action: #selector(menuRefresh), keyEquivalent: "")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let egressItem = NSMenuItem(title: L10n.t("立即检测出口", "Check Egress", lang), action: #selector(menuCheckEgress), keyEquivalent: "")
        egressItem.target = self
        menu.addItem(egressItem)

        menu.addItem(.separator())

        let eventsItem = NSMenuItem(title: L10n.t("提醒记录…", "Alert History…", lang), action: #selector(menuOpenEvents), keyEquivalent: "")
        eventsItem.target = self
        menu.addItem(eventsItem)

        let settingsItem = NSMenuItem(title: L10n.t("设置…", "Settings…", lang), action: #selector(menuOpenSettings), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L10n.t("退出 TrafficFloat（停止监测）", "Quit TrafficFloat", lang), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    @objc private func menuOpenPopover() { showPopover() }
    @objc private func menuToggleFloat() {
        guard let store else { return }
        store.setShowFloatingWindow(!store.settings.showFloatingWindow)
    }
    @objc private func menuRefresh() { store?.refreshNow() }
    @objc private func menuCheckEgress() { store?.checkEgress() }
    @objc private func menuOpenEvents() {
        guard let store else { return }
        WindowManager.shared.show(.events, store: store)
    }
    @objc private func menuOpenSettings() {
        guard let store else { return }
        WindowManager.shared.show(.settings, store: store)
    }
    @objc private func menuQuit() { NSApplication.shared.terminate(nil) }

    func refreshAppearance() {
        guard let button = statusItem?.button, let store else { return }
        let isDark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let next = computeVisualState(store: store, isDark: isDark)
        guard next != lastVisualState else { return }
        lastVisualState = next

        switch next {
        case let .lamps(items, isDark, _, accessibility):
            isHoverBadgeMode = false
            let img = Self.makeLampStripImage(
                items: items,
                isDark: isDark,
                accessibilityDescription: L10n.t("模型状态圆环", "Model status rings", store.settings.language)
            )
            button.image = img
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = nil
            button.setAccessibilityLabel(accessibility)

        case let .badge(text, severe, symbol, _):
            isHoverBadgeMode = true
            let badgeImage = Self.makeBadgeImage(text: text, severe: severe, symbolName: symbol)
            button.image = badgeImage
            button.title = ""
            button.imagePosition = .imageOnly
            button.toolTip = nil
            button.setAccessibilityLabel(L10n.t("流量与额度：\(text)", "TrafficFloat: \(text)", store.settings.language))
        }
        if hoverPanel?.isVisible == true {
            DispatchQueue.main.async { [weak self] in
                self?.repositionHoverCard()
            }
        }
    }

    private func computeVisualState(store: TrafficStore, isDark: Bool) -> MenuBarVisualState {
        let now = Date()
        let lang = store.settings.language
        let slots = store.enabledModelSlots
        let items: [LampItem] = slots.map { slot -> LampItem in
            let amb = store.ambientStatus(for: slot.provider)
            let card = store.quotas.first { $0.provider == slot.provider }
            let pair = card?.primaryPair(now: now)
            let shortBucket = pair?.shortFraction.map { Int((min(1, max(0, $0)) * 100).rounded()) }
            let longBucket = pair?.longFraction.map { Int((min(1, max(0, $0)) * 100).rounded()) }
            let warnLevel: Int = {
                guard slot.provider != "codex",
                      let card,
                      card.isActive(now: now, maxAge: 6 * 3600),
                      let pct = card.tightest(now: now)?.usedPercent else {
                    return 0
                }
                if pct >= 95 { return 2 }
                if pct >= 90 { return 1 }
                return 0
            }()
            return LampItem(
                badge: slot.badge,
                state: amb.state,
                activeCount: amb.activeCount,
                shortBucket: shortBucket,
                longBucket: longBucket,
                quotaWarnLevel: warnLevel
            )
        }
        let fallbackItems = items.isEmpty
            ? [LampItem(badge: "TF", state: .idle, activeCount: 0, shortBucket: nil, longBucket: nil, quotaWarnLevel: 0)]
            : items
        let activeSummary = items.isEmpty
            ? L10n.t("未启用模型圆环", "No model rings enabled", lang)
            : Self.formatActiveSummary(items, lang: lang)
        let tooltip = buildTooltip(store: store, activeSummary: activeSummary, now: now, lang: lang)

        if store.settings.enableCodexAlerts, let ch = store.codexHealth {
            if ch.severity == .critical {
                return .badge(
                    text: L10n.codexMenuBarBadge(ch, lang: lang) ?? L10n.t("Codex 异常", "Codex Alert", lang),
                    severe: true,
                    symbol: "exclamationmark.octagon.fill",
                    tooltip: tooltip
                )
            }
            if ch.severity == .warning {
                return .badge(
                    text: L10n.codexMenuBarBadge(ch, lang: lang) ?? L10n.t("Codex 预警", "Codex Warn", lang),
                    severe: false,
                    symbol: "exclamationmark.triangle.fill",
                    tooltip: tooltip
                )
            }
        }

        // Only VPN plan >=95% overrides the ring bar (prevents losing network unexpectedly).
        if store.settings.showVpnPlan, let p = store.plan {
            let planPct = min(100, max(0, p.progress * 100))
            if planPct >= 95 {
                let prefix = L10n.t("套餐", "Plan", lang)
                return .badge(
                    text: "\(prefix) \(Int(planPct.rounded()))%",
                    severe: true,
                    symbol: "exclamationmark.circle.fill",
                    tooltip: tooltip
                )
            }
        }

        return .lamps(
            items: fallbackItems,
            isDark: isDark,
            tooltip: tooltip,
            accessibility: Self.formatAccessibilityLabel(activeSummary: activeSummary, store: store, now: now, lang: lang)
        )
    }

    private static func formatAccessibilityLabel(activeSummary: String, store: TrafficStore, now: Date, lang: AppLanguage) -> String {
        let title = L10n.t("流量与额度", "TrafficFloat", lang)
        let warnings = highNonCodexWarnings(store: store, now: now)
        if warnings.isEmpty {
            return "\(title) · \(activeSummary)"
        }
        let short = warnings.map { "\($0.title) \($0.percent)%" }.joined(separator: L10n.isChinese(lang) ? "、" : ", ")
        let highLabel = L10n.t("偏高：", "High: ", lang)
        return "\(title) · \(activeSummary) · \(highLabel)\(short)"
    }

    private static func highNonCodexWarnings(
        store: TrafficStore,
        now: Date
    ) -> [(title: String, window: String, percent: Int, resetsAt: Date?)] {
        let enabled = Set(store.enabledModelSlots.map(\.provider))
        var out: [(title: String, window: String, percent: Int, resetsAt: Date?)] = []
        for card in store.quotas where card.provider != "codex" && enabled.contains(card.provider) && card.isActive(now: now, maxAge: 6 * 3600) {
            if let tight = card.tightest(now: now), tight.usedPercent >= 90 {
                out.append((
                    title: card.title,
                    window: tight.name,
                    percent: Int(min(100, max(0, tight.usedPercent)).rounded()),
                    resetsAt: tight.resetsAt
                ))
            }
        }
        return out
    }

    private static func formatActiveSummary(_ items: [LampItem], lang: AppLanguage) -> String {
        let sep = L10n.isChinese(lang) ? "、" : ", "
        let active = items.compactMap { item -> String? in
            switch item.state {
            case .working:
                return item.activeCount > 0 ? "\(item.badge)(\(item.activeCount))" : item.badge
            case .waiting:
                let waitText = L10n.t("等确认", " wait", lang)
                return item.activeCount > 0 ? "\(item.badge)\(waitText)(\(item.activeCount))" : "\(item.badge)\(waitText)"
            case .error:
                return "\(item.badge)\(L10n.t("出错", " err", lang))"
            case .completed:
                return "\(item.badge)\(L10n.t("刚完成", " done", lang))"
            case .idle:
                return nil
            }
        }
        if active.isEmpty {
            return L10n.t("\(items.count) 个模型空闲", "\(items.count) idle", lang)
        }
        return L10n.t("活跃：", "Active: ", lang) + active.joined(separator: sep)
    }

    private func buildTooltip(store: TrafficStore, activeSummary: String, now: Date, lang: AppLanguage) -> String {
        var lines: [String] = [activeSummary]
        if store.settings.showVpnPlan {
            if let p = store.plan {
                let pct = Int((min(1, max(0, p.progress)) * 100).rounded())
                lines.append(L10n.t("VPN 套餐：已用 \(pct)%（剩余 \(p.remaining)）", "VPN Plan: \(pct)% used (\(p.remaining) left)", lang))
            } else {
                lines.append(L10n.t("VPN 套餐：未读到数据", "VPN Plan: no data", lang))
            }
        }
        if store.settings.enableCodexAlerts, let ch = store.codexHealth {
            lines.append("Codex: \(L10n.codexHeadline(ch, lang: lang))")
            if let first = ch.issues.first {
                lines.append(first.detail)
            }
        }
        for w in Self.highNonCodexWarnings(store: store, now: now) {
            let reset = w.resetsAt.map { " (\(L10n.reset($0, lang: lang)))" } ?? ""
            lines.append("\(w.title) \(w.window): \(w.percent)%\(reset)")
        }
        return SeoulClaudeParser.redactEmails(in: lines.joined(separator: "\n"))
    }

    private static func makeArcPath(
        center: CGPoint,
        radius: CGFloat,
        startAngle: Double,
        endAngle: Double,
        progress: Double
    ) -> NSBezierPath {
        let path = NSBezierPath()
        let p = min(1, max(0, progress))
        guard p > 0 else { return path }
        let target = startAngle + (endAngle - startAngle) * p
        let steps = max(8, Int((28 * p).rounded(.up)))
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = startAngle + (target - startAngle) * t
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * radius, y: center.y + CGFloat(sin(a)) * radius)
            if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
        }
        path.lineCapStyle = .round
        return path
    }

    private static func ambientColor(for state: AgentLightState, isDark: Bool) -> (glow: NSColor, stroke: NSColor, letter: NSColor)? {
        switch state {
        case .idle:
            return nil
        case .working:
            let base = isDark ? NSColor(srgbRed: 0.24, green: 0.62, blue: 1.0, alpha: 1.0)
                              : NSColor(srgbRed: 0.05, green: 0.44, blue: 0.92, alpha: 1.0)
            let letter = isDark ? NSColor.white : NSColor(srgbRed: 0.04, green: 0.30, blue: 0.68, alpha: 1.0)
            return (base, base, letter)
        case .waiting:
            let base = NSColor(srgbRed: 0.92, green: 0.50, blue: 0.04, alpha: 1.0)
            let letter = isDark ? NSColor.white : NSColor(srgbRed: 0.62, green: 0.28, blue: 0.0, alpha: 1.0)
            return (base, base, letter)
        case .completed:
            let base = isDark ? NSColor(srgbRed: 0.22, green: 0.82, blue: 0.44, alpha: 1.0)
                              : NSColor(srgbRed: 0.08, green: 0.62, blue: 0.28, alpha: 1.0)
            let letter = isDark ? NSColor.white : NSColor(srgbRed: 0.04, green: 0.42, blue: 0.16, alpha: 1.0)
            return (base, base, letter)
        case .error:
            let base = isDark ? NSColor(srgbRed: 1.0, green: 0.32, blue: 0.28, alpha: 1.0)
                              : NSColor(srgbRed: 0.86, green: 0.15, blue: 0.15, alpha: 1.0)
            let letter = isDark ? NSColor.white : NSColor(srgbRed: 0.62, green: 0.06, blue: 0.06, alpha: 1.0)
            return (base, base, letter)
        }
    }

    /// Renders 4 compact SplitRingGauge-style circular rings (F, O, G, C) matching TrafficFloat's original look.
    /// Uses flipped coordinates (+x right, +y down) so arc angles match `Views.swift`'s `SplitRingGauge` 1:1.
    private static func makeLampStripImage(items: [LampItem], isDark: Bool, accessibilityDescription: String = "Model status rings") -> NSImage {
        let diameter = CGFloat(MenuBarRingLayout.diameter)
        let gap = CGFloat(MenuBarRingLayout.gap)
        let padX = CGFloat(MenuBarRingLayout.padX)
        let height = CGFloat(MenuBarRingLayout.height)
        let width = CGFloat(MenuBarRingLayout.stripWidth(ringCount: items.count))

        // Exact SplitRingGauge angles (+x right, +y down):
        // Upper short arc (5h): 1.22π -> 1.78π across top (1.5π).
        // Lower long arc (1w): 1.10π -> -0.10π across bottom (0.5π).
        let upperStart = Double.pi * 1.22
        let upperEnd = Double.pi * 1.78
        let lowerStart = Double.pi * 1.10
        let lowerEnd = -Double.pi * 0.10

        let image = NSImage(size: NSSize(width: width, height: height), flipped: true) { rect in
            let centerY = rect.midY
            for (idx, item) in items.enumerated() {
                let cx = padX + CGFloat(idx) * (diameter + gap) + diameter / 2
                let center = CGPoint(x: cx, y: centerY)
                let sf = item.shortBucket.map { Double($0) / 100.0 }
                let lf = item.longBucket.map { Double($0) / 100.0 }
                let hasProgress = (sf ?? 0) > 0 || (lf ?? 0) > 0

                let upperWidth: CGFloat = 1.2
                let lowerWidth: CGFloat = 1.35
                let radius = (diameter - lowerWidth) / 2

                let trackColor: NSColor
                let progressColor: NSColor
                let letterColor: NSColor
                let letterWeight: NSFont.Weight

                if let active = ambientColor(for: item.state, isDark: isDark) {
                    // Soft radial backlight halo inside the circle matching the original floating lamp aesthetic.
                    let haloRect = NSRect(
                        x: cx - diameter * 0.56,
                        y: centerY - diameter * 0.56,
                        width: diameter * 1.12,
                        height: diameter * 1.12
                    )
                    let centerAlpha: CGFloat = isDark ? 0.42 : 0.28
                    let midAlpha: CGFloat = isDark ? 0.20 : 0.14
                    if let gradient = NSGradient(colorsAndLocations:
                        (active.glow.withAlphaComponent(centerAlpha), 0.0),
                        (active.glow.withAlphaComponent(midAlpha), 0.58),
                        (active.glow.withAlphaComponent(0.0), 1.0)
                    ) {
                        gradient.draw(in: NSBezierPath(ovalIn: haloRect), relativeCenterPosition: .zero)
                    }
                    trackColor = active.stroke.withAlphaComponent(hasProgress ? 0.46 : 0.80)
                    progressColor = active.stroke
                    letterColor = active.letter
                    letterWeight = .semibold
                } else {
                    let ink = isDark ? NSColor.white : NSColor.black
                    trackColor = ink.withAlphaComponent(isDark ? 0.26 : 0.22)
                    if item.quotaWarnLevel >= 2 {
                        progressColor = isDark ? NSColor(srgbRed: 1.0, green: 0.32, blue: 0.28, alpha: 1.0)
                                               : NSColor(srgbRed: 0.86, green: 0.15, blue: 0.15, alpha: 1.0)
                    } else if item.quotaWarnLevel == 1 {
                        progressColor = NSColor(srgbRed: 0.92, green: 0.50, blue: 0.04, alpha: 1.0)
                    } else {
                        progressColor = ink.withAlphaComponent(isDark ? 0.90 : 0.82)
                    }
                    letterColor = ink.withAlphaComponent(isDark ? 0.88 : 0.80)
                    letterWeight = .regular
                }

                // Track arcs
                trackColor.setStroke()
                let upperTrack = makeArcPath(center: center, radius: radius, startAngle: upperStart, endAngle: upperEnd, progress: 1)
                upperTrack.lineWidth = upperWidth
                upperTrack.stroke()

                let lowerTrack = makeArcPath(center: center, radius: radius, startAngle: lowerStart, endAngle: lowerEnd, progress: 1)
                lowerTrack.lineWidth = lowerWidth
                lowerTrack.stroke()

                // Progress arcs
                progressColor.setStroke()
                if let sf, sf > 0 {
                    let upperProg = makeArcPath(center: center, radius: radius, startAngle: upperStart, endAngle: upperEnd, progress: max(0.08, sf))
                    upperProg.lineWidth = upperWidth + (item.state == .idle ? 0 : 0.25)
                    upperProg.stroke()
                }
                if let lf, lf > 0 {
                    let lowerProg = makeArcPath(center: center, radius: radius, startAngle: lowerStart, endAngle: lowerEnd, progress: max(0.05, lf))
                    lowerProg.lineWidth = lowerWidth + (item.state == .idle ? 0 : 0.25)
                    lowerProg.stroke()
                }

                // Delicate rounded center letter (matching SplitRingGauge typography)
                let fontSize: CGFloat = 7.4
                let baseFont = NSFont.systemFont(ofSize: fontSize, weight: letterWeight)
                let font = baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: fontSize) } ?? baseFont
                let attr = NSAttributedString(string: item.badge, attributes: [
                    .font: font,
                    .foregroundColor: letterColor,
                ])
                let sz = attr.size()
                attr.draw(at: NSPoint(x: cx - sz.width / 2, y: centerY - sz.height / 2 + 0.1))
            }
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = accessibilityDescription
        return image
    }

    /// Draws a crisp non-template rounded pill (`isTemplate = false`) so macOS never strips red/orange warning color.
    private static func makeBadgeImage(text: String, severe: Bool, symbolName: String) -> NSImage {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let attrText = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrText.size()

        let hPadding: CGFloat = 6
        let iconSize: CGFloat = 11.5
        let gap: CGFloat = 3.5
        let height: CGFloat = 18
        let width = ceil(hPadding + iconSize + gap + textSize.width + hPadding)

        let bgColor = severe
            ? NSColor.systemRed
            : NSColor(srgbRed: 0.85, green: 0.42, blue: 0.0, alpha: 1.0)

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            bgColor.setFill()
            pill.fill()

            let symConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(symConfig) {
                let iconY = (rect.height - iconSize) / 2
                symbol.draw(in: NSRect(x: hPadding, y: iconY, width: iconSize, height: iconSize))
            }

            let textY = (rect.height - textSize.height) / 2 + 0.5
            attrText.draw(at: NSPoint(x: hPadding + iconSize + gap, y: textY))
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = text
        return image
    }
}
