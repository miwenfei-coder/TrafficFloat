import SwiftUI
import AppKit
import TrafficCore

struct ArcSegment: Shape {
    var startAngle: Double
    var endAngle: Double
    var progress: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let p = min(1, max(0, progress))
        guard p > 0 else { return path }
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) / 2
        let target = startAngle + (endAngle - startAngle) * p
        let steps = max(6, Int((24 * p).rounded(.up)))
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = startAngle + (target - startAngle) * t
            let pt = CGPoint(x: cx + CGFloat(cos(a)) * r, y: cy + CGFloat(sin(a)) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }
}

/// Split-ring gauge:
/// - Upper short arc (~100° at top) = 5-hour window (5h)
/// - Lower long arc (~216° wrapping bottom) = 1-week window (1w)
/// Delicate thin lines and light typography with adaptive Liquid Glass legibility.
struct SplitRingGauge: View {
    var shortFraction: Double?
    var longFraction: Double?
    var badge: String = ""
    var ambientState: AgentLightState = .idle
    var size: CGFloat = 36
    var lineWidth: CGFloat = 1.4
    var tintByAmbient: Bool = false

    // In screen coordinates (+x right, +y down):
    // Top is 1.5π, Left is 1.0π, Bottom is 0.5π, Right is 0.0π (or 2.0π).
    // Upper short arc (5h): 1.22π -> 1.78π (span 0.56π ≈ 101° at top).
    // Lower long arc (1w): 1.10π -> -0.10π (span 1.20π ≈ 216° wrapping bottom and rising above equator).
    private let upperStart = Double.pi * 1.22
    private let upperEnd = Double.pi * 1.78
    private let lowerStart = Double.pi * 1.10
    private let lowerEnd = -Double.pi * 0.10

    private var ambientTint: Color? {
        guard tintByAmbient else { return nil }
        switch ambientState {
        case .idle: return nil
        case .working: return .blue
        case .waiting: return .orange
        case .completed: return .green
        case .error: return .red
        }
    }

    var body: some View {
        let sf = shortFraction.map { min(1, max(0, $0)) }
        let lf = longFraction.map { min(1, max(0, $0)) }
        let hasProgress = (sf ?? 0) > 0 || (lf ?? 0) > 0
        let upperWidth = max(1.1, lineWidth * 0.88)
        let lowerWidth = lineWidth
        let tint = ambientTint
        let trackStyle: Color = tint.map { $0.opacity(hasProgress ? 0.45 : 0.78) } ?? .primary.opacity(0.24)
        let progStyle: Color = tint ?? .primary
        ZStack {
            if let tint {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [tint.opacity(0.32), tint.opacity(0.10), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: size * 0.58
                        )
                    )
                    .frame(width: size * 1.16, height: size * 1.16)
            }
            ZStack {
                ArcSegment(startAngle: upperStart, endAngle: upperEnd, progress: 1)
                    .stroke(trackStyle, style: StrokeStyle(lineWidth: upperWidth, lineCap: .round))
                if let sf, sf > 0 {
                    ArcSegment(startAngle: upperStart, endAngle: upperEnd, progress: max(0.08, sf))
                        .stroke(progStyle, style: StrokeStyle(lineWidth: tint == nil ? upperWidth : upperWidth + 0.2, lineCap: .round))
                }
                ArcSegment(startAngle: lowerStart, endAngle: lowerEnd, progress: 1)
                    .stroke(trackStyle, style: StrokeStyle(lineWidth: lowerWidth, lineCap: .round))
                if let lf, lf > 0 {
                    ArcSegment(startAngle: lowerStart, endAngle: lowerEnd, progress: max(0.05, lf))
                        .stroke(progStyle, style: StrokeStyle(lineWidth: tint == nil ? lowerWidth : lowerWidth + 0.2, lineCap: .round))
                }
            }
            .padding(lowerWidth / 2)

            if !badge.isEmpty {
                Text(badge)
                    .font(.system(size: round(size * 0.38), weight: tint == nil ? .light : .medium, design: .rounded))
                    .foregroundStyle(tint ?? .primary)
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .anchorPreference(key: GlassLightAnchorKey.self, value: .bounds) {
            [GlassLightAnchor(id: "quota-\(badge)", bounds: $0, state: ambientState)]
        }
    }
}

/// Single-ring gauge for the airport package quota, matching the thin Liquid Glass style of SplitRingGauge.
struct PlanRingGauge: View {
    var fraction: Double?
    var badge: String = "V"
    var ambientState: AgentLightState = .idle
    var size: CGFloat = 36
    var lineWidth: CGFloat = 1.4

    // Sweeps clockwise from top (-0.5π to +1.5π).
    private let startAngle = -Double.pi * 0.5
    private let endAngle = Double.pi * 1.5

