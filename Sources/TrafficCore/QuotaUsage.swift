import Foundation
import CryptoKit

/// One subscription quota window, expressed as a percentage. Providers expose no absolute totals,
/// so this never invents a "used / total" amount.
public struct QuotaWindow: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(name: String, usedPercent: Double, resetsAt: Date?) {
        self.name = name; self.usedPercent = usedPercent; self.resetsAt = resetsAt
    }

    /// True when the window's reset time has already passed since the snapshot was read.
    public func hasReset(readAt: Date?, now: Date) -> Bool {
        guard let resetsAt, resetsAt <= now else { return false }
        guard let readAt else { return true }
        return readAt < resetsAt
    }

    /// Returns 0 when the cached reading predates a reset deadline that has already passed.
    public func effectiveUsedPercent(readAt: Date?, now: Date) -> Double {
        hasReset(readAt: readAt, now: now) ? 0 : usedPercent
    }
}

public struct QuotaCard: Equatable, Sendable, Identifiable {
    public var id: String { accountID ?? provider }
    public var provider: String
    public var accountID: String?
    public var accountNumber: Int?
    public var accountHint: String?
    public var title: String
    public var plan: String
    public var readAt: Date?
    public var windows: [QuotaWindow]
    /// Present when nothing usable exists locally; never replaced by an estimate.
    public var unavailableReason: String?

    public init(provider: String, title: String, plan: String, readAt: Date?,
                windows: [QuotaWindow], unavailableReason: String?, accountID: String? = nil) {
        self.provider = provider; self.title = title; self.plan = plan; self.readAt = readAt
        self.windows = windows; self.unavailableReason = unavailableReason
        self.accountID = accountID
    }

    /// The window closest to exhaustion; nil when there is no data.
    public var tightest: QuotaWindow? { windows.max { $0.usedPercent < $1.usedPercent } }

    /// Copy of `windows` with any already-reset window zeroed out when `readAt < resetsAt <= now`.
    public func effectiveWindows(now: Date) -> [QuotaWindow] {
        windows.map { w in
            guard w.hasReset(readAt: readAt, now: now) else { return w }
            var copy = w
            copy.usedPercent = 0
            return copy
        }
    }

    /// The window closest to exhaustion as of `now`, ignoring stale pre-reset readings.
    public func tightest(now: Date) -> QuotaWindow? {
        effectiveWindows(now: now).max { $0.usedPercent < $1.usedPercent }
    }

    /// Groups windows by pool into paired (upper = 5h, lower = 1w/7d) progress pairs.
    public var pairs: [QuotaPair] {
        QuotaPair.group(windows)
    }

    /// The primary 5h/1w pair to display on the compact home view (prefers the pool with highest usage, or main pool on ties).
    public var primaryPair: QuotaPair? {
        Self.selectPrimaryPair(from: pairs)
    }

    /// Primary 5h/1w pair as of `now`, with expired pre-reset windows zeroed out.
    public func primaryPair(now: Date) -> QuotaPair? {
        Self.selectPrimaryPair(from: QuotaPair.group(effectiveWindows(now: now)))
    }

    private static func selectPrimaryPair(from all: [QuotaPair]) -> QuotaPair? {
        guard !all.isEmpty else { return nil }
        return all.max { a, b in
            if abs(a.maxUsedPercent - b.maxUsedPercent) > 0.001 {
                return a.maxUsedPercent < b.maxUsedPercent
            }
            if a.pool.isEmpty != b.pool.isEmpty {
                return !a.pool.isEmpty
            }
            return false
        }
    }

    /// Active = has windows and fresh data. Only these belong on the compact home view.
    public func isActive(now: Date, maxAge: TimeInterval) -> Bool {
        !windows.isEmpty && !isStale(now: now, maxAge: maxAge)
    }

    public func isStale(now: Date, maxAge: TimeInterval) -> Bool {
        guard let readAt else { return true }
        return now.timeIntervalSince(readAt) > maxAge
    }
}

