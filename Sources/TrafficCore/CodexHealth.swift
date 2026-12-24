import CryptoKit
import Foundation

public enum CodexSeverity: Int, Comparable, Codable, Sendable {
    case healthy = 0
    case warning = 1
    case critical = 2

    public static func < (lhs: CodexSeverity, rhs: CodexSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum CodexAlertKind: String, Codable, Sendable {
    case poolBlocked = "pool_blocked"
    case active429 = "active_429"
    case nearCap = "near_cap"
}

public struct CodexCapConfig: Equatable, Sendable {
    public var accountCaps: [String: Double]
    public var accountWindowCaps: [String: [String: Double]]
    public var capCareful: Bool

    public init(
        accountCaps: [String: Double] = [:],
        accountWindowCaps: [String: [String: Double]] = [:],
        capCareful: Bool = true
    ) {
        self.accountCaps = accountCaps
        self.accountWindowCaps = accountWindowCaps
        self.capCareful = capCareful
    }

    private static func normalizedKey(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func finiteDouble(_ value: Any?) -> Double? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return nil
        }
        let d = num.doubleValue
        return d.isFinite ? d : nil
    }

    /// Reads only Codex cap settings (`accountCaps`, `accountWindowCaps`, `capCareful`).
    /// Credentials, tokens and API keys are never read or retained.
    public static func parse(providersJSON: Data) -> CodexCapConfig {
        guard let root = try? JSONSerialization.jsonObject(with: providersJSON) as? [String: Any],
              let providers = root["providers"] as? [[String: Any]] else {
            return CodexCapConfig()
        }
        for item in providers {
            guard (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex" else {
                continue
            }
            var acctCaps: [String: Double] = [:]
            if let rawCaps = item["accountCaps"] as? [String: Any] {
                for (k, v) in rawCaps {
                    if let d = finiteDouble(v) {
                        acctCaps[normalizedKey(k)] = d
                    }
                }
            }
            var winCaps: [String: [String: Double]] = [:]
            if let rawWinCaps = item["accountWindowCaps"] as? [String: Any] {
                for (k, v) in rawWinCaps {
                    guard let map = v as? [String: Any] else { continue }
                    var parsed: [String: Double] = [:]
                    for (wk, wv) in map {
                        let wKey = wk.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !wKey.isEmpty, let d = finiteDouble(wv) {
                            parsed[wKey] = d
                        }
                    }
                    if !parsed.isEmpty {
                        winCaps[normalizedKey(k)] = parsed
                    }
                }
            }
            let careful = (item["capCareful"] as? Bool) ?? true
            return CodexCapConfig(accountCaps: acctCaps, accountWindowCaps: winCaps, capCareful: careful)
        }
        return CodexCapConfig()
    }

    public func effectiveCap(for user: String, window: String) -> Double {
        let key = Self.normalizedKey(user)
        if let perWindow = accountWindowCaps[key], let cap = perWindow[window] {
            return cap
        }
        if let cap = accountCaps[key] {
            return cap
        }
        return 100.0
    }
}

public struct CodexPoolStatus: Equatable, Sendable {
    public var onAccounts: [String]
    public var offAccounts: [String]
    public var readError: String?

    public init(onAccounts: [String] = [], offAccounts: [String] = [], readError: String? = nil) {
        self.onAccounts = onAccounts
        self.offAccounts = offAccounts
        self.readError = readError
    }

    private static let lineRegex = try? NSRegularExpression(
        pattern: #"^\s*\d+\.\s+(on|off)\s+(\S+)"#,
        options: [.anchorsMatchLines]
    )

    public static func parse(cliOutput: String) -> CodexPoolStatus {
        guard let regex = lineRegex else {
            return CodexPoolStatus(readError: "Failed to initialize Codex pool parser")
        }
        let ns = cliOutput as NSString
        let matches = regex.matches(in: cliOutput, range: NSRange(location: 0, length: ns.length))
        var onAccounts: [String] = []
        var offAccounts: [String] = []
        for match in matches {
            guard match.numberOfRanges >= 3 else { continue }
            let state = ns.substring(with: match.range(at: 1)).lowercased()
            let account = ns.substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !account.isEmpty else { continue }
            if state == "on" {
                if !onAccounts.contains(account) { onAccounts.append(account) }
            } else {
                if !offAccounts.contains(account) { offAccounts.append(account) }
            }
        }
        return CodexPoolStatus(onAccounts: onAccounts, offAccounts: offAccounts, readError: nil)
    }
}

public struct CodexAccountQuota: Equatable, Sendable {
    public var user: String
    public var plan: String
    public var readAt: Date?
    public var ageSeconds: TimeInterval
    public var windows: [QuotaWindow]

