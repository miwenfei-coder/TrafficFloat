import Foundation

/// Subscription usage as cached by FlClash. This is a cache: its age is unknown and it is not real time.
public struct PlanUsage: Equatable, Sendable {
    public var plan: String
    public var todayUsed: String
    public var totalUsed: String
    public var totalTraffic: String
    public var remaining: String
    public var progress: Double
    public var expire: String

    /// Reads only the fields needed for display from the cached JSON; never touches tokens or balances.
    public static func parse(_ json: String) -> PlanUsage? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func s(_ k: String) -> String? { (obj[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let total = s("totalUsed"), let cap = s("totalTraffic") else { return nil }
        let progress = (obj["usageProgress"] as? Double) ?? 0
        return PlanUsage(plan: s("planCode") ?? "", todayUsed: s("todayUsed") ?? "—", totalUsed: total,
                         totalTraffic: cap, remaining: s("remaining") ?? "—",
                         progress: min(1, max(0, progress)), expire: s("expireTime") ?? "")
    }
}