public enum QuotaParser {
    /// Fixed display order of active channels; unused legacy `antigravity` is excluded to avoid duplicate pool rows with `agy-cli`.
    public static let providers: [(key: String, title: String)] = [
        ("factory", "Factory"), ("codex", "Codex"),
        ("agy-cli", "Antigravity CLI"), ("claude", "Claude Code"),
    ]

    static func date(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        let a = ISO8601DateFormatter()
        a.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let b = ISO8601DateFormatter()
        return a.date(from: s) ?? b.date(from: s)
    }

    static func providerKey(_ account: String) -> String {
        let raw = String(account.split(whereSeparator: { $0 == "/" || $0 == "|" }).first ?? "")
        return raw == "claude-code" ? "claude" : raw
    }

    public static func factoryAccountID(for account: String) -> String {
        let normalized = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
        return "factory:\(digest)"
    }

    /// Parses Magpie's `/v1/magpie/quotas` JSON and returns active Factory account IDs.
    /// Excludes accounts whose response reports no quota limits (e.g. deactivated/free accounts).
    public static func liveActiveFactoryAccountIDs(fromGatewayQuotas data: Data) -> Set<String>? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              !entries.isEmpty else { return nil }
        var ids: Set<String> = []
        for entry in entries {
            guard let provider = (entry["provider"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
                  provider == "factory" else { continue }
            guard let rawUser = entry["user"] as? String else { return nil }
            let user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !user.isEmpty else { return nil }
            let windows = entry["windows"] as? [[String: Any]] ?? []
            let errorText = (entry["error"] as? String) ?? ""
            if windows.isEmpty && errorText.localizedCaseInsensitiveContains("no limits") {
                continue
            }
            ids.insert(factoryAccountID(for: user))
        }
        return ids
    }

    /// Filters out deactivated/removed Factory accounts and re-numbers remaining Factory cards.
    public static func filterAndNormalizeFactoryCards(
        _ cards: [QuotaCard],
        liveFactoryAccountIDs: Set<String>?,
        now: Date,
        staleThreshold: TimeInterval = 24 * 3600
    ) -> [QuotaCard] {
        let factoryCards = cards.filter { $0.provider == "factory" }
        guard !factoryCards.isEmpty else { return cards }

        let firstFactoryIndex = cards.firstIndex { $0.provider == "factory" } ?? 0
        let insertIndex = cards[..<firstFactoryIndex].filter { $0.provider != "factory" }.count
        var others = cards.filter { $0.provider != "factory" }

        var remaining: [QuotaCard]
        if let liveIDs = liveFactoryAccountIDs {
            remaining = factoryCards.filter { card in
                guard let id = card.accountID else { return false }
                return liveIDs.contains(id)
            }
        } else {
            let hasFreshFactory = factoryCards.contains { $0.isActive(now: now, maxAge: 6 * 3600) }
            if hasFreshFactory {
                remaining = factoryCards.filter { card in
                    guard let readAt = card.readAt else { return true }
                    return now.timeIntervalSince(readAt) <= staleThreshold
                }
            } else {
                remaining = factoryCards
            }
        }

        if remaining.count == 1 {
            remaining[0].accountNumber = nil
            remaining[0].title = "Factory"
        } else if remaining.count > 1 {
            for index in remaining.indices {
                remaining[index].accountNumber = index + 1
                remaining[index].title = "Factory \(index + 1)"
            }
        }

        others.insert(contentsOf: remaining, at: min(insertIndex, others.count))
        return others
    }

    private static func storageKey(_ provider: String, _ rawKey: String) -> String {
        guard provider == "factory", let separator = rawKey.firstIndex(where: { $0 == "/" || $0 == "|" }) else {
            return provider
        }
        let name = rawKey[rawKey.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return name.isEmpty ? provider : "\(provider)/\(name)"
    }

    /// Parse Magpie quotas.json (used percentage) and quota-history.json (remaining percentage).
    /// Factory records merge by account. Cards expose only a masked hint and an opaque identifier.
    public static func cards(quotas: Data?, history: Data?, language: CoreLanguage = .zh) -> [QuotaCard] {
        let allowed = Set(providers.map(\.key))
        var found: [String: QuotaCard] = [:]

        if let quotas, let root = try? JSONSerialization.jsonObject(with: quotas) as? [String: Any] {
            for (account, value) in root {
                let provider = providerKey(account)
                let key = storageKey(provider, account)
                guard allowed.contains(provider),
                      let entry = value as? [String: Any], let q = entry["quota"] as? [String: Any],
                      let rawWindows = q["windows"] as? [[String: Any]] else { continue }
                // Antigravity repeats one pool percentage per model; keep only pool summary windows.
                let pooled = rawWindows.contains { ($0["pool"] as? String)?.isEmpty == false }
                var windows: [QuotaWindow] = []
                for w in rawWindows {
                    guard let name = w["name"] as? String, let used = (w["used"] as? NSNumber)?.doubleValue else { continue }
                    if pooled {
                        guard (w["family"] as? String ?? "").isEmpty, let pool = w["pool"] as? String, !pool.isEmpty else { continue }
                        windows.append(QuotaWindow(name: "\(pool) · \(name)", usedPercent: used, resetsAt: date(w["resetsAt"])))
                    } else {
                        windows.append(QuotaWindow(name: name, usedPercent: used, resetsAt: date(w["resetsAt"])))
                    }
                }
                guard !windows.isEmpty else { continue }
                let readAt = date(q["readAt"]) ?? date(entry["at"])
                if let prev = found[key]?.readAt, let readAt, readAt <= prev { continue }
                found[key] = QuotaCard(provider: provider, title: provider, plan: q["plan"] as? String ?? "",
                                       readAt: readAt, windows: windows, unavailableReason: nil)
            }
        }

        // History fills missing cards or supersedes stale snapshots for the same card
        // when Magpie continues writing live plugin polls only to quota-history.json.
        if let history, let root = try? JSONSerialization.jsonObject(with: history) as? [String: Any] {
            for (account, value) in root {
                let provider = providerKey(account)
                let key = storageKey(provider, account)
                guard allowed.contains(provider), let windowsByName = value as? [String: Any] else { continue }
                var windows: [QuotaWindow] = []
                var latest: Date?
                for (name, series) in windowsByName {
                    guard let points = series as? [[String: Any]], let last = points.last,
                          let left = (last["left"] as? NSNumber)?.doubleValue else { continue }
                    let at = date(last["at"])
                    if let at, latest.map({ at > $0 }) ?? true { latest = at }
                    windows.append(QuotaWindow(name: name, usedPercent: max(0, min(100, 100 - left)),
                                               resetsAt: date(last["resetsAt"])))
                }
                guard !windows.isEmpty else { continue }
                if let existing = found[key] {
                    guard let latest, existing.readAt.map({ latest > $0 }) ?? true else { continue }
                    let rank = Dictionary(uniqueKeysWithValues: existing.windows.enumerated().map { ($1.name, $0) })
                    let ordered = windows.sorted { a, b in
                        switch (rank[a.name], rank[b.name]) {
                        case let (ra?, rb?): return ra < rb
                        case (_?, nil): return true
                        case (nil, _?): return false
                        case (nil, nil): return a.name < b.name
                        }
                    }
                    found[key] = QuotaCard(provider: provider, title: provider, plan: existing.plan, readAt: latest,
                                           windows: ordered, unavailableReason: nil)
                } else {
                    found[key] = QuotaCard(provider: provider, title: provider, plan: "", readAt: latest,
                                           windows: windows.sorted { $0.name < $1.name }, unavailableReason: nil)
                }
            }
        }

        return providers.flatMap { p -> [QuotaCard] in
            if p.key == "factory" {
                let prefix = p.key + "/"
                let keys = found.keys.filter { $0.hasPrefix(prefix) }.sorted()
                if !keys.isEmpty {
                    return keys.enumerated().compactMap { index, key in
                        guard var card = found[key] else { return nil }
                        let account = key.dropFirst(prefix.count)
                        let localPart = account.prefix { $0 != "@" }
                        card.accountID = factoryAccountID(for: String(account))
                        card.accountNumber = keys.count > 1 ? index + 1 : nil
                        card.accountHint = String(localPart.prefix(2)) + "…"
                        card.title = card.accountNumber.map { "\(p.title) \($0)" } ?? p.title
                        return card
                    }
                }
            }
            if var card = found[p.key] {
                card.title = p.title
                return [card]
            }
            return [QuotaCard(provider: p.key, title: p.title, plan: "", readAt: nil, windows: [],
                              unavailableReason: language == .en ? "No local quota data" : "本机暂无额度数据")]
        }
    }
}

public struct QuotaPair: Equatable, Sendable, Identifiable {
    public var id: String { pool.isEmpty ? "default" : pool }
    public var pool: String
    /// Upper half: 5-hour window ("5h")
    public var shortWindow: QuotaWindow?
    /// Lower half: 1-week / long-period window ("1w")
    public var longWindow: QuotaWindow?
    /// Additional windows outside the 5h/1w pair (e.g. 30 days when 7 days is already paired)
    public var extraWindows: [QuotaWindow]

    public init(pool: String, shortWindow: QuotaWindow?, longWindow: QuotaWindow?, extraWindows: [QuotaWindow] = []) {
        self.pool = pool
        self.shortWindow = shortWindow
        self.longWindow = longWindow
        self.extraWindows = extraWindows
    }

    public var shortFraction: Double? {
        shortWindow.map { min(1, max(0, $0.usedPercent / 100)) }
    }

    public var longFraction: Double? {
        longWindow.map { min(1, max(0, $0.usedPercent / 100)) }
    }

    public var maxUsedPercent: Double {
        [shortWindow?.usedPercent, longWindow?.usedPercent]
            .compactMap { $0 }
            .max() ?? (extraWindows.map(\.usedPercent).max() ?? 0)
    }

    public static func group(_ windows: [QuotaWindow]) -> [QuotaPair] {
        guard !windows.isEmpty else { return [] }
        var poolOrder: [String] = []
        var byPool: [String: [QuotaWindow]] = [:]
        for w in windows {
            let parts = w.name.components(separatedBy: " · ")
            let pool = parts.count > 1 ? parts.dropLast().joined(separator: " · ") : ""
            if byPool[pool] == nil {
                poolOrder.append(pool)
                byPool[pool] = []
            }
            byPool[pool]?.append(w)
        }
        // Keep main pool ("") first when present.
        if let emptyIdx = poolOrder.firstIndex(of: ""), emptyIdx > 0 {
            poolOrder.remove(at: emptyIdx)
            poolOrder.insert("", at: 0)
        }
        return poolOrder.compactMap { pool in
            guard let list = byPool[pool], !list.isEmpty else { return nil }
            var shortW: QuotaWindow?
            var longW: QuotaWindow?
            var extras: [QuotaWindow] = []
            for w in list {
                let suffix = (w.name.components(separatedBy: " · ").last ?? w.name).lowercased()
                if shortW == nil && (suffix.contains("5 hour") || suffix == "5h" || suffix.hasPrefix("5h")) {
                    shortW = w
                } else if longW == nil && (suffix.contains("7 day") || suffix.contains("1 week") || suffix == "1w" || suffix == "7d") {
                    longW = w
                } else {
                    extras.append(w)
                }
            }
            if longW == nil, !extras.isEmpty {
                longW = extras.removeFirst()
            }
            return QuotaPair(pool: pool, shortWindow: shortW, longWindow: longW, extraWindows: extras)
        }
    }
}

public struct MiniItem: Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var percentText: String
    public var fraction: Double?
    public var detail: String
    public var shortFraction: Double?
    public var longFraction: Double?
    public var dualPercentText: String?

    public init(id: String, label: String, percentText: String, fraction: Double?, detail: String,
                shortFraction: Double? = nil, longFraction: Double? = nil, dualPercentText: String? = nil) {
        self.id = id
        self.label = label
        self.percentText = percentText
        self.fraction = fraction
        self.detail = detail
        self.shortFraction = shortFraction
        self.longFraction = longFraction
        self.dualPercentText = dualPercentText
    }
}

public enum MiniSummary {
    public static func shortLabel(provider: String, fallback: String) -> String {
        switch provider {
        case "antigravity": return "AGY"
        case "agy-cli": return "AGY CLI"
        case "claude", "claude-code", "seoul-claude": return "Claude"
        default: return fallback
        }
    }