    public init(
        user: String,
        plan: String = "",
        readAt: Date?,
        ageSeconds: TimeInterval,
        windows: [QuotaWindow]
    ) {
        self.user = user
        self.plan = plan
        self.readAt = readAt
        self.ageSeconds = ageSeconds
        self.windows = windows
    }
}

public struct CodexRecent429: Equatable, Sendable {
    public var active: Bool
    public var count: Int
    public var codexAgentCount: Int
    public var magpieToolCount: Int
    public var latest429: Date?
    public var latest200: Date?
    public var lastError: String

    public init(
        active: Bool = false,
        count: Int = 0,
        codexAgentCount: Int = 0,
        magpieToolCount: Int = 0,
        latest429: Date? = nil,
        latest200: Date? = nil,
        lastError: String = ""
    ) {
        self.active = active
        self.count = count
        self.codexAgentCount = codexAgentCount
        self.magpieToolCount = magpieToolCount
        self.latest429 = latest429
        self.latest200 = latest200
        self.lastError = lastError
    }
}

public struct CodexWindowStatus: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var usedPercent: Double
    public var effectiveCap: Double
    public var warnAt: Double
    public var resetsAt: Date?

    public init(
        name: String,
        usedPercent: Double,
        effectiveCap: Double,
        warnAt: Double,
        resetsAt: Date? = nil
    ) {
        self.name = name
        self.usedPercent = usedPercent
        self.effectiveCap = effectiveCap
        self.warnAt = warnAt
        self.resetsAt = resetsAt
    }

    public var isCapped: Bool { effectiveCap < 100.0 }
    public var isBlocked: Bool { usedPercent >= effectiveCap }
    public var isNearCap: Bool { usedPercent >= warnAt && usedPercent < effectiveCap }
}

public enum CodexAccountState: String, Equatable, Sendable {
    case healthy
    case nearCap = "near_cap"
    case blockedCapped = "blocked_capped"
    case blockedUnreadable = "blocked_unreadable"
    case unreadableAllowed = "unreadable_allowed"
    case warmingUp = "warming_up"
    case disabled

    public var label: String {
        switch self {
        case .healthy: return "正常"
        case .nearCap: return "接近上限"
        case .blockedCapped: return "已达上限"
        case .blockedUnreadable: return "额度过期"
        case .unreadableAllowed: return "未读到额度"
        case .warmingUp: return "刚唤醒，等待刷新"
        case .disabled: return "已关闭"
        }
    }
}

public struct CodexAccountSummary: Equatable, Sendable, Identifiable {
    /// 16-char lowercase SHA-256 hex prefix of the normalized email; never stores plaintext email.
    public var id: String
    public var label: String
    public var isEnabled: Bool
    public var status: CodexAccountState
    public var plan: String
    public var readAt: Date?
    public var windows: [CodexWindowStatus]

    public init(
        id: String,
        label: String,
        isEnabled: Bool,
        status: CodexAccountState,
        plan: String = "",
        readAt: Date? = nil,
        windows: [CodexWindowStatus] = []
    ) {
        self.id = id
        self.label = label
        self.isEnabled = isEnabled
        self.status = status
        self.plan = plan
        self.readAt = readAt
        self.windows = windows
    }
}

public struct CodexIssue: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: CodexAlertKind
    public var severity: CodexSeverity
    public var title: String
    public var detail: String

    public init(id: String, kind: CodexAlertKind, severity: CodexSeverity, title: String, detail: String) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

public struct CodexHealthAlert: Equatable, Sendable {
    public var key: String
    public var kind: CodexAlertKind
    public var severity: CodexSeverity
    public var title: String
    public var detail: String