    var body: some View {
        let f = fraction.map { min(1, max(0, $0)) }
        ZStack {
            ZStack {
                ArcSegment(startAngle: startAngle, endAngle: endAngle, progress: 1)
                    .stroke(.primary.opacity(0.24), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                if let f, f > 0 {
                    ArcSegment(startAngle: startAngle, endAngle: endAngle, progress: max(0.05, f))
                        .stroke(.primary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                }
            }
            .padding(lineWidth / 2)

            Text(badge)
                .font(.system(size: round(size * 0.38), weight: .light, design: .rounded))
                .foregroundStyle(.primary)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .anchorPreference(key: GlassLightAnchorKey.self, value: .bounds) {
            [GlassLightAnchor(id: "plan-\(badge)", bounds: $0, state: ambientState)]
        }
    }
}

struct FloatView: View {
    /// Compact single-row horizontal strip when collapsed (~34pt tall), wider details panel when expanded.
    static let miniWidth: CGFloat = 248
    static let homeWidth: CGFloat = 248
    static let expandedWidth: CGFloat = 320
    /// Transparent margin around the glass so its edge light is not clipped by the window bounds.
    static let glassMargin: CGFloat = 6
    @ObservedObject var store: TrafficStore
    @State private var expanded = false
    var openEvents: () -> Void = {}
    var openSettings: () -> Void = {}
    var onHide: () -> Void = {}

    private var isOpen: Bool {
        expanded
    }

    private var lang: AppLanguage { store.settings.language }

    private var activeQuotaCount: Int {
        store.visibleActiveQuotas(now: Date()).count + (store.settings.showVpnPlan ? 1 : 0)
    }

    private var currentWidth: CGFloat {
        if isOpen { return Self.expandedWidth }
        let extraRings = max(0, activeQuotaCount - 4)
        return Self.homeWidth + CGFloat(extraRings) * 30
    }

    var body: some View {
        let radius: CGFloat = isOpen ? 24 : 17
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        standardBody
            .environment(\.colorScheme, .dark)
            .frame(width: currentWidth)
            .backgroundPreferenceValue(GlassLightAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    let lamps = anchors.compactMap {
                        GlassLamp.make(id: $0.id, frame: proxy[$0.bounds], state: $0.state)
                    }
                    // Real desktop blur stays fixed. The virtual lamps and their edge
                    // response are composited inside this material, BELOW all text/rings.
                    ZStack {
                        // Hit-test floor: a transparent window passes clicks through its see-through areas,
                        // so the whole glass shape must claim them. Alpha is non-zero but invisible.
                        shape.fill(Color.black.opacity(0.004))
                        // Native Liquid Glass: shows and refracts what is behind the window.
                        Color.clear.glassEffect(.regular, in: shape)
                        // Medium grey scrim behind the lamps and text, so white text stays readable
                        // over very light backdrops. It is always on for now.
                        shape.fill(Color(white: 0.40).opacity(0.30))
                        GlassBacklightSurface(lamps: lamps, radius: radius).clipShape(shape)
                    }
                    .contentShape(shape)
                }
            }
            // No margin on top: the glass sits flush with the window top (and so with the menu bar).
            .padding(EdgeInsets(top: 0, leading: Self.glassMargin, bottom: Self.glassMargin, trailing: Self.glassMargin))
            .contextMenu {
                Button(expanded ? L10n.t("收起详情", "Collapse Details", lang) : L10n.t("展开详情", "Expand Details", lang)) { expanded.toggle() }
                Button(L10n.t("立即刷新数据", "Refresh Now", lang)) { store.refreshNow() }
                let modeLabel = store.ambientDemoState.map { L10n.stateLabel($0, lang: lang) } ?? L10n.t("自动监测", "Auto", lang)
                Button(L10n.t("切换灯光演示（当前：\(modeLabel)）", "Cycle Lamp Demo (\(modeLabel))", lang)) {
                    store.cycleAmbientDemo()
                }
                if store.ambientDemoState != nil {
                    Button(L10n.t("恢复灯光自动监测", "Resume Auto Monitoring", lang)) { store.ambientDemoState = nil }
                }
                Button(L10n.t("隐藏浮窗（后台继续监测）", "Hide Float (Keep Monitoring)", lang), action: onHide)
                Divider()
                Button(L10n.t("设置…", "Settings…", lang), action: openSettings)
                Button(L10n.t("提醒记录…", "History…", lang), action: openEvents)
                Divider()
                Button(L10n.t("退出 FLOW（停止监测）", "Quit FLOW", lang)) { NSApplication.shared.terminate(nil) }
            }
    }

    var standardBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            compactBar
            if expanded {
                Divider()
                ScrollView { details.padding(.trailing, 4) }
                    .frame(maxHeight: min(520, (NSScreen.main?.visibleFrame.height ?? 800) - 300))
                Divider()
                bottomBar
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isOpen ? 8 : 5)
        .animation(.smooth(duration: 0.2), value: expanded)
        .onChange(of: store.quickMenuOpen) { _, _ in
            // Double-click on the bar now simply expands or collapses the details.
            expanded.toggle()
        }
    }

    /// Settings live at the very bottom of the expanded view.
    var bottomBar: some View {
        HStack(spacing: 6) {
            Button(L10n.t("隐藏", "Hide", lang), action: onHide)
            Button(L10n.t("设置…", "Settings…", lang), action: openSettings)
            Button(L10n.t("记录…", "History…", lang), action: openEvents)
            let demoLabel = store.ambientDemoState.map {
                L10n.t("灯光:", "Lamp:", lang) + Self.shortDemoName($0, lang: lang)
            } ?? L10n.t("灯光:自动", "Lamp:Auto", lang)
            Button(demoLabel) {
                store.cycleAmbientDemo()
            }
            .help(L10n.t("点击切换灯光演示：逐盏查看，最后是全部同时亮", "Cycle lamp demo: one ring at a time, then all together", lang))
            Spacer(minLength: 4)
            Button(L10n.t("退出", "Quit", lang)) { NSApplication.shared.terminate(nil) }
                .tint(.red)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    static func shortDemoName(_ state: AgentLightState, lang: AppLanguage = .auto) -> String {
        switch state {
        case .idle: return L10n.t("熄灯", "Off", lang)
        case .working: return L10n.t("蓝光", "Blue", lang)
        case .waiting: return L10n.t("琥珀", "Amber", lang)
        case .completed: return L10n.t("绿光", "Green", lang)
        case .error: return L10n.t("红光", "Red", lang)
        }
    }

    /// Quota rings and proxy upload/download rates.
    var compactBar: some View {
        let now = Date()
        let active = store.visibleActiveQuotas(now: now)
        let showVPN = store.settings.showVpnPlan
        let planLight: AgentLightState = {
            if let demo = store.ambientDemoState {
                if store.isAmbientDemoAll { return TrafficStore.mixDemoState(ringIndex: 0) }
                return store.ambientDemoTarget == 0 ? demo : .idle
            }
            guard let p = store.plan?.progress else { return .idle }
            if p >= 0.90 { return .error }
            if p >= 0.75 { return .waiting }
            return .idle
        }()
        return HStack(spacing: 6) {
            if showVPN {
                PlanRingGauge(fraction: store.plan?.progress, badge: "V", ambientState: planLight, size: 24, lineWidth: 1.35)
                    .help(Self.planHelpText(store.plan, lang: lang))
                    .accessibilityLabel(Self.planHelpText(store.plan, lang: lang))
            } else if active.isEmpty {
                PlanRingGauge(fraction: nil, badge: "TF", ambientState: .idle, size: 24, lineWidth: 1.35)
                    .help(L10n.t("未启用模型圆环或 VPN 套餐", "No model rings or VPN plan enabled", lang))
                    .accessibilityLabel(L10n.t("未启用模型圆环或 VPN 套餐", "No model rings or VPN plan enabled", lang))
            }

            if showVPN && !active.isEmpty {
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(.primary.opacity(0.22))
                    .frame(width: 0.65, height: 14)
            }

            ForEach(active) { card in
                let amb = store.ambientStatus(for: card.provider)
                let pair = card.primaryPair(now: now)
                SplitRingGauge(
                    shortFraction: pair?.shortFraction,
                    longFraction: pair?.longFraction,
                    badge: store.badge(for: card),
                    ambientState: amb.state,
                    size: 24,
                    lineWidth: 1.35
                )
                .help(Self.ringHelpText(card, title: store.displayTitle(for: card), ambient: amb, now: now, lang: lang))
                .accessibilityLabel(Self.ringHelpText(card, title: store.displayTitle(for: card), ambient: amb, now: now, lang: lang))
            }

            if showVPN {
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(.primary.opacity(0.22))
                    .frame(width: 0.65, height: 14)

                VStack(alignment: .leading, spacing: 1) {
                    let upload = store.oix.rate.map { FixedFormat.rate($0.upload) } ?? "—"
                    let download = store.oix.rate.map { FixedFormat.rate($0.download) } ?? "—"
                    Text("↑ \(upload)").accessibilityLabel(L10n.t("上行 \(upload)", "Upload \(upload)", lang))
                    Text("↓ \(download)").foregroundStyle(.secondary).accessibilityLabel(L10n.t("下行 \(download)", "Download \(download)", lang))
                }
                .font(.system(size: 9.5).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .help(L10n.t("代理实时上行和下行速度", "Live proxy upload and download rate", lang))
            } else {
                Spacer(minLength: 4)
            }

            Button { expanded.toggle() } label: {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .light))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(expanded ? L10n.t("收起详情", "Collapse Details", lang) : L10n.t("展开详情", "Expand Details", lang))
            .accessibilityLabel(expanded ? L10n.t("收起详情", "Collapse Details", lang) : L10n.t("展开详情", "Expand Details", lang))
        }
    }

    /// One shared style for every quota bar: same height, same type sizes, colour only by level.
    static func level(_ fraction: Double) -> Color {
        fraction >= 0.9 ? .red : (fraction >= 0.75 ? .orange : .green)
    }

    func usageBar(title: String, subtitle: String, fraction: Double, value: String, footnote: String) -> some View {
        let f = min(1, max(0, fraction))
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                Text(value).font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1).fixedSize()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Self.level(f)).frame(width: max(f > 0 ? 6 : 0, g.size.width * f))
                }
            }
            .frame(height: 4)
            Text(footnote).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    static func quotaBadge(_ card: QuotaCard) -> String {
        switch card.provider {
        case "factory": return card.accountNumber.map { "F\($0)" } ?? "F"
        case "codex": return card.accountNumber.map { "O\($0)" } ?? "O"
        case "agy-cli", "antigravity": return "G"
        case "claude", "claude-code", "seoul-claude": return "C"
        default: return String(card.title.prefix(1)).uppercased()
        }
    }

    static func planHelpText(_ plan: PlanUsage?, lang: AppLanguage = .auto) -> String {
        guard let p = plan else {
            return L10n.t("VPN 套餐：未读取到数据（点击展开详情）", "VPN plan: no data (click for details)", lang)
        }
        let pct = Int((min(1, max(0, p.progress)) * 100).rounded())
        return L10n.t(
            "VPN 套餐：已用 \(p.totalUsed) / \(p.totalTraffic)（\(pct)%，剩余 \(p.remaining)，点击展开详情）",
            "VPN plan: \(p.totalUsed) / \(p.totalTraffic) (\(pct)%, \(p.remaining) left, click for details)",
            lang
        )
    }

