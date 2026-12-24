import Foundation
import TrafficCore

enum AppLanguage: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case auto
    case zh
    case en

    var id: String { rawValue }
}

enum L10n {
    static func isChinese(_ lang: AppLanguage) -> Bool {
        switch lang {
        case .zh: return true
        case .en: return false
        case .auto:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    static func t(_ zh: String, _ en: String, _ lang: AppLanguage) -> String {
        isChinese(lang) ? zh : en
    }

    static func reset(_ date: Date, lang: AppLanguage) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return isChinese(lang) ? "\(f.string(from: date)) 重置" : "Resets \(f.string(from: date))"
    }

    static func stateLabel(_ state: AgentLightState, lang: AppLanguage) -> String {
        switch state {
        case .idle: return t("空闲", "Idle", lang)
        case .working: return t("工作中", "Working", lang)
        case .waiting: return t("等确认", "Waiting", lang)
        case .completed: return t("刚完成", "Done", lang)
        case .error: return t("出错", "Error", lang)
        }
    }

    static func codexAccountStatus(_ status: CodexAccountState, lang: AppLanguage) -> String {
        switch status {
        case .healthy: return t("正常", "Healthy", lang)
        case .nearCap: return t("接近上限", "Near cap", lang)
        case .blockedCapped: return t("已达上限", "At cap", lang)
        case .blockedUnreadable: return t("额度过期", "Stale", lang)
        case .unreadableAllowed: return t("未读到额度", "Unreadable", lang)
        case .warmingUp: return t("刚唤醒，等待刷新", "Warming up", lang)
        case .disabled: return t("已关闭", "Off", lang)
        }
    }

    static func codexHeadline(_ snapshot: CodexHealthSnapshot, lang: AppLanguage) -> String {
        if snapshot.poolBlocked { return t("Codex 账号池已卡死", "Codex Pool Blocked", lang) }
        if snapshot.recent429.active { return t("Codex 出现 429 拦截", "Codex 429 Active", lang) }
        if snapshot.severity == .warning { return t("Codex 额度接近上限", "Codex Near Cap", lang) }
        return t("Codex 账号池正常", "Codex Pool Healthy", lang)
    }

    static func codexMenuBarBadge(_ snapshot: CodexHealthSnapshot, lang: AppLanguage) -> String? {
        if snapshot.poolBlocked { return t("Codex 卡死", "Codex Down", lang) }
        if snapshot.recent429.active { return "Codex 429" }
        if snapshot.severity == .warning {
            let maxNear = snapshot.accounts
                .filter(\.isEnabled)
                .flatMap(\.windows)
                .filter(\.isNearCap)
                .map(\.usedPercent)
                .max()
            if let maxNear {
                return "Codex \(Int(maxNear.rounded()))%"
            }
            return t("Codex 预警", "Codex Warn", lang)
        }
        return nil
    }
}
