import Foundation

public struct ModelUsage: Equatable, Sendable, Identifiable {
    public var id: String { "\(source)|\(model)" }
    public var model: String
    public var requests: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var upBytes: UInt64
    public var downBytes: UInt64
    public var errors: Int
    /// `"magpie"` (gateway request + token counts), `"t3"` (local turn counts), or `"seoul"` (remote Seoul Claude turn counts).
    public var source: String

    public init(
        model: String,
        requests: Int,
        inputTokens: Int,
        outputTokens: Int,
        upBytes: UInt64,
        downBytes: UInt64,
        errors: Int,
        source: String = "magpie"
    ) {
        self.model = model
        self.requests = requests
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.upBytes = upBytes
        self.downBytes = downBytes
        self.errors = errors
        self.source = source
    }
}

public enum ModelUsageAggregator {
    /// Aggregate Magpie usage.jsonl lines for one local calendar day. Malformed lines are skipped, never guessed.
    public static func today(lines: [String], now: Date, calendar: Calendar = .current) -> [ModelUsage] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        var table: [String: ModelUsage] = [:]
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let t = o["t"] as? String,
                  let date = formatter.date(from: t) ?? plain.date(from: t),
                  calendar.isDate(date, inSameDayAs: now),
                  let model = o["model"] as? String, !model.isEmpty else { continue }
            var u = table[model] ?? ModelUsage(model: model, requests: 0, inputTokens: 0, outputTokens: 0,
                                               upBytes: 0, downBytes: 0, errors: 0, source: "magpie")
            u.requests += 1
            u.inputTokens += (o["in"] as? Int) ?? 0
            u.outputTokens += (o["out"] as? Int) ?? 0
            u.upBytes += UInt64(max(0, (o["up_bytes"] as? Int) ?? 0))
            u.downBytes += UInt64(max(0, (o["down_bytes"] as? Int) ?? 0))
            if let s = o["status"] as? Int, s >= 400 || s == 0 { u.errors += 1 }
            table[model] = u
        }
        return table.values.sorted {
            ($0.upBytes + $0.downBytes, $0.requests) > ($1.upBytes + $1.downBytes, $1.requests)
        }
    }

    /// Merges Magpie gateway stats with T3 local run counts and Seoul Claude turns, avoiding duplicate rows.
    public static func merge(magpie: [ModelUsage], t3Runs: [ModelUsage], seoul: [ModelUsage] = []) -> [ModelUsage] {
        var existing = Set(magpie.map { $0.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var combined = magpie
        for run in t3Runs {
            let key = run.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, !existing.contains(key) else { continue }
            existing.insert(key)
            var copy = run
            copy.source = "t3"
            combined.append(copy)
        }
        for item in seoul {
            guard item.requests > 0 else { continue }
            let key = item.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, !existing.contains(key) else { continue }
            existing.insert(key)
            var copy = item
            copy.source = "seoul"
            combined.append(copy)
        }
        return combined.sorted { lhs, rhs in
            if lhs.requests != rhs.requests { return lhs.requests > rhs.requests }
            let lBytes = lhs.upBytes + lhs.downBytes
            let rBytes = rhs.upBytes + rhs.downBytes
            if lBytes != rBytes { return lBytes > rBytes }
            return lhs.model < rhs.model
        }
    }
}