    static func ringHelpText(_ card: QuotaCard, title: String? = nil, ambient: ProviderAmbientStatus = ProviderAmbientStatus(), now: Date = Date(), lang: AppLanguage = .auto) -> String {
        let displayName = title ?? card.title
        let pair = card.primaryPair(now: now)
        let s = pair?.shortWindow.map { L10n.t("5h 已用 \(Int($0.usedPercent.rounded()))%", "5h \(Int($0.usedPercent.rounded()))%", lang) } ?? "5h —"
        let l = pair?.longWindow.map { L10n.t("1w 已用 \(Int($0.usedPercent.rounded()))%", "1w \(Int($0.usedPercent.rounded()))%", lang) } ?? "1w —"
        let pool = (pair?.pool.isEmpty == false) ? (L10n.isChinese(lang) ? "（\(pair!.pool)）" : " (\(pair!.pool))") : ""
        let stateText = L10n.stateLabel(ambient.state, lang: lang)
        var statusLine = L10n.t("状态：\(stateText)", "Status: \(stateText)", lang)
        if !ambient.model.isEmpty {
            statusLine += " · \(ambient.model)"
        }
        if !ambient.threadTitle.isEmpty {
            statusLine += L10n.isChinese(lang) ? "（\(ambient.threadTitle)）" : " (\(ambient.threadTitle))"
        }
        let account = card.accountHint.map { " · \($0)" } ?? ""
        return L10n.t(
            "\(displayName)\(account)\(pool)｜\(statusLine)\n额度：上半短弧 \(s) · 下半长弧 \(l)",
            "\(displayName)\(account)\(pool) | \(statusLine)\nQuota: top arc \(s) · bottom arc \(l)",
            lang
        )
    }

    var usageList: some View {
        let now = Date()
        let active = store.visibleActiveQuotas(now: now)
        let showVPN = store.settings.showVpnPlan
        return HStack(spacing: 11) {
            if showVPN {
                Button {
                    expanded.toggle()
                } label: {
                    PlanRingGauge(fraction: store.plan?.progress, badge: "V", size: 28, lineWidth: 1.6)
                }
                .buttonStyle(.plain)
                .help(Self.planHelpText(store.plan, lang: lang))
                .accessibilityLabel(Self.planHelpText(store.plan, lang: lang))
            }

            if showVPN && !active.isEmpty {
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(.primary.opacity(0.22))
                    .frame(width: 0.65, height: 18)
            }

            ForEach(active) { card in
                let amb = store.ambientStatus(for: card.provider)
                let pair = card.primaryPair(now: now)
                Button {
                    expanded.toggle()
                } label: {
                    SplitRingGauge(
                        shortFraction: pair?.shortFraction,
                        longFraction: pair?.longFraction,
                        badge: store.badge(for: card),
                        ambientState: amb.state,
                        size: 28,
                        lineWidth: 1.6
                    )
                }
                .buttonStyle(.plain)
                .help(Self.ringHelpText(card, title: store.displayTitle(for: card), ambient: amb, now: now, lang: lang))
                .accessibilityLabel(Self.ringHelpText(card, title: store.displayTitle(for: card), ambient: amb, now: now, lang: lang))
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 1)
    }

    var details: some View {
        QuotaDetailsContent(store: store, includeCodexAlertBanner: true)
    }
}

struct CodexAlertBannerView: View {
    var snapshot: CodexHealthSnapshot
    var lang: AppLanguage = .auto