    public init(key: String, kind: CodexAlertKind, severity: CodexSeverity, title: String, detail: String) {
        self.key = key
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

public struct CodexNearCapRecord: Codable, Equatable, Sendable {
    public var at: Double
    public var bucket: Int

    public init(at: Double, bucket: Int) {
        self.at = at
        self.bucket = bucket
    }
}

public struct CodexAlertState: Codable, Equatable, Sendable {
    public var poolBlockedAt: Double?
    public var active429At: Double?
    public var nearCap: [String: CodexNearCapRecord]

    public init(
        poolBlockedAt: Double? = nil,
        active429At: Double? = nil,
        nearCap: [String: CodexNearCapRecord] = [:]
    ) {
        self.poolBlockedAt = poolBlockedAt
        self.active429At = active429At
        self.nearCap = nearCap
    }
}

public struct CodexHealthSnapshot: Equatable, Sendable {
    public var checkedAt: Date
    public var severity: CodexSeverity
    public var poolBlocked: Bool
    public var poolReadError: String?
    public var accounts: [CodexAccountSummary]
    public var recent429: CodexRecent429
    public var issues: [CodexIssue]

    public init(
        checkedAt: Date,
        severity: CodexSeverity,
        poolBlocked: Bool,
        poolReadError: String? = nil,
        accounts: [CodexAccountSummary],
        recent429: CodexRecent429,
        issues: [CodexIssue]
    ) {
        self.checkedAt = checkedAt
        self.severity = severity
        self.poolBlocked = poolBlocked
        self.poolReadError = poolReadError
        self.accounts = accounts
        self.recent429 = recent429
        self.issues = issues
    }

    public var onLabels: [String] { accounts.filter(\.isEnabled).map(\.label) }
    public var offLabels: [String] { accounts.filter { !$0.isEnabled }.map(\.label) }

    public var headline: String {
        if poolBlocked { return "Codex 账号池已卡死" }
        if recent429.active { return "Codex 出现 429 拦截" }
        if severity == .warning { return "Codex 额度接近上限" }
        return "Codex 账号池正常"
    }

    public var menuBarBadge: String? {
        if poolBlocked { return "Codex 卡死" }
        if recent429.active { return "Codex 429" }
        if severity == .warning {
            let maxNear = accounts
                .filter(\.isEnabled)
                .flatMap(\.windows)
                .filter(\.isNearCap)
                .map(\.usedPercent)
                .max()
            if let maxNear {
                return "Codex \(Int(maxNear.rounded()))%"
            }
            return "Codex 预警"
        }
        return nil
    }
}

public enum CodexHealthEvaluator {
    public static let maxQuotaAgeSeconds: TimeInterval = 1200
    public static let wakeGraceSeconds: TimeInterval = 25
    public static let poolReadFailureThreshold: Int = 2
    public static let defaultUncappedWarn: Double = 80.0
    public static let capWarnMargin: Double = 10.0
    public static let blockedCooldownSeconds: TimeInterval = 900
    public static let nearCapCooldownSeconds: TimeInterval = 3600
    public static let recent429WindowSeconds: TimeInterval = 900
    public static let tailReadBytes: Int = 512 * 1024

    /// Optional user-configured SHA-256 (16-hex) email hash -> friendly label mapping.
    /// Empty by default in public builds; configure personal aliases in `settings.json` (`codexAccountAliases`).
    public static let defaultAccountHashLabels: [String: String] = [:]

    private static let fractionalRegex = try? NSRegularExpression(pattern: #"\.(\d+)"#)
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func accountHash(_ email: String) -> String {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = SHA256.hash(data: Data(normalized.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func accountLabel(
        for email: String,
        hashLabels: [String: String] = defaultAccountHashLabels,
        fallbackIndex: Int? = nil
    ) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "未知账号" }
        let hash = accountHash(trimmed)
        if let mapped = hashLabels[hash] { return mapped }
        if let fallbackIndex { return "\(fallbackIndex) 号" }
        let prefix = trimmed.prefix { $0 != "@" }
        if prefix.isEmpty { return "未知账号" }
        return String(prefix.prefix(2)) + "…"
    }

    /// Parses epoch seconds/ms numbers and ISO-8601 strings including 6/9-digit fractional seconds.
    public static func parseTimestamp(_ value: Any?) -> Date? {
        if let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let raw = num.doubleValue
            guard raw.isFinite, raw > 0 else { return nil }
            let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
            return Date(timeIntervalSince1970: seconds)
        }
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let normalized = normalizeFractionalSeconds(raw)
        if let dt = isoFractional.date(from: normalized) { return dt }
        if let dt = isoPlain.date(from: normalized) { return dt }
        if let dt = isoPlain.date(from: raw) { return dt }
        return nil
    }

    private static func normalizeFractionalSeconds(_ raw: String) -> String {
        guard let regex = fractionalRegex else { return raw }
        let ns = raw as NSString
        guard let match = regex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else {
            return raw
        }
        let digits = ns.substring(with: match.range(at: 1))
        let ms = String((digits + "000").prefix(3))
        return ns.replacingCharacters(in: match.range, with: ".\(ms)")
    }

    private static func parseCodexRecord(_ item: [String: Any], now: Date, fallbackUser: String? = nil) -> CodexAccountQuota? {
        let rawUser = (item["user"] as? String) ?? fallbackUser ?? ""
        let user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !user.isEmpty else { return nil }
        let readAt = parseTimestamp(item["readAt"]) ?? parseTimestamp(item["asOf"])
        let ageSeconds = readAt.map { now.timeIntervalSince($0) } ?? .infinity
        let plan = (item["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var windows: [QuotaWindow] = []
        if let rawWindows = item["windows"] as? [[String: Any]] {
            for w in rawWindows {
                guard let name = (w["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty,
                      name != "Image generation",
                      let usedNum = w["used"] as? NSNumber,
                      CFGetTypeID(usedNum) != CFBooleanGetTypeID() else {
                    continue
                }
                let used = usedNum.doubleValue
                guard used.isFinite else { continue }
                windows.append(QuotaWindow(name: name, usedPercent: used, resetsAt: parseTimestamp(w["resetsAt"])))
            }
        }
        windows.sort { windowRank($0.name) != windowRank($1.name) ? windowRank($0.name) < windowRank($1.name) : $0.name < $1.name }
        return CodexAccountQuota(user: user, plan: plan, readAt: readAt, ageSeconds: ageSeconds, windows: windows)
    }

    private static func windowRank(_ name: String) -> Int {
        switch name {
        case "5 hours": return 0
        case "7 days": return 1
        default: return 2
        }
    }

    /// Supports gateway `/v1/magpie/quotas` (`{"data":[...]}`), CLI `[...]` (with optional log prefix),
    /// and local `~/.config/magpie/quotas.json` (`{"codex/<email>": {"at":..., "quota":{...}}}`).
    public static func parseQuotas(data: Data, now: Date) -> [String: CodexAccountQuota] {
        var result: [String: CodexAccountQuota] = [:]

        if let obj = try? JSONSerialization.jsonObject(with: data) {
            if let list = obj as? [[String: Any]] {
                for item in list {
                    let prov = (item["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard prov == "codex", let q = parseCodexRecord(item, now: now) else { continue }
                    result[q.user] = q
                }
                return result
            }
            if let dict = obj as? [String: Any] {
                if let entries = dict["data"] as? [[String: Any]] {
                    for item in entries {
                        let prov = (item["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard prov == "codex", let q = parseCodexRecord(item, now: now) else { continue }
                        result[q.user] = q
                    }
                    return result
                }
                for (rawKey, rawVal) in dict {
                    let lowerKey = rawKey.lowercased()
                    guard lowerKey.hasPrefix("codex/") || lowerKey.hasPrefix("codex|"),
                          let entry = rawVal as? [String: Any],
                          let quotaObj = entry["quota"] as? [String: Any] else {
                        continue
                    }
                    let fallbackUser = String(rawKey.dropFirst("codex/".count))
                    var merged = quotaObj
                    if merged["readAt"] == nil && merged["asOf"] == nil, let at = entry["at"] {
                        merged["readAt"] = at
                    }
                    if let q = parseCodexRecord(merged, now: now, fallbackUser: fallbackUser) {
                        result[q.user] = q
                    }
                }
                return result
            }
        }

        // CLI output can include non-JSON preamble lines before the array.
        let text = String(decoding: data, as: UTF8.self)
        if let start = text.firstIndex(of: "["),
           let slice = text[start...].data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: slice) as? [[String: Any]] {
            for item in list {
                let prov = (item["provider"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard prov == "codex", let q = parseCodexRecord(item, now: now) else { continue }
                result[q.user] = q
            }
        }
        return result
    }

    /// Merges two per-account quota maps, preferring entries that have windows and fresher valid timestamps.
    public static func mergeQuotas(
        _ base: [String: CodexAccountQuota],
        with incoming: [String: CodexAccountQuota]
    ) -> [String: CodexAccountQuota] {
        var merged = base
        for (user, candidate) in incoming {
            guard let existing = merged[user] else {
                merged[user] = candidate
                continue
            }
            if existing.windows.isEmpty && !candidate.windows.isEmpty {
                merged[user] = candidate
                continue
            }
            if !existing.windows.isEmpty && candidate.windows.isEmpty {
                continue
            }
            let candValid = candidate.ageSeconds.isFinite && candidate.ageSeconds >= -60
            let existValid = existing.ageSeconds.isFinite && existing.ageSeconds >= -60
            if candValid && (!existValid || candidate.ageSeconds < existing.ageSeconds) {
                merged[user] = candidate
            }
        }
        return merged
    }

    /// Returns true if any enabled account is missing, has no windows, or has a stale/invalid reading.
    public static func needsFresherQuotas(
        for onAccounts: [String],
        quotasByUser: [String: CodexAccountQuota]
    ) -> Bool {
        for user in onAccounts {
            guard let q = quotasByUser[user],
                  !q.windows.isEmpty,
                  q.ageSeconds.isFinite,
                  q.ageSeconds >= -60,
                  q.ageSeconds <= maxQuotaAgeSeconds else {
                return true
            }
        }
        return false
    }

    private static func isCodexRecord(_ obj: [String: Any]) -> Bool {
        let provider = (obj["provider"] as? String)?.lowercased() ?? ""
        let agent = (obj["agent"] as? String)?.lowercased() ?? ""
        let model = (obj["model"] as? String)?.lowercased() ?? ""
        if provider == "codex" || agent == "codex" { return true }
        if model.contains("codex/") || model.contains("gpt-6.3-astra") || model.contains("gpt-image-2") {
            return true
        }
        return false
    }

    public static func scanRecent429(
        lines: [String],
        now: Date,
        windowSeconds: TimeInterval = recent429WindowSeconds
    ) -> CodexRecent429 {
        let nowTs = now.timeIntervalSince1970
        let cutoff = nowTs - windowSeconds
        let upper = nowTs + 60.0

        struct Event429 {
            var ts: Double
            var agent: String
            var error: String
        }

        var seen429: [String: Event429] = [:]
        var latest200Ts: Double?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let tsDate = obj["time"] != nil ? parseTimestamp(obj["time"]) : parseTimestamp(obj["t"])
            guard let ts = tsDate?.timeIntervalSince1970, ts <= upper else { continue }

            let status: Int? = {
                guard let num = obj["status"] as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else {
                    return nil
                }
                return num.intValue
            }()
            let provider = (obj["provider"] as? String)?.lowercased() ?? ""
            if provider == "codex" && status == 200 {
                if latest200Ts == nil || ts > latest200Ts! {
                    latest200Ts = ts
                }
            } else if status == 429 && ts >= cutoff && isCodexRecord(obj) {
                let agent = (obj["agent"] as? String)?.lowercased() ?? ""
                let model = (obj["model"] as? String)?.lowercased() ?? ""
                let msKey = Int64((ts * 1000.0).rounded())
                let dedupKey = "\(msKey)|\(agent)|\(model)"
                if seen429[dedupKey] == nil {
                    let rawErr = (obj["error"] as? String) ?? ""
                    seen429[dedupKey] = Event429(
                        ts: ts,
                        agent: agent,
                        error: SeoulClaudeParser.redactEmails(in: String(rawErr.prefix(120)))
                    )
                }
            }
        }

        let events = seen429.values.sorted { $0.ts < $1.ts }
        let latest429Ts = events.last?.ts
        let codexAgentCount = events.filter { $0.agent == "codex" }.count
        let magpieToolCount = events.count - codexAgentCount
        let active: Bool = {
            guard let latest429Ts else { return false }
            guard let latest200Ts else { return true }
            return latest429Ts > latest200Ts
        }()

        return CodexRecent429(
            active: active,
            count: events.count,
            codexAgentCount: codexAgentCount,
            magpieToolCount: magpieToolCount,
            latest429: latest429Ts.map { Date(timeIntervalSince1970: $0) },
            latest200: latest200Ts.map { Date(timeIntervalSince1970: $0) },
            lastError: events.last?.error ?? ""
        )
    }

    private static func readTailLines(from url: URL, maxBytes: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let limit = UInt64(max(1024, maxBytes))
        let truncated = size > limit
        let offset = truncated ? size - limit : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return [] }
        var slice = data
        if truncated, let nl = data.firstIndex(of: 0x0A) {
            slice = data[data.index(after: nl)...]
        }
        return String(decoding: slice, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map(String.init)
    }

    public static func scanRecent429(
        routingDir: URL,
        usageFile: URL,
        now: Date,
        calendar: Calendar = .current,
        windowSeconds: TimeInterval = recent429WindowSeconds,
        tailBytes: Int = tailReadBytes
    ) -> CodexRecent429 {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        func dayFile(for date: Date) -> URL {
            let dc = calendar.dateComponents([.year, .month, .day], from: date)
            let name = String(format: "%04d-%02d-%02d.jsonl", dc.year ?? 0, dc.month ?? 0, dc.day ?? 0)
            return routingDir.appendingPathComponent(name)
        }
        var sources: [URL] = []
        if (comps.hour ?? 0) == 0 && (comps.minute ?? 0) < 25,
           let yesterday = calendar.date(byAdding: .day, value: -1, to: now) {
            sources.append(dayFile(for: yesterday))
        }
        sources.append(dayFile(for: now))
        sources.append(usageFile)

        var allLines: [String] = []
        for url in sources {
            allLines.append(contentsOf: readTailLines(from: url, maxBytes: tailBytes))
        }
        return scanRecent429(lines: allLines, now: now, windowSeconds: windowSeconds)
    }

    public static func evaluate(
        now: Date,
        pool: CodexPoolStatus,
        quotasByUser: [String: CodexAccountQuota],
        caps: CodexCapConfig,
        recent429: CodexRecent429,
        prevState: CodexAlertState,
        hashLabels: [String: String] = defaultAccountHashLabels,
        suppressTransientUnreadable: Bool = false,
        language: CoreLanguage = .zh
    ) -> (snapshot: CodexHealthSnapshot, state: CodexAlertState, alerts: [CodexHealthAlert]) {
        let nowTs = now.timeIntervalSince1970
        var newState = prevState
        var blockedReasons: [String] = []
        var nearCapItems: [(hash: String, label: String, window: CodexWindowStatus)] = []
        var accountSummaries: [CodexAccountSummary] = []
        var issues: [CodexIssue] = []
        var alerts: [CodexHealthAlert] = []

        func clean(_ text: String) -> String {
            SeoulClaudeParser.redactEmails(in: text)
        }

        func buildWindowStatuses(for user: String, quota: CodexAccountQuota) -> [CodexWindowStatus] {
            quota.windows.map { w in
                let cap = caps.effectiveCap(for: user, window: w.name)
                let warnAt = cap < 100.0 ? max(10.0, cap - capWarnMargin) : defaultUncappedWarn
                return CodexWindowStatus(
                    name: w.name,
                    usedPercent: w.usedPercent,
                    effectiveCap: cap,
                    warnAt: warnAt,
                    resetsAt: w.resetsAt
                )
            }
        }

        let safePoolError = pool.readError.map { clean($0) }
        let isEn = language == .en

        var reservedLabels: Set<String> = Set(hashLabels.values)
        func assignLabel(for user: String) -> String {
            let hash = accountHash(user)
            if let mapped = hashLabels[hash] {
                reservedLabels.insert(mapped)
                return mapped
            }
            var idx = 1
            while reservedLabels.contains(isEn ? "Account \(idx)" : "\(idx) 号") {
                idx += 1
            }
            let label = isEn ? "Account \(idx)" : "\(idx) 号"
            reservedLabels.insert(label)
            return label
        }

        for user in pool.onAccounts {
            let hash = accountHash(user)
            let label = assignLabel(for: user)
            guard let q = quotasByUser[user],
                  q.ageSeconds >= -60,
                  q.ageSeconds <= maxQuotaAgeSeconds,
                  !q.windows.isEmpty else {
                if suppressTransientUnreadable {
                    let existing = quotasByUser[user]
                    let wins = existing.map { buildWindowStatuses(for: user, quota: $0) } ?? []
                    accountSummaries.append(CodexAccountSummary(
                        id: hash, label: label, isEnabled: true, status: .warmingUp,
                        plan: existing?.plan ?? "", readAt: existing?.readAt, windows: wins
                    ))
                    continue
                }
                let reason = isEn ? "\(label) quota unreadable/stale" : "\(label)额度读取失败/过期"
                if caps.capCareful {
                    blockedReasons.append(reason)
                    accountSummaries.append(CodexAccountSummary(
                        id: hash, label: label, isEnabled: true, status: .blockedUnreadable,
                        plan: quotasByUser[user]?.plan ?? "", readAt: quotasByUser[user]?.readAt, windows: []
                    ))
                } else {
                    accountSummaries.append(CodexAccountSummary(
                        id: hash, label: label, isEnabled: true, status: .unreadableAllowed,
                        plan: quotasByUser[user]?.plan ?? "", readAt: quotasByUser[user]?.readAt, windows: []
                    ))
                }
                continue
            }

            let winStatuses = buildWindowStatuses(for: user, quota: q)
            let blockedWins = winStatuses.filter(\.isBlocked)
            if let worst = blockedWins.max(by: { ($0.usedPercent - $0.effectiveCap) < ($1.usedPercent - $1.effectiveCap) }) {
                let blockedText = isEn
                    ? "\(label) (\(worst.name)) at \(Int(worst.usedPercent.rounded()))%, reached \(Int(worst.effectiveCap.rounded()))% cap"
                    : "\(label)(\(worst.name))已用 \(Int(worst.usedPercent.rounded()))%，触及 \(Int(worst.effectiveCap.rounded()))% 上限"
                blockedReasons.append(blockedText)
                accountSummaries.append(CodexAccountSummary(
                    id: hash, label: label, isEnabled: true, status: .blockedCapped,
                    plan: q.plan, readAt: q.readAt, windows: winStatuses
                ))
            } else {
                let acctNear = winStatuses.filter(\.isNearCap)
                let acctStatus: CodexAccountState = acctNear.isEmpty ? .healthy : .nearCap
                accountSummaries.append(CodexAccountSummary(
                    id: hash, label: label, isEnabled: true, status: acctStatus,
                    plan: q.plan, readAt: q.readAt, windows: winStatuses
                ))
                for w in acctNear {
                    nearCapItems.append((hash: hash, label: label, window: w))
                }
            }
        }

        // Include disabled accounts for visibility in the expanded popover without letting them trigger alerts.
        for user in pool.offAccounts {
            let hash = accountHash(user)
            let label = assignLabel(for: user)
            let q = quotasByUser[user]
            let winStatuses = q.map { buildWindowStatuses(for: user, quota: $0) } ?? []
            accountSummaries.append(CodexAccountSummary(
                id: hash, label: label, isEnabled: false, status: .disabled,
                plan: q?.plan ?? "", readAt: q?.readAt, windows: winStatuses
            ))
        }

        let poolBlocked = (safePoolError != nil && !suppressTransientUnreadable)
            || (safePoolError == nil && pool.onAccounts.isEmpty)
            || (!pool.onAccounts.isEmpty && blockedReasons.count == pool.onAccounts.count)

        let graceDeferredUnreadable = suppressTransientUnreadable
            && (safePoolError != nil || accountSummaries.contains { $0.status == .warmingUp })

        if poolBlocked {
            var body: String
            if let err = safePoolError {
                body = isEn
                    ? "Unable to read Codex pool status: \(err)."
                    : "无法读取 Codex 账号池状态：\(err)。"
            } else if pool.onAccounts.isEmpty {
                body = isEn
                    ? "No Codex accounts are enabled; all Codex requests will fail."
                    : "Codex 账号池当前没有开启任何账号，所有 Codex 请求都会失败。"
            } else {
                body = isEn
                    ? "All enabled Codex accounts are blocked: " + blockedReasons.joined(separator: "; ") + "."
                    : "Codex 可用账号已全部受限：" + blockedReasons.joined(separator: "；") + "。"
            }
            if recent429.active {
                body += isEn
                    ? " \(recent429.count) requests hit 429 in the last 15m."
                    : " 最近 15 分钟已有 \(recent429.count) 次请求报 429。"
            }
            body = clean(body)
            let blockedTitle = isEn ? "Codex Pool Blocked" : "Codex 账号池已卡死"
            issues.append(CodexIssue(
                id: "pool_blocked", kind: .poolBlocked, severity: .critical,
                title: blockedTitle, detail: body
            ))

            let lastAt = prevState.poolBlockedAt ?? 0
            if nowTs - lastAt >= blockedCooldownSeconds {
                alerts.append(CodexHealthAlert(
                    key: "codex|pool_blocked", kind: .poolBlocked, severity: .critical,
                    title: blockedTitle, detail: body
                ))
                newState.poolBlockedAt = nowTs
            }
            if !recent429.active {
                newState.active429At = nil
            }
        } else if !graceDeferredUnreadable {
            newState.poolBlockedAt = nil
        }

        if recent429.active {
            let detail = clean(
                isEn
                    ? "\(recent429.count) Codex 429s in last 15m (tasks \(recent429.codexAgentCount), tools \(recent429.magpieToolCount)), not yet recovered. Check the account pool."
                    : "最近 15 分钟有 \(recent429.count) 次 Codex 请求报 429" +
                      "（任务 \(recent429.codexAgentCount) 次，看图/工具 \(recent429.magpieToolCount) 次），尚未恢复，请检查账号池。"
            )
            let title429 = isEn ? "Codex 429 Active" : "Codex 出现 429 拦截"
            issues.append(CodexIssue(
                id: "active_429", kind: .active429, severity: .critical,
                title: title429, detail: detail
            ))
            if !poolBlocked {
                let last429 = prevState.active429At ?? 0
                if nowTs - last429 >= blockedCooldownSeconds {
                    alerts.append(CodexHealthAlert(
                        key: "codex|active_429", kind: .active429, severity: .critical,
                        title: title429, detail: detail
                    ))
                    newState.active429At = nowTs
                }
            }
        } else if !poolBlocked {
            newState.active429At = nil
        }

        if !poolBlocked {
            let warmingUpHashes = Set(accountSummaries.filter { $0.status == .warmingUp }.map(\.id))
            var updatedNear: [String: CodexNearCapRecord] = [:]
            if graceDeferredUnreadable {
                if safePoolError != nil {
                    updatedNear = prevState.nearCap
                } else {
                    for (k, v) in prevState.nearCap {
                        if let hash = k.split(separator: "|", maxSplits: 1).first.map(String.init),
                           warmingUpHashes.contains(hash) {
                            updatedNear[k] = v
                        }
                    }
                }
            }
            for item in nearCapItems {
                let w = item.window
                let key = "\(item.hash)|\(w.name)"
                let usedInt = Int(w.usedPercent.rounded())
                let capInt = Int(w.effectiveCap.rounded())
                let warnInt = Int(w.warnAt.rounded())
                let detail: String
                if w.isCapped {
                    detail = clean(
                        isEn
                            ? "Codex \(item.label) (\(w.name)) at \(usedInt)%, approaching \(capInt)% cap (10% margin). Consider switching accounts or lowering concurrency."
                            : "Codex \(item.label)（\(w.name)）已用 \(usedInt)%，接近 \(capInt)% 上限（提前 10% 提醒），建议准备切号或控并发。"
                    )
                } else {
                    detail = clean(
                        isEn
                            ? "Codex \(item.label) (\(w.name)) at \(usedInt)% (alert threshold \(warnInt)%). Watch concurrency or prepare to switch accounts."
                            : "Codex \(item.label)（\(w.name)）已用 \(usedInt)%（提醒线 \(warnInt)%），注意控并发或提前准备切号。"
                    )
                }
                let nearTitle = isEn ? "Codex Near Cap" : "Codex 额度接近上限"
                issues.append(CodexIssue(
                    id: "near_cap|\(key)", kind: .nearCap, severity: .warning,
                    title: nearTitle, detail: detail
                ))

                let bucket = Int((w.usedPercent / 5.0).rounded(.down)) * 5
                let prevEntry = prevState.nearCap[key]
                let prevAt = prevEntry?.at ?? 0
                let crossedBucket = prevEntry == nil || bucket > (prevEntry?.bucket ?? -1)
                if (nowTs - prevAt >= nearCapCooldownSeconds) || crossedBucket {
                    alerts.append(CodexHealthAlert(
                        key: "codex|near_cap|\(key)", kind: .nearCap, severity: .warning,
                        title: nearTitle, detail: detail
                    ))
                    updatedNear[key] = CodexNearCapRecord(at: nowTs, bucket: bucket)
                } else if let prevEntry {
                    updatedNear[key] = prevEntry
                }
            }
            newState.nearCap = updatedNear
        }

        let severity: CodexSeverity = issues.map(\.severity).max() ?? .healthy
        let snapshot = CodexHealthSnapshot(
            checkedAt: now,
            severity: severity,
            poolBlocked: poolBlocked,
            poolReadError: safePoolError,
            accounts: accountSummaries,
            recent429: recent429,
            issues: issues
        )
        return (snapshot, newState, alerts)
    }

    /// Builds OpenAI QuotaCards strictly from enabled accounts in the Codex pool so disabled accounts
    /// never overwrite the active ring (e.g. a closed account with a 1-second newer timestamp).
    public static func openAIQuotaCards(from snapshot: CodexHealthSnapshot, language: CoreLanguage = .zh) -> [QuotaCard] {
        let isEn = language == .en
        let enabled = snapshot.accounts.filter(\.isEnabled)
        guard !enabled.isEmpty else {
            let reason: String
            if let err = snapshot.poolReadError {
                reason = snapshot.poolBlocked
                    ? (isEn ? "Unable to read pool: \(err)" : "无法读取账号池：\(err)")
                    : (isEn ? "Warming up after wake" : "刚唤醒，等待读取账号池")
            } else {
                reason = isEn ? "No Codex accounts enabled" : "Codex 账号池未开启任何账号"
            }
            return [
                QuotaCard(
                    provider: "codex",
                    title: "OpenAI",
                    plan: "",
                    readAt: snapshot.checkedAt,
                    windows: [],
                    unavailableReason: reason,
                    accountID: "codex"
                )
            ]
        }
        return enabled.enumerated().map { idx, acct in
            let title = enabled.count > 1 ? "OpenAI (\(acct.label))" : "OpenAI"
            let windows = acct.windows.map {
                QuotaWindow(name: $0.name, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
            }
            let reason: String? = windows.isEmpty
                ? (acct.status == .warmingUp
                    ? (isEn ? "\(acct.label) warming up after wake" : "\(acct.label)刚唤醒，等待刷新")
                    : (acct.status == .blockedUnreadable
                        ? (isEn ? "\(acct.label) quota unreadable/stale" : "\(acct.label)额度读取失败/过期")
                        : (isEn ? "No quota data" : "暂无额度数据")))
                : nil
            var card = QuotaCard(
                provider: "codex",
                title: title,
                plan: acct.plan,
                readAt: acct.readAt,
                windows: windows,
                unavailableReason: reason,
                accountID: "codex:\(acct.id)"
            )
            card.accountHint = acct.label
            card.accountNumber = enabled.count > 1 ? idx + 1 : nil
            return card
        }
    }
}
