import Foundation

public struct QuotaAlert: Equatable, Sendable {
    public var key: String
    public var provider: String
    public var title: String
    public var detail: String
    public var tier: Int
    public var severe: Bool { tier >= 95 }
}

public struct QuotaItemRecord: Codable, Equatable, Sendable {
    public var tier: Int
    public var resetsAt: Double?
    public var cycle: String

    public init(tier: Int, resetsAt: Double? = nil, cycle: String = "") {
        self.tier = tier
        self.resetsAt = resetsAt
        self.cycle = cycle
    }
}

public struct QuotaAlertState: Codable, Equatable, Sendable {
    public var items: [String: QuotaItemRecord] = [:]
    public init(items: [String: QuotaItemRecord] = [:]) {
        self.items = items
    }
}

/// Emits one-shot alerts only when airport plan or active subscription quotas cross 90% or 95%.
/// Each source/window establishes its own baseline on first valid observation, uses <85% hysteresis,
/// and re-arms if a previous reset deadline has passed or the plan cycle changed.
public enum QuotaAlertTracker {
    public static func tier(for percent: Double) -> Int {
        if percent >= 95 { return 95 }
        if percent >= 90 { return 90 }
        return 0
    }

    /// Resets `tier` to 0 while keeping `resetsAt` and `cycle` intact so the next `evaluate()`
    /// immediately re-fires active alerts instead of treating them as a brand-new silent baseline.
    public static func rearmKeys(_ keys: Set<String>, in state: QuotaAlertState) -> QuotaAlertState {
        var next = state
        for key in keys {
            if var record = next.items[key] {
                record.tier = 0
                next.items[key] = record
            }
        }
        return next
    }

    public static func evaluate(state old: QuotaAlertState, plan: PlanUsage?, quotas: [QuotaCard],
                                now: Date, maxAge: TimeInterval = 6 * 3600,
                                language: CoreLanguage = .zh,
                                resetFormatter: (Date) -> String) -> (state: QuotaAlertState, alerts: [QuotaAlert]) {
        struct Candidate {
            var key: String
            var percent: Double
            var resetsAt: Double?
            var cycle: String
            var makeAlert: (Int) -> QuotaAlert
        }

        var candidates: [Candidate] = []
        if let p = plan {
            let pct = min(100, max(0, p.progress * 100))
            let key = "plan"
            let cycle = "\(p.totalTraffic)|\(p.expire)"
            candidates.append(Candidate(key: key, percent: pct, resetsAt: nil, cycle: cycle) { t in
                let pctInt = Int(pct.rounded())
                let title = language == .en
                    ? (t >= 95 ? "VPN plan nearly exhausted (\(pctInt)%)" : "VPN plan at \(pctInt)%")
                    : (t >= 95 ? "机场套餐即将用尽（\(pctInt)%）" : "机场套餐已用 \(pctInt)%")
                let detail = language == .en
                    ? "Used \(p.totalUsed) / \(p.totalTraffic) · \(p.remaining) left"
                    : "已用 \(p.totalUsed) / \(p.totalTraffic) · 剩余 \(p.remaining)"
                return QuotaAlert(
                    key: key,
                    provider: "plan",
                    title: title,
                    detail: detail,
                    tier: t
                )
            })
        }

        for card in quotas where card.isActive(now: now, maxAge: maxAge) {
            for w in card.windows {
                let pct = min(100, max(0, w.effectiveUsedPercent(readAt: card.readAt, now: now)))
                let key = "quota|\(card.id)|\(w.name)"
                let resetText = w.resetsAt.map { " · " + resetFormatter($0) } ?? ""
                candidates.append(Candidate(key: key, percent: pct, resetsAt: w.resetsAt?.timeIntervalSince1970, cycle: "") { t in
                    let pctInt = Int(pct.rounded())
                    let remain = Int(max(0, 100 - pct).rounded())
                    let title = language == .en
                        ? (t >= 95 ? "\(card.title) quota nearly exhausted (\(pctInt)%)" : "\(card.title) quota at \(pctInt)%")
                        : (t >= 95 ? "\(card.title) 额度即将用尽（\(pctInt)%）" : "\(card.title) 额度已用 \(pctInt)%")
                    let detail = language == .en
                        ? "\(w.name) \(remain)% left\(resetText)"
                        : "\(w.name) 剩余 \(remain)%\(resetText)"
                    return QuotaAlert(
                        key: key,
                        provider: card.provider,
                        title: title,
                        detail: detail,
                        tier: t
                    )
                })
            }
        }

        var next = old
        var alerts: [QuotaAlert] = []
        let nowEpoch = now.timeIntervalSince1970

        for c in candidates {
            let current = tier(for: c.percent)
            guard var prev = next.items[c.key] else {
                // First valid observation for this specific source/window: establish baseline without popping.
                next.items[c.key] = QuotaItemRecord(tier: current, resetsAt: c.resetsAt, cycle: c.cycle)
                continue
            }

            // Detect new billing/quota cycle even if <85% was missed while sleeping/offline.
            let cycleChanged = !c.cycle.isEmpty && !prev.cycle.isEmpty && c.cycle != prev.cycle
            let resetPassed = prev.resetsAt.map { nowEpoch >= $0 && c.resetsAt != $0 } ?? false
            if cycleChanged || resetPassed {
                prev.tier = 0
            }

            if c.percent < 85 {
                next.items[c.key] = QuotaItemRecord(tier: 0, resetsAt: c.resetsAt, cycle: c.cycle)
                continue
            }

            if current > prev.tier {
                next.items[c.key] = QuotaItemRecord(tier: current, resetsAt: c.resetsAt, cycle: c.cycle)
                alerts.append(c.makeAlert(current))
            } else if prev.resetsAt != c.resetsAt || prev.cycle != c.cycle {
                next.items[c.key] = QuotaItemRecord(tier: prev.tier, resetsAt: c.resetsAt, cycle: c.cycle)
            }
        }
        return (next, alerts)
    }
}