    var body: some View {
        let severe = snapshot.severity >= .critical
        let accent: Color = severe ? .red : .orange
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: severe ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(accent)
                Text(L10n.codexHeadline(snapshot, lang: lang))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(accent)
                Spacer(minLength: 4)
                Text(snapshot.checkedAt, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(snapshot.issues) { issue in
                Text("• \(issue.detail)")
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !snapshot.accounts.isEmpty {
                Divider().opacity(0.45)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(snapshot.accounts) { acct in
                        CodexAccountRow(account: acct, lang: lang)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(0.65), lineWidth: 1)
        )
    }
}

struct CodexAccountRow: View {
    var account: CodexAccountSummary
    var lang: AppLanguage = .auto

    var body: some View {
        let summaryText: String = {
            if account.windows.isEmpty {
                return account.status == .disabled
                    ? L10n.t("无额度记录", "No quota data", lang)
                    : L10n.codexAccountStatus(account.status, lang: lang)
            }
            return account.windows.map { w in
                let used = Int(w.usedPercent.rounded())
                let capText = w.isCapped
                    ? L10n.t("上限 \(Int(w.effectiveCap.rounded()))%", "cap \(Int(w.effectiveCap.rounded()))%", lang)
                    : L10n.t("无上限", "no cap", lang)
                return L10n.isChinese(lang) ? "\(w.name) \(used)%（\(capText)）" : "\(w.name) \(used)% (\(capText))"
            }.joined(separator: " · ")
        }()
        let stateColor: Color = {
            switch account.status {
            case .healthy: return .green
            case .nearCap: return .orange
            case .blockedCapped, .blockedUnreadable: return .red
            case .unreadableAllowed: return .orange
            case .warmingUp: return .secondary
            case .disabled: return .secondary
            }
        }()
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(account.label)
                .font(.caption2.weight(.semibold))
                .fixedSize()
            Text(account.isEnabled ? L10n.t("已开启", "On", lang) : L10n.t("已关闭", "Off", lang))
                .font(.caption2)
                .foregroundStyle(account.isEnabled ? stateColor : .secondary)
                .fixedSize()
            Spacer(minLength: 4)
            Text(summaryText)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(account.isEnabled ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

struct QuotaDetailsContent: View {
    @ObservedObject var store: TrafficStore
    var includeCodexAlertBanner: Bool

    private var lang: AppLanguage { store.settings.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.settings.enableCodexAlerts, store.slotConfig(for: "codex").enabled, let ch = store.codexHealth {
                if !ch.issues.isEmpty {
                    if includeCodexAlertBanner {
                        CodexAlertBannerView(snapshot: ch, lang: lang)
                    }
                } else {
                    codexHealthyCard(ch)
                }
            }
            MemoryPanel(store: store)
            quotaSection
            Divider()
            modelsSection
            Divider()
            HStack {
                Text(L10n.t("服务出口", "Service Egress", lang)).font(.subheadline.weight(.semibold))
                Spacer()
                Button(L10n.t("检测出口", "Egress", lang)) { store.checkEgress() }
                    .controlSize(.small)
                    .disabled(store.agy.status == .checking || store.chatgpt.status == .checking)
            }
            egress("ChatGPT", store.chatgpt)
            egress("Claude", store.claude)
            agyEgressRow
            Text(store.localizedProxyText()).font(.caption2).foregroundStyle(.tertiary)
        }
    }

    func codexHealthyCard(_ snapshot: CodexHealthSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Text(L10n.t("Codex 账号池：正常", "Codex Pool: Healthy", lang))
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                Text(snapshot.recent429.active
                     ? L10n.t("有未恢复 429", "Unrecovered 429", lang)
                     : L10n.t("近 15 分钟无未恢复 429", "No 429 in last 15m", lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(snapshot.accounts) { acct in
                CodexAccountRow(account: acct, lang: lang)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    var quotaSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("套餐与订阅额度", "Plan & Quotas", lang)).font(.subheadline.weight(.semibold))
                Spacer()
                Button(L10n.t("刷新", "Refresh", lang)) { store.refreshNow() }
                    .controlSize(.small)
            }
            if store.settings.showVpnPlan {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.t("代理实时流量", "Live Proxy Traffic", lang)).font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        if let rate = store.oix.rate {
                            Text("↑ \(FixedFormat.rate(rate.upload))   ↓ \(FixedFormat.rate(rate.download))")
                                .font(.caption2.monospacedDigit())
                                .accessibilityLabel(L10n.t("上传 \(FixedFormat.rate(rate.upload))，下载 \(FixedFormat.rate(rate.download))", "Upload \(FixedFormat.rate(rate.upload)), Download \(FixedFormat.rate(rate.download))", lang))
                        } else {
                            Text(store.oix.waitingForSample
                                 ? L10n.t("采样中", "Sampling…", lang)
                                 : (store.oix.isConnected
                                    ? L10n.t("无法识别代理节点", "Proxy node unknown", lang)
                                    : L10n.t("FlClash 未连接", "FlClash disconnected", lang)))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text(L10n.t("按本机代理节点连接或 TUN 计数器估算，扣量以服务商为准。", "Estimated from local proxy/TUN counters; billing follows your provider.", lang))
                        .font(.caption2).foregroundStyle(.tertiary)
                    Divider()
                    if let p = store.plan {
                        let percent = p.progress.formatted(.percent.precision(.fractionLength(1)))
                        usageBar(title: L10n.t("VPN 套餐", "VPN Plan", lang),
                                 subtitle: L10n.t("已用 \(percent)", "\(percent) used", lang),
                                 fraction: p.progress,
                                 value: "\(p.totalUsed) / \(p.totalTraffic)",
                                 footnote: L10n.t("剩余 \(p.remaining) · 今日 \(p.todayUsed)", "\(p.remaining) left · \(p.todayUsed) today", lang))
                    } else {
                        Text(L10n.t("VPN 套餐：暂无数据。请在 FlClash 查看套餐后再试。", "VPN plan: no data. Open FlClash to refresh cache.", lang))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(L10n.t("套餐余量来自 FlClash 缓存，随客户端更新。", "Plan balance is read from local FlClash cache.", lang))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .padding(10)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            ForEach(store.visibleQuotas) { card in quotaCard(card) }
            Text(L10n.t("来自 Magpie、本机 Antigravity 与 Claude 记录；厂商只提供百分比。", "Read from Magpie, local Antigravity, and Claude records (percentages only).", lang))
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    func usageBar(title: String, subtitle: String, fraction: Double, value: String, footnote: String) -> some View {
        let f = min(1, max(0, fraction))
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).fixedSize()
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 4)
                Text(value).font(.caption.monospacedDigit().weight(.semibold)).lineLimit(1).fixedSize()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(FloatView.level(f)).frame(width: max(f > 0 ? 6 : 0, g.size.width * f))
                }
            }
            .frame(height: 4)
            Text(footnote).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    func quotaCard(_ card: QuotaCard) -> some View {
        let stale = card.isStale(now: Date(), maxAge: 6 * 3600)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(store.displayTitle(for: card)).font(.caption.weight(.semibold))
                if let account = card.accountHint { Text(account).font(.caption2).foregroundStyle(.secondary) }
                if !card.plan.isEmpty { Text(card.plan).font(.caption2).foregroundStyle(.secondary) }
                Spacer()
                if let r = card.readAt {
                    HStack(spacing: 0) {
                        Text(stale ? L10n.t("缓存未刷新 · ", "Cached · ", lang) : L10n.t("读取 ", "Read ", lang))
                        Text(r, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                    }
                    .font(.caption2)
                    .foregroundStyle(stale ? .orange : .secondary)
                }
            }
            if let reason = card.unavailableReason {
                Text(reason).font(.caption2).foregroundStyle(.tertiary)
            } else {
                let now = Date()
                ForEach(card.windows) { w in quotaRow(w, readAt: card.readAt, now: now) }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    func quotaRow(_ w: QuotaWindow, readAt: Date? = nil, now: Date = Date()) -> some View {
        let didReset = w.hasReset(readAt: readAt, now: now)
        let used = min(100, max(0, w.effectiveUsedPercent(readAt: readAt, now: now)))
        let remain = Int((100 - used).rounded())
        let footnote = didReset
            ? L10n.t("已重置（待刷新）", "Reset (awaiting refresh)", lang)
            : L10n.t("剩余 \(remain)%", "\(remain)% left", lang) + (w.resetsAt.map { " · " + L10n.reset($0, lang: lang) } ?? "")
        return usageBar(title: w.name, subtitle: "", fraction: used / 100,
                        value: L10n.t("已用 \(Int(used.rounded()))%", "\(Int(used.rounded()))% used", lang),
                        footnote: footnote)
    }

    var modelsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.t("模型用量 · 今日", "Today's Model Usage", lang)).font(.subheadline.weight(.semibold))
                Spacer()
                Text(L10n.t("\(store.models.reduce(0) { $0 + $1.requests }) 次/轮", "\(store.models.reduce(0) { $0 + $1.requests }) calls", lang))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let e = store.modelsError {
                Text(e).font(.caption).foregroundStyle(.secondary)
            } else if store.models.isEmpty {
                Text(L10n.t("今天暂无记录", "No records today", lang)).font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 5) {
                    ForEach(store.models.prefix(12)) { m in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(m.model).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            if m.errors > 0 {
                                Text(L10n.t("失败\(m.errors)", "err \(m.errors)", lang)).font(.caption2).foregroundStyle(.orange)
                            }
                            Spacer(minLength: 4)
                            if m.source == "t3" {
                                Text(L10n.t("\(m.requests)轮", "\(m.requests)t", lang)).font(.caption.monospacedDigit())
                                Text("T3").font(.caption2).foregroundStyle(.secondary)
                                    .frame(minWidth: 44, alignment: .trailing)
                            } else if m.source == "seoul" {
                                Text(L10n.t("\(m.requests)轮", "\(m.requests)t", lang)).font(.caption.monospacedDigit())
                                Text("Claude").font(.caption2).foregroundStyle(.secondary)
                                    .frame(minWidth: 44, alignment: .trailing)
                            } else {
                                Text(L10n.t("\(m.requests)次", "\(m.requests)×", lang)).font(.caption.monospacedDigit())
                                Text("\(Fmt.tokens(m.inputTokens + m.outputTokens))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(minWidth: 44, alignment: .trailing)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Text(L10n.t("来自 Magpie 网关、T3 本地与 Claude 今日记录。", "Merged from Magpie, local T3, and Claude records.", lang))
                    .font(.caption2).foregroundStyle(.tertiary).lineLimit(2)
            }
        }
    }

    private static let restrictedCountries: Set<String> = ["CN", "HK", "MO", "RU"]

    func egress(_ name: String, _ r: EgressResult) -> some View {
        HStack {
            Text(name).font(.callout)
            Spacer()
            switch r.status {
            case .unchecked: Text(L10n.t("未检测", "Unchecked", lang)).foregroundStyle(.secondary)
            case .notApplicable: Text(L10n.t("未启用代理", "No proxy", lang)).foregroundStyle(.secondary)
            case .checking: ProgressView().controlSize(.small)
            case .ok:
                let ok = !Self.restrictedCountries.contains(r.country.uppercased())
                Label(r.country, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(ok ? .green : .orange)
                if let d = r.checkedAt { Text(d, style: .time).font(.caption2).foregroundStyle(.tertiary) }
            case .failed:
                Label(L10n.t("失败", "Failed", lang), systemImage: "xmark.circle.fill").foregroundStyle(.red)
                let detailText = r.detail == "CONNECT_FAILED" ? L10n.t("连接失败", "Connection failed", lang) : r.detail
                Text(detailText).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .font(.callout)
    }

    var agyEgressRow: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("AGY")
            Spacer(minLength: 6)
            if store.agy.status == .checking {
                ProgressView().controlSize(.small).accessibilityLabel(L10n.t("正在检测 AGY 出口", "Checking AGY egress", lang))
            } else {
                let active = store.oix.agyExits.joined(separator: L10n.isChinese(lang) ? "、" : ", ")
                VStack(alignment: .trailing, spacing: 2) {
                    if !active.isEmpty {
                        Text(active).help(L10n.t("AGY 当前连接的代理出口节点", "Active proxy node for AGY", lang))
                    } else if store.agy.status == .ok {
                        Text(store.agy.detail)
                    } else if store.agy.status == .notApplicable {
                        Text(L10n.t("未启用代理", "No proxy", lang))
                            .foregroundStyle(.secondary)
                    } else if !store.settings.showVpnPlan && !store.oix.isConnected && store.agy.status == .unchecked {
                        Text(L10n.t("未检测", "Unchecked", lang))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.oix.isConnected
                             ? L10n.t("暂无活跃连接", "No active connections", lang)
                             : L10n.t("FlClash 未连接", "FlClash disconnected", lang))
                            .foregroundStyle(.secondary)
                    }
                    if store.agy.status == .ok, let at = store.agy.checkedAt {
                        let time = at.formatted(date: .omitted, time: .shortened)
                        Text(active.isEmpty || active == store.agy.detail
                             ? L10n.t("上次探测 \(time)", "Last probe \(time)", lang)
                             : L10n.t("上次探测 \(time) · \(store.agy.detail)", "Last probe \(time) · \(store.agy.detail)", lang))
                            .font(.caption2).foregroundStyle(.secondary)
                    } else if store.agy.status == .failed {
                        Text(L10n.t("本次未测到出口", "Probe failed", lang)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

@MainActor
final class StatusBarHoverState: ObservableObject {
    @Published var provider: String = "factory"
}

struct StatusBarHoverCardView: View {
    static let width: CGFloat = 320
    @ObservedObject var store: TrafficStore
    @ObservedObject var hoverState: StatusBarHoverState
    var onSelectProvider: (String) -> Void = { _ in }
    var onActivateThread: (ActiveThreadItem) -> Void = { _ in }

    private func stateAppearance(_ state: AgentLightState) -> (label: String, color: Color) {
        let lang = store.settings.language
        switch state {
        case .idle: return (L10n.stateLabel(.idle, lang: lang), .secondary)
        case .working: return (L10n.stateLabel(.working, lang: lang), .blue)
        case .waiting: return (L10n.stateLabel(.waiting, lang: lang), .orange)
        case .completed: return (L10n.stateLabel(.completed, lang: lang), .green)
        case .error: return (L10n.stateLabel(.error, lang: lang), .red)
        }
    }

    private func compactBar(fraction: Double, label: String, value: String, footnote: String) -> some View {
        let f = min(1, max(0, fraction))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(value)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(FloatView.level(f)).frame(width: max(f > 0 ? 5 : 0, g.size.width * f))
                }
            }
            .frame(height: 3.5)
            Text(footnote)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    var body: some View {
        let now = Date()
        let lang = store.settings.language
        let slots = store.enabledModelSlots

        Group {
            if slots.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("未启用任何模型圆环，请在「设置…」中开启。", "No model rings enabled. Turn them on in Settings…", lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Divider().opacity(0.45)
                    HStack(spacing: 6) {
                        Text(L10n.t("左键展开完整面板 · 右键菜单", "Click for dashboard · Right-click menu", lang))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 4)
                        if store.settings.showVpnPlan, let rate = store.oix.rate {
                            Text("↑ \(FixedFormat.rate(rate.upload)) ↓ \(FixedFormat.rate(rate.download))")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                let selected = slots.first { $0.provider == hoverState.provider } ?? slots[0]
                let amb = store.ambientStatus(for: selected.provider)
                let appearance = stateAppearance(amb.state)
                let qCard = store.quotas.first { $0.provider == selected.provider }
                let pair = qCard?.primaryPair(now: now)
                let isActive = amb.state != .idle
                let stateText = (amb.activeCount > 0 && (amb.state == .working || amb.state == .waiting))
                    ? "\(appearance.label) · \(amb.activeCount)"
                    : appearance.label

                VStack(alignment: .leading, spacing: 8) {
                    // Top model switcher strip
                    HStack(spacing: 4) {
                        ForEach(slots) { ch in
                            let chAmb = store.ambientStatus(for: ch.provider)
                            let chApp = stateAppearance(chAmb.state)
                            let isSelected = ch.provider == selected.provider
                            Button {
                                onSelectProvider(ch.provider)
                            } label: {
                                HStack(spacing: 3.5) {
                                    Circle()
                                        .fill(chApp.color.opacity(chAmb.state == .idle ? 0.45 : 1.0))
                                        .frame(width: 5, height: 5)
                                    Text("\(ch.badge) \(ch.shortTitle)")
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3.5)
                                .frame(maxWidth: .infinity)
                                .background(
                                    isSelected ? chApp.color.opacity(chAmb.state == .idle ? 0.14 : 0.18) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? (chAmb.state == .idle ? Color.primary.opacity(0.22) : chApp.color.opacity(0.55)) : Color.clear,
                                            lineWidth: 0.75
                                        )
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    // Focused model header
                    HStack(spacing: 8) {
                        SplitRingGauge(
                            shortFraction: pair?.shortFraction,
                            longFraction: pair?.longFraction,
                            badge: selected.badge,
                            ambientState: amb.state,
                            size: 28,
                            lineWidth: 1.5,
                            tintByAmbient: true
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(selected.title)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(1)
                                if let hint = qCard?.accountHint, !hint.isEmpty {
                                    Text(hint)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let plan = qCard?.plan, !plan.isEmpty {
                                    Text(plan)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            if !amb.model.isEmpty {
                                Text(amb.model)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 4)
                        Text(stateText)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isActive ? appearance.color : .secondary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2.5)
                            .background((isActive ? appearance.color : Color.secondary).opacity(0.14), in: Capsule())
                            .fixedSize()
                    }

                    // Codex pool & alerts
                    if selected.provider == "codex", store.settings.enableCodexAlerts, let ch = store.codexHealth {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(ch.issues) { issue in
                                Text("• \(issue.detail)")
                                    .font(.caption2)
                                    .foregroundStyle(issue.severity >= .critical ? .red : .orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !ch.accounts.isEmpty {
                                ForEach(ch.accounts) { acct in
                                    CodexAccountRow(account: acct, lang: lang)
                                }
                            }
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }

                    // Active / waiting conversations
                    if !amb.activeThreads.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(amb.activeThreads.prefix(6)) { item in
                                let st = stateAppearance(item.state)
                                let jumpable = item.source != "seoul"
                                Button {
                                    if jumpable { onActivateThread(item) }
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(st.color)
                                            .frame(width: 5, height: 5)
                                        if item.state == .waiting {
                                            Text(L10n.t("等确认", "Wait", lang))
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(.orange)
                                                .fixedSize()
                                        }
                                        Text(item.title)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(item.state == .waiting ? .orange : .primary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 4)
                                        if !item.model.isEmpty {
                                            Text(item.model)
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        if jumpable {
                                            Image(systemName: "arrow.up.forward.app")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3.5)
                                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .background(
                                        item.state == .waiting ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!jumpable)
                            }
                            if amb.activeThreads.count > 6 {
                                Text(L10n.t("另有 \(amb.activeThreads.count - 6) 个对话…", "+\(amb.activeThreads.count - 6) more…", lang))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                            }
                        }
                    } else {
                        Text(L10n.t("当前空闲 · 无进行中或等待确认的对话", "Idle · no active or waiting threads", lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    // Quota windows
                    if let qCard {
                        Divider().opacity(0.45)
                        if let reason = qCard.unavailableReason {
                            Text(reason)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        } else {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(qCard.windows.prefix(3)) { w in
                                    let didReset = w.hasReset(readAt: qCard.readAt, now: now)
                                    let used = min(100, max(0, w.effectiveUsedPercent(readAt: qCard.readAt, now: now)))
                                    let remain = Int((100 - used).rounded())
                                    let footnote = didReset
                                        ? L10n.t("已重置（待刷新）", "Reset (awaiting refresh)", lang)
                                        : L10n.t("剩 \(remain)%", "\(remain)% left", lang) + (w.resetsAt.map { " · " + L10n.reset($0, lang: lang) } ?? "")
                                    compactBar(
                                        fraction: used / 100,
                                        label: w.name,
                                        value: L10n.t("已用 \(Int(used.rounded()))%", "\(Int(used.rounded()))% used", lang),
                                        footnote: footnote
                                    )
                                }
                            }
                        }
                    }

                    // Footer hint
                    Divider().opacity(0.45)
                    HStack(spacing: 6) {
                        Text(L10n.t("左键展开完整面板 · 右键菜单", "Click for dashboard · Right-click menu", lang))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 4)
                        if store.settings.showVpnPlan, let rate = store.oix.rate {
                            Text("↑ \(FixedFormat.rate(rate.upload)) ↓ \(FixedFormat.rate(rate.download))")
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(11)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}

struct MenuBarPopoverView: View {
    static let width: CGFloat = 660
    @ObservedObject var store: TrafficStore
    var openEvents: () -> Void = {}
    var openSettings: () -> Void = {}

    private var lang: AppLanguage { store.settings.language }

    private var statusLabel: (text: String, color: Color) {
        let now = Date()
        let pressure = [store.localMemory, store.peerOffline ? nil : store.peerMemory].enumerated().compactMap { index, m in
            m?.fresh(Int(now.timeIntervalSince1970), remote: index == 1) == true ? m?.level : nil
        }.max() ?? 0
        if pressure == 4 { return (L10n.t("内存严重", "RAM Critical", lang), .red) }
        if store.settings.enableCodexAlerts, let ch = store.codexHealth {
            if ch.severity == .critical { return (L10n.t("Codex 异常", "Codex Alert", lang), .red) }
            if ch.severity == .warning { return (L10n.t("Codex 预警", "Codex Warn", lang), .orange) }
        }
        if pressure == 2 { return (L10n.t("内存偏高", "RAM High", lang), .orange) }
        if store.settings.showVpnPlan, let p = store.plan {
            if p.progress >= 0.95 { return (L10n.t("套餐告急", "Plan Critical", lang), .red) }
            if p.progress >= 0.90 { return (L10n.t("套餐预警", "Plan Warn", lang), .orange) }
        }
        let enabled = Set(store.enabledModelSlots.map(\.provider))
        let highest = store.quotas
            .filter { $0.provider != "codex" && enabled.contains($0.provider) && $0.isActive(now: now, maxAge: 6 * 3600) }
            .compactMap { card -> (title: String, pct: Double)? in
                guard let tight = card.tightest(now: now), tight.usedPercent >= 90 else { return nil }
                return (card.title, min(100, max(0, tight.usedPercent)))
            }
            .max { $0.pct < $1.pct }
        if let highest {
            return ("\(highest.title) \(Int(highest.pct.rounded()))%", highest.pct >= 95 ? .red : .orange)
        }
        return (L10n.t("正常", "OK", lang), .green)
    }

    private func card(for provider: String) -> QuotaCard? {
        store.quotas.first { $0.provider == provider }
    }

    private func stateAppearance(_ state: AgentLightState) -> (label: String, color: Color) {
        switch state {
        case .idle: return (L10n.stateLabel(.idle, lang: lang), .secondary)
        case .working: return (L10n.stateLabel(.working, lang: lang), .blue)
        case .waiting: return (L10n.stateLabel(.waiting, lang: lang), .orange)
        case .completed: return (L10n.stateLabel(.completed, lang: lang), .green)
        case .error: return (L10n.stateLabel(.error, lang: lang), .red)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text(L10n.t("FLOW", "FLOW", lang))
                .font(.headline)
            Text(statusLabel.text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(statusLabel.color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(statusLabel.color.opacity(0.14), in: Capsule())

            Spacer(minLength: 6)

            if store.settings.showVpnPlan {
                Group {
                    if let rate = store.oix.rate {
                        Text("↑ \(FixedFormat.rate(rate.upload))   ↓ \(FixedFormat.rate(rate.download))")
                            .monospacedDigit()
                    } else {
                        Text(store.oix.waitingForSample
                             ? L10n.t("流量采样中", "Sampling…", lang)
                             : (store.oix.isConnected
                                ? L10n.t("无法识别代理节点", "Proxy node unknown", lang)
                                : L10n.t("FlClash 未连接", "FlClash disconnected", lang)))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption2)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(0.45), in: Capsule())
                .help(store.oix.rateSource == .tunFallback
                      ? L10n.t("FlClash TUN 接口实时上下行估算", "Estimated from FlClash TUN interface counters", lang)
                      : L10n.t("代理实时上下行估算", "Estimated live proxy throughput", lang))
            }

            Button(L10n.t("刷新", "Refresh", lang)) { store.refreshNow() }
                .controlSize(.small)
            Button(L10n.t("检测出口", "Egress", lang)) { store.checkEgress() }
                .controlSize(.small)
                .disabled(store.agy.status == .checking || store.chatgpt.status == .checking)
        }
    }

    @ViewBuilder
    private var codexStrip: some View {
        if store.settings.enableCodexAlerts, let ch = store.codexHealth {
            if !ch.issues.isEmpty {
                CodexAlertBannerView(snapshot: ch, lang: lang)
            } else {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Text(L10n.t("Codex 正常", "Codex Healthy", lang))
                            .font(.caption.weight(.semibold))
                    }
                    .fixedSize()

                    ForEach(ch.accounts) { acct in
                        let winText: String = acct.windows.first.map { w in
                            let shortName = w.name.replacingOccurrences(of: "7 days", with: "7d")
                                .replacingOccurrences(of: "5 hours", with: "5h")
                            let capText = w.isCapped
                                ? L10n.t("上限 \(Int(w.effectiveCap.rounded()))%", "cap \(Int(w.effectiveCap.rounded()))%", lang)
                                : L10n.t("无上限", "no cap", lang)
                            return "\(shortName) \(Int(w.usedPercent.rounded()))% (\(capText))"
                        } ?? L10n.codexAccountStatus(acct.status, lang: lang)
                        HStack(spacing: 3) {
                            Text(acct.label)
                                .font(.caption2.weight(.semibold))
                            Text(acct.isEnabled ? L10n.t("开", "on", lang) : L10n.t("关", "off", lang))
                                .font(.caption2)
                                .foregroundStyle(acct.isEnabled ? .green : .secondary)
                            Text("· \(winText)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(acct.isEnabled ? .primary : .secondary)
                        }
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(ch.recent429.active
                         ? L10n.t("有未恢复 429", "Unrecovered 429", lang)
                         : L10n.t("近 15 分钟无未恢复 429", "No 429 in last 15m", lang))
                        .font(.caption2)
                        .foregroundStyle(ch.recent429.active ? .red : .secondary)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var modelActivityRow: some View {
        let now = Date()
        let slots = store.enabledModelSlots
        if !slots.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                ForEach(slots) { ch in
                    let amb = store.ambientStatus(for: ch.provider)
                    let appearance = stateAppearance(amb.state)
                    let qCard = card(for: ch.provider)
                    let pair = qCard?.primaryPair(now: now)
                    let isActive = amb.state != .idle
                    let detailLine: String = {
                        if !amb.threadTitle.isEmpty { return amb.threadTitle }
                        if !amb.model.isEmpty { return amb.model }
                        return isActive ? L10n.t("运行中", "Running", lang) : L10n.t("当前空闲", "Idle", lang)
                    }()
                let stateText = (amb.activeCount > 0 && (amb.state == .working || amb.state == .waiting))
                    ? "\(appearance.label) · \(amb.activeCount)"
                    : appearance.label

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        SplitRingGauge(
                            shortFraction: pair?.shortFraction,
                            longFraction: pair?.longFraction,
                            badge: ch.badge,
                            ambientState: amb.state,
                            size: 26,
                            lineWidth: 1.5,
                            tintByAmbient: true
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ch.title)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            HStack(spacing: 3) {
                                Circle()
                                    .fill(appearance.color.opacity(isActive ? 1.0 : 0.45))
                                    .frame(width: 5.5, height: 5.5)
                                Text(stateText)
                                    .font(.system(size: 10, weight: isActive ? .semibold : .regular))
                                    .foregroundStyle(isActive ? appearance.color : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if !amb.activeThreads.isEmpty {
                        Divider().opacity(0.45)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(amb.activeThreads.prefix(4)) { item in
                                let st = stateAppearance(item.state)
                                let jumpable = item.source != "seoul"
                                Button {
                                    if jumpable { store.activateApp(for: item) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Circle()
                                            .fill(st.color)
                                            .frame(width: 5, height: 5)
                                        if item.state == .waiting {
                                            Text(L10n.t("等确认", "Wait", lang))
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(.orange)
                                                .fixedSize()
                                        }
                                        Text(item.title)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(item.state == .waiting ? .orange : .primary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 2)
                                    .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .background(
                                        item.state == .waiting ? Color.orange.opacity(0.12) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(!jumpable)
                                .help(item.model.isEmpty ? item.title : "\(item.title) · \(item.model)")
                            }
                            if amb.activeThreads.count > 4 {
                                Text(L10n.t("另有 \(amb.activeThreads.count - 4) 个…", "+\(amb.activeThreads.count - 4) more…", lang))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text(detailLine)
                            .font(.caption2)
                            .foregroundStyle(isActive ? .primary : .tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(
                    (isActive ? appearance.color.opacity(0.10) : Color.secondary.opacity(0.08)),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isActive ? appearance.color.opacity(0.45) : Color.clear, lineWidth: 1)
                )
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func compactProgressBar(fraction: Double, label: String, value: String, footnote: String) -> some View {
        let f = min(1, max(0, fraction))
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(value)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(FloatView.level(f)).frame(width: max(f > 0 ? 5 : 0, g.size.width * f))
                }
            }
            .frame(height: 3.5)
            Text(footnote)
                .font(.system(size: 9.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var planCardView: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                PlanRingGauge(fraction: store.plan?.progress, badge: "V", size: 20, lineWidth: 1.3)
                Text(L10n.t("VPN 套餐", "VPN Plan", lang))
                    .font(.caption.weight(.semibold))
                Spacer(minLength: 4)
                if let p = store.plan {
                    Text(p.progress.formatted(.percent.precision(.fractionLength(1))))
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(FloatView.level(p.progress))
                } else {
                    Text(L10n.t("暂无数据", "No data", lang))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let p = store.plan {
                compactProgressBar(
                    fraction: p.progress,
                    label: L10n.t("累计已用", "Total used", lang),
                    value: "\(p.totalUsed) / \(p.totalTraffic)",
                    footnote: L10n.t("剩余 \(p.remaining) · 今日 \(p.todayUsed)", "\(p.remaining) left · \(p.todayUsed) today", lang)
                )
            } else {
                Text(L10n.t("请在 FlClash 查看套餐后再试。", "Open FlClash to refresh plan cache.", lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(L10n.t("套餐余量来自 FlClash 缓存，随客户端更新。", "Read from local FlClash cache.", lang))
    }

    private func compactQuotaCard(_ card: QuotaCard) -> some View {
        let stale = card.isStale(now: Date(), maxAge: 6 * 3600)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(store.displayTitle(for: card))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if let account = card.accountHint {
                    Text(account)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !card.plan.isEmpty {
                    Text(card.plan)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let r = card.readAt {
                    HStack(spacing: 0) {
                        if stale { Text(L10n.t("缓存 · ", "Cached · ", lang)) }
                        Text(r, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                    }
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(stale ? .orange : .secondary)
                    .lineLimit(1)
                    .fixedSize()
                }
            }
            if let reason = card.unavailableReason {
                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            } else {
                let now = Date()
                ForEach(card.windows.prefix(3)) { w in
                    let didReset = w.hasReset(readAt: card.readAt, now: now)
                    let used = min(100, max(0, w.effectiveUsedPercent(readAt: card.readAt, now: now)))
                    let remain = Int((100 - used).rounded())
                    let footnote = didReset
                        ? L10n.t("已重置（待刷新）", "Reset (awaiting refresh)", lang)
                        : L10n.t("剩 \(remain)%", "\(remain)% left", lang) + (w.resetsAt.map { " · " + L10n.reset($0, lang: lang) } ?? "")
                    compactProgressBar(
                        fraction: used / 100,
                        label: w.name,
                        value: L10n.t("已用 \(Int(used.rounded()))%", "\(Int(used.rounded()))% used", lang),
                        footnote: footnote
                    )
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(L10n.t("来自 Magpie、本机 Antigravity 与 Claude 记录；厂商只提供百分比。", "Read from Magpie, local Antigravity, and Claude records.", lang))
    }

    private var quotasGrid: some View {
        let cols = [GridItem(.flexible(), spacing: 8, alignment: .top),
                    GridItem(.flexible(), spacing: 8, alignment: .top)]
        let enabled = Set(store.enabledModelSlots.map(\.provider))
        let visibleQuotas = store.quotas.filter { enabled.contains($0.provider) }
        return Group {
            if store.settings.showVpnPlan || !visibleQuotas.isEmpty {
                LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                    if store.settings.showVpnPlan {
                        planCardView
                    }
                    ForEach(visibleQuotas) { card in
                        compactQuotaCard(card)
                    }
                }
            }
        }
    }

    private var modelsCompactBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.t("今日模型用量", "Today's Usage", lang))
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(L10n.t("\(store.models.reduce(0) { $0 + $1.requests }) 次/轮", "\(store.models.reduce(0) { $0 + $1.requests }) calls", lang))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let e = store.modelsError {
                Text(e).font(.caption2).foregroundStyle(.secondary)
            } else if store.models.isEmpty {
                Text(L10n.t("今天暂无记录", "No records today", lang)).font(.caption2).foregroundStyle(.secondary)
            } else {
                ForEach(store.models.prefix(6)) { m in
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(m.model)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if m.errors > 0 {
                            Text(L10n.t("失败\(m.errors)", "err \(m.errors)", lang))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.orange)
                        }
                        Spacer(minLength: 4)
                        if m.source == "t3" {
                            Text(L10n.t("\(m.requests)轮", "\(m.requests)t", lang))
                                .font(.caption2.monospacedDigit())
                            Text("T3")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 40, alignment: .trailing)
                        } else if m.source == "seoul" {
                            Text(L10n.t("\(m.requests)轮", "\(m.requests)t", lang))
                                .font(.caption2.monospacedDigit())
                            Text("Claude")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 40, alignment: .trailing)
                        } else {
                            Text(L10n.t("\(m.requests)次", "\(m.requests)×", lang))
                                .font(.caption2.monospacedDigit())
                            Text(Fmt.tokens(m.inputTokens + m.outputTokens))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 40, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help(L10n.t("来自 Magpie 网关、T3 本地与 Claude 今日记录（同模型自动去重）。", "Merged from Magpie, local T3, and Claude records.", lang))
    }

    private static let restrictedCountries: Set<String> = ["CN", "HK", "MO", "RU"]

    private func compactEgressRow(_ name: String, _ r: EgressResult) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.caption2)
            Spacer(minLength: 4)
            switch r.status {
            case .unchecked:
                Text(L10n.t("未检测", "Unchecked", lang)).font(.caption2).foregroundStyle(.secondary)
            case .notApplicable:
                Text(L10n.t("未启用代理", "No proxy", lang)).font(.caption2).foregroundStyle(.secondary)
            case .checking:
                ProgressView().controlSize(.mini)
            case .ok:
                let ok = !Self.restrictedCountries.contains(r.country.uppercased())
                Label(r.country, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(ok ? .green : .orange)
            case .failed:
                Label(L10n.t("失败", "Failed", lang), systemImage: "xmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }

    private var egressCompactBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.t("服务出口", "Service Egress", lang))
                .font(.caption.weight(.semibold))
            compactEgressRow("ChatGPT", store.chatgpt)
            compactEgressRow("Claude", store.claude)
            HStack(alignment: .center, spacing: 4) {
                Text("AGY").font(.caption2)
                Spacer(minLength: 4)
                if store.agy.status == .checking {
                    ProgressView().controlSize(.mini)
                } else {
                    let active = store.oix.agyExits.joined(separator: L10n.isChinese(lang) ? "、" : ", ")
                    if !active.isEmpty {
                        Label(active, systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(store.oix.agyFromSelectedMap
                                  ? L10n.t("来自 FlClash 当前选中节点", "From active FlClash profile selection", lang)
                                  : L10n.t("AGY 活跃连接出口节点", "Observed active AGY proxy node", lang))
                    } else if store.agy.status == .ok {
                        Label(store.agy.detail, systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if store.agy.status == .failed {
                        Label(L10n.t("探测失败", "Probe failed", lang), systemImage: "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    } else if store.agy.status == .notApplicable {
                        Text(L10n.t("未启用代理", "No proxy", lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if !store.settings.showVpnPlan && !store.oix.isConnected && store.agy.status == .unchecked {
                        Text(L10n.t("未检测", "Unchecked", lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.oix.isConnected
                             ? L10n.t("暂无活跃连接", "No active connections", lang)
                             : L10n.t("FlClash 未连接", "FlClash disconnected", lang))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            Text(store.localizedProxyText())
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Button(store.settings.showFloatingWindow
                   ? L10n.t("隐藏桌面浮窗", "Hide Float", lang)
                   : L10n.t("显示桌面浮窗", "Show Float", lang)) {
                store.setShowFloatingWindow(!store.settings.showFloatingWindow)
            }
            Button(L10n.t("提醒记录…", "History…", lang), action: openEvents)
            Button(L10n.t("设置…", "Settings…", lang), action: openSettings)
            Spacer(minLength: 4)
            Button(L10n.t("退出", "Quit", lang)) { NSApplication.shared.terminate(nil) }
                .tint(.red)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerBar
            codexStrip
            modelActivityRow
            quotasGrid
            MemoryPanel(store: store)
            HStack(alignment: .top, spacing: 8) {
                modelsCompactBox
                    .frame(maxWidth: .infinity)
                egressCompactBox
                    .frame(width: 230)
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            footerBar
        }
        .padding(14)
        .frame(width: Self.width)
    }
}

struct AlertPopupView: View {
    static let width: CGFloat = 340
    @ObservedObject var store: TrafficStore
    var openEvents: () -> Void = {}

    var body: some View {
        let lang = store.settings.language
        let alert = store.activeAlert ?? PopupAlert(dedupeKey: "", title: L10n.t("额度提醒", "Quota Alert", lang), detail: "", priority: .warning)
        let accent: Color = alert.restored ? .green : alert.severe ? .red : .orange
        let remain = max(0, store.pendingAlertCount - 1)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: alert.restored ? "checkmark.circle.fill" : alert.severe ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(accent)
                Text(alert.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(alert.at, style: .time)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(alert.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !alert.isTest {
                    Button(L10n.t("查看记录", "History", lang), action: openEvents)
                        .buttonStyle(.bordered)
                }
                Spacer()
                Button(remain > 0
                       ? L10n.t("下一条（余 \(remain)）", "Next (\(remain) left)", lang)
                       : L10n.t("知道了", "OK", lang)) { store.dismissAlert() }
                    .buttonStyle(.borderedProminent)
                    .tint(alert.isTest ? .accentColor : accent)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: Self.width)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(0.75), lineWidth: 1.5)
        )
    }
}

struct EventsView: View {
    @ObservedObject var store: TrafficStore
    var body: some View {
        let lang = store.settings.language
        List(store.recent) { row in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(row.title).font(.headline)
                    Spacer()
                    Text(Date(timeIntervalSince1970: row.at), format: .dateTime.month().day().hour().minute()).foregroundStyle(.secondary)
                }
                Text(row.detail).font(.callout).foregroundStyle(.secondary)
            }.padding(.vertical, 3)
        }
        .overlay { if store.recent.isEmpty { ContentUnavailableView(L10n.t("暂无提醒记录", "No Alert History", lang), systemImage: "bell.slash") } }
        .frame(minWidth: 460, minHeight: 360)
        .toolbar {
            Button(L10n.t("打开记录文件夹", "Open Data Folder", lang)) { NSWorkspace.shared.open(Paths.root) }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: TrafficStore
    @State private var draftRemoteHost = ""
    @State private var draftRemoteScript = ""

    private func trimmedHost(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func trimmedScript(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var remoteHostValid: Bool {
        let host = trimmedHost(draftRemoteHost)
        return host.isEmpty || RemoteClaudeConfigValidator.isValidSSHHost(host)
    }

    private var remoteScriptValid: Bool {
        let host = trimmedHost(draftRemoteHost)
        if host.isEmpty { return true }
        return RemoteClaudeConfigValidator.isValidScriptPath(trimmedScript(draftRemoteScript))
    }

    private var remoteHasChanges: Bool {
        trimmedHost(draftRemoteHost) != trimmedHost(store.settings.remoteClaudeHost)
            || trimmedScript(draftRemoteScript) != trimmedScript(store.settings.remoteClaudeScriptPath)
    }

    private func commitRemoteSettings() {
        guard remoteHostValid, remoteScriptValid else { return }
        let host = trimmedHost(draftRemoteHost)
        let script = trimmedScript(draftRemoteScript)
        var changed = false
        if store.settings.remoteClaudeHost != host {
            store.settings.remoteClaudeHost = host
            changed = true
        }
        if !script.isEmpty && store.settings.remoteClaudeScriptPath != script {
            store.settings.remoteClaudeScriptPath = script
            changed = true
        }
        if changed {
            store.saveSettings()
            store.loadQuotas()
            store.loadAgentAmbient()
        }
    }

    private func normalizeSlots() {
        let normalized = ModelSlotConfig.normalized(store.settings.modelSlots)
        if store.settings.modelSlots != normalized {
            store.settings.modelSlots = normalized
        }
    }

    var body: some View {
        let lang = store.settings.language
        Form {
            Section(L10n.t("外观与语言", "Appearance & Language", lang)) {
                Picker(L10n.t("界面语言", "Language", lang), selection: $store.settings.language) {
                    Text(L10n.t("跟随系统", "System Default", lang)).tag(AppLanguage.auto)
                    Text("中文").tag(AppLanguage.zh)
                    Text("English").tag(AppLanguage.en)
                }
                Toggle(L10n.t("显示桌面浮窗（默认关闭，常驻顶栏图标）", "Show desktop float (menu bar only by default)", lang),
                       isOn: $store.settings.showFloatingWindow)
                Toggle(L10n.t("桌面浮窗置顶", "Keep float on top", lang), isOn: $store.settings.alwaysOnTop)
                    .disabled(!store.settings.showFloatingWindow)
                Toggle(L10n.t("登录时自动启动", "Launch at login", lang), isOn: $store.settings.autoStart)
                Toggle(L10n.t("提醒时播放声音", "Play sound on alert", lang), isOn: $store.settings.sound)
                HStack {
                    Text(L10n.t("弹窗效果预览", "Preview alert popup", lang))
                    Spacer()
                    Button(L10n.t("弹出测试提醒", "Send Test Alert", lang)) { store.triggerTestAlert() }
                }
            }

            Section(L10n.t("顶栏与面板模型配置", "Model Rings", lang)) {
                ForEach($store.settings.modelSlots) { $slot in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $slot.enabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        TextField(L10n.t("字母", "Key", lang), text: $slot.badge)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 42)
                            .multilineTextAlignment(.center)
                            .onSubmit { normalizeSlots() }
                        TextField(L10n.t("显示名称", "Display name", lang), text: $slot.title)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: slot.title) { _, newValue in
                                slot.shortTitle = newValue
                            }
                            .onSubmit { normalizeSlots() }
                        Text(slot.provider)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .frame(width: 82, alignment: .trailing)
                    }
                }
                HStack {
                    Text(L10n.t("取消勾选可隐藏不需要的模型圆环；字母最多 2 位。", "Uncheck unused models; badge supports up to 2 chars.", lang))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("恢复默认", "Reset Defaults", lang)) {
                        store.settings.modelSlots = ModelSlotConfig.defaults
                        store.saveSettings()
                        store.refreshNow()
                    }
                    .controlSize(.small)
                }
            }

            Section(L10n.t("数据源配置", "Data Sources", lang)) {
                Toggle(L10n.t("启用 Codex 账号池与 429 告警（需 Magpie）", "Enable Codex Pool & 429 alerts (requires Magpie)", lang),
                       isOn: $store.settings.enableCodexAlerts)
                Toggle(L10n.t("显示 VPN / 代理套餐与实时网速（FlClash）", "Show VPN plan & live proxy rate (FlClash)", lang),
                       isOn: $store.settings.showVpnPlan)
                TextField(L10n.t("远端 Claude SSH 主机（留空读本机 ~/.claude）", "Remote Claude SSH host (blank = local ~/.claude)", lang),
                          text: $draftRemoteHost)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitRemoteSettings() }
                if !remoteHostValid {
                    Text(L10n.t("主机名仅允许字母、数字、._@-（自定义端口请在 ~/.ssh/config 配置）。",
                                "Host allows only letters, digits, and ._@- (set custom ports in ~/.ssh/config).", lang))
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                TextField(L10n.t("远端状态脚本路径", "Remote status script path", lang),
                          text: $draftRemoteScript)
                    .textFieldStyle(.roundedBorder)
                    .disabled(trimmedHost(draftRemoteHost).isEmpty)
                    .onSubmit { commitRemoteSettings() }
                if !remoteScriptValid {
                    Text(L10n.t("脚本路径格式不安全（仅允许字母、数字、._/~- 且不能含 ..）。",
                                "Invalid script path (only letters, digits, ._/~- allowed; no '..').", lang))
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                HStack {
                    Text(L10n.t("远端模板见仓库 scripts/remote-claude-status.example.py（权限 chmod 0500，不读取密钥或聊天正文）。",
                                "See scripts/remote-claude-status.example.py (chmod 0500; never reads credentials or message text).", lang))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.t("应用", "Apply", lang)) { commitRemoteSettings() }
                        .controlSize(.small)
                        .disabled(!remoteHostValid || !remoteScriptValid || !remoteHasChanges)
                }
            }

            Section(L10n.t("出口检测", "Service Egress", lang)) {
                Toggle(L10n.t("每 10 分钟自动检测（默认关闭）", "Check automatically every 10 min (off by default)", lang),
                       isOn: $store.settings.autoEgressCheck)
                Text(L10n.t("检测会向 chatgpt.com、claude.ai 以及（代理或 VPN 可用时）Antigravity API 主机发送少量 HTTPS 请求，只显示国家代码或节点名。",
                            "Sends lightweight HTTPS requests to chatgpt.com, claude.ai, and (when a proxy/VPN is active) the Antigravity API host; only country codes or node names are shown.", lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 650)
        .onAppear {
            draftRemoteHost = store.settings.remoteClaudeHost
            draftRemoteScript = store.settings.remoteClaudeScriptPath
        }
        .onDisappear {
            normalizeSlots()
            commitRemoteSettings()
        }
        .onChange(of: store.settings) { _, _ in
            store.saveSettings()
            FloatingController.shared.syncVisibility(store: store)
            FloatingController.shared.applyLevel(store.settings.alwaysOnTop)
        }
    }
}