    /// Builds the compact percentage-only summary items (airport plan + active subscription quotas).
    public static func items(plan: PlanUsage?, quotas: [QuotaCard],
                             now: Date = Date(), maxAge: TimeInterval = 6 * 3600,
                             language: CoreLanguage = .zh) -> [MiniItem] {
        let isEn = language == .en
        var out: [MiniItem] = []
        if let p = plan {
            let f = min(1, max(0, p.progress))
            let pct = Int((f * 100).rounded())
            out.append(MiniItem(
                id: "plan",
                label: isEn ? "Plan" : "套餐",
                percentText: "\(pct)%",
                fraction: f,
                detail: isEn
                    ? "VPN plan: \(p.totalUsed) / \(p.totalTraffic) (\(p.remaining) left)"
                    : "机场套餐：已用 \(p.totalUsed) / \(p.totalTraffic)（剩余 \(p.remaining)）"
            ))
        } else {
            out.append(MiniItem(
                id: "plan",
                label: isEn ? "Plan" : "套餐",
                percentText: "—",
                fraction: nil,
                detail: isEn ? "VPN plan: no data" : "机场套餐：未读取到数据"
            ))
        }

        for card in quotas where card.isActive(now: now, maxAge: maxAge) {
            guard let w = card.tightest else { continue }
            let used = min(100, max(0, w.usedPercent))
            let pct = Int(used.rounded())
            let remain = Int(max(0, 100 - used).rounded())
            let pair = card.primaryPair
            let sPct = pair?.shortWindow.map { Int(min(100, max(0, $0.usedPercent)).rounded()) }
            let lPct = pair?.longWindow.map { Int(min(100, max(0, $0.usedPercent)).rounded()) }
            let dualText: String? = {
                switch (sPct, lPct) {
                case let (s?, l?): return "\(s)/\(l)%"
                default: return nil
                }
            }()
            let detailText: String = {
                if let s = sPct, let l = lPct {
                    let poolTag = (pair?.pool.isEmpty == false) ? " · \(pair!.pool)" : ""
                    return isEn
                        ? "\(card.title)\(poolTag) · top 5h \(s)% / bottom 1w \(l)%"
                        : "\(card.title)\(poolTag) · 上半5h 已用 \(s)% / 下半1w 已用 \(l)%"
                }
                return isEn
                    ? "\(card.title) · \(w.name): \(pct)% used (\(remain)% left)"
                    : "\(card.title) · \(w.name)：已用 \(pct)%（剩余 \(remain)%）"
            }()
            out.append(MiniItem(
                id: card.id,
                label: shortLabel(provider: card.provider, fallback: card.title),
                percentText: "\(pct)%",
                fraction: used / 100,
                detail: detailText,
                shortFraction: pair?.shortFraction,
                longFraction: pair?.longFraction,
                dualPercentText: dualText
            ))
        }
        return out
    }
}
