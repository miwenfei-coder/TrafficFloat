import Darwin
import Foundation

public enum RemoteClaudeConfigValidator {
    private static let hostAllowed: Set<Character> = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._@-")
    private static let pathAllowed: Set<Character> = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._/~-")

    public static func isValidSSHHost(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 128, !s.hasPrefix("-") else { return false }
        return s.allSatisfy { hostAllowed.contains($0) }
    }

    public static func isValidScriptPath(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 256, !s.hasPrefix("-"), !s.contains("..") else { return false }
        return s.allSatisfy { pathAllowed.contains($0) }
    }
}

public struct SeoulActiveThread: Equatable, Sendable {
    public var title: String
    public var state: String
    public var model: String

    public init(title: String, state: String, model: String) {
        self.title = title
        self.state = state
        self.model = model
    }
}

public struct SeoulTodayUsage: Equatable, Sendable {
    public var turns: Int
    public var model: String

    public init(turns: Int, model: String) {
        self.turns = turns
        self.model = model
    }
}

public struct SeoulClaudeSnapshot: Equatable, Sendable {
    public var card: QuotaCard
    public var ambientState: String
    public var ambientModel: String
    public var ambientThreadTitle: String
    public var activeSessionCount: Int
    public var activeThreads: [SeoulActiveThread]
    public var todayUsage: SeoulTodayUsage?
    public var fetchedAt: Date

    public init(
        card: QuotaCard,
        ambientState: String,
        ambientModel: String,
        ambientThreadTitle: String,
        activeSessionCount: Int,
        activeThreads: [SeoulActiveThread] = [],
        todayUsage: SeoulTodayUsage? = nil,
        fetchedAt: Date = Date()
    ) {
        self.card = card
        self.ambientState = ambientState
        self.ambientModel = ambientModel
        self.ambientThreadTitle = ambientThreadTitle
        self.activeSessionCount = activeSessionCount
        self.activeThreads = activeThreads
        self.todayUsage = todayUsage
        self.fetchedAt = fetchedAt
    }

    public func todayModelUsage(now: Date = Date()) -> ModelUsage? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        guard cal.isDate(fetchedAt, inSameDayAs: now),
              let usage = todayUsage, usage.turns > 0 else { return nil }
        let trimmed = usage.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        if trimmed.isEmpty {
            label = "Claude"
        } else if trimmed.localizedCaseInsensitiveContains("claude") {
            label = trimmed
        } else {
            label = "\(trimmed) (Claude)"
        }
        return ModelUsage(
            model: label,
            requests: usage.turns,
            inputTokens: 0,
            outputTokens: 0,
            upBytes: 0,
            downBytes: 0,
            errors: 0,
            source: "seoul"
        )
    }
}

public struct LocalHistoryCursor: Equatable, Sendable {
    public var inode: UInt64
    public var offset: UInt64
    public var dayKey: String
    public var turns: Int

    public init(inode: UInt64, offset: UInt64, dayKey: String, turns: Int) {
        self.inode = inode
        self.offset = offset
        self.dayKey = dayKey
        self.turns = turns
    }
}

public enum SeoulClaudeParser {
    private static let validAmbientStates: Set<String> = [
        "idle", "working", "waiting", "completed", "error"
    ]

    private static let emailRegex = try? NSRegularExpression(
        pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}"
    )

    public static func redactEmails(in text: String) -> String {
        guard !text.isEmpty, let regex = emailRegex else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = text
        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: result) else { continue }
            let email = String(result[swiftRange])
            let local = email.prefix { $0 != "@" }
            let replacement = String(local.prefix(2)) + "…"
            result.replaceSubrange(swiftRange, with: replacement)
        }
        return result
    }

    public static func effectiveAmbientState(
        for snapshot: SeoulClaudeSnapshot?,
        now: Date,
        ttl: TimeInterval = 90
    ) -> (state: String, model: String, threadTitle: String) {
        guard let snapshot, now.timeIntervalSince(snapshot.fetchedAt) <= ttl else {
            return ("idle", "", "")
        }
        return (snapshot.ambientState, snapshot.ambientModel, snapshot.ambientThreadTitle)
    }

    public static func isCacheValid(
        fetchedAt: Date?,
        now: Date,
        maxAge: TimeInterval = 6 * 3600
    ) -> Bool {
        guard let fetchedAt else { return false }
        let age = now.timeIntervalSince(fetchedAt)
        return age >= 0 && age < maxAge
    }

    /// Parses the JSON snapshot emitted by the optional Claude status script.
    public static func parse(_ data: Data, now: Date, language: CoreLanguage = .zh) -> SeoulClaudeSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        func parseDate(_ value: Any?) -> Date? {
            if let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let raw = num.doubleValue
                guard raw.isFinite, raw > 0 else { return nil }
                let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
                return Date(timeIntervalSince1970: seconds)
            }
            if let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return isoFractional.date(from: text) ?? isoPlain.date(from: text)
            }
            return nil
        }

        let readAt = parseDate(obj["readAt"])
        var windows: [QuotaWindow] = []
        if let rawWindows = obj["windows"] as? [[String: Any]] {
            for item in rawWindows {
                guard let rawName = item["name"] as? String else { continue }
                let name = redactEmails(in: rawName.trimmingCharacters(in: .whitespacesAndNewlines))
                guard !name.isEmpty,
                      let usedNum = item["usedPercent"] as? NSNumber,
                      CFGetTypeID(usedNum) != CFBooleanGetTypeID() else { continue }
                let used = usedNum.doubleValue
                guard used.isFinite else { continue }
                windows.append(QuotaWindow(
                    name: name,
                    usedPercent: max(0, min(100, used)),
                    resetsAt: parseDate(item["resetsAt"])
                ))
            }
        }

        func windowRank(_ name: String) -> Int {
            switch name {
            case "5 hours": return 0
            case "7 days": return 1
            default: return 2
            }
        }
        windows.sort { lhs, rhs in
            let rl = windowRank(lhs.name)
            let rr = windowRank(rhs.name)
            if rl != rr { return rl < rr }
            return lhs.name < rhs.name
        }

        let plan = redactEmails(in: (obj["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")

        let sanitizedHint: String? = {
            guard let rawHint = (obj["accountHint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawHint.isEmpty else { return nil }
            if rawHint.contains("@") {
                let local = rawHint.prefix { $0 != "@" }
                return local.isEmpty ? nil : String(local.prefix(2)) + "…"
            }
            return rawHint
        }()

        let unavailableReason: String? = {
            guard windows.isEmpty else { return nil }
            if let reason = (obj["unavailableReason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reason.isEmpty {
                return redactEmails(in: reason)
            }
            return language == .en ? "No Claude quota data" : "暂无 Claude 额度数据"
        }()

        var card = QuotaCard(
            provider: "seoul-claude",
            title: "Claude",
            plan: plan,
            readAt: readAt,
            windows: windows,
            unavailableReason: unavailableReason,
            accountID: "seoul-claude"
        )
        card.accountHint = sanitizedHint

        let ambientObj = obj["ambient"] as? [String: Any]
        let rawState = (ambientObj?["state"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "idle"
        let ambientState = validAmbientStates.contains(rawState) ? rawState : "idle"
        let rawModel = (ambientObj?["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawTitle = (ambientObj?["threadTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ambientModel = redactEmails(in: rawModel)
        let ambientThreadTitle = redactEmails(in: rawTitle)

        var activeSessions = 0
        if let n = obj["activeSessions"] as? NSNumber,
           CFGetTypeID(n) != CFBooleanGetTypeID(),
           let count = Int(exactly: n),
           count >= 0 {
            activeSessions = count
        }

        var activeThreads: [SeoulActiveThread] = []
        if let rawThreads = obj["activeThreadList"] as? [[String: Any]] {
            for item in rawThreads {
                let rawItemState = (item["state"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard validAmbientStates.contains(rawItemState), rawItemState != "idle" else { continue }
                let rawItemTitle = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let cleanTitle = redactEmails(in: rawItemTitle)
                let rawItemModel = (item["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let cleanModel = redactEmails(in: rawItemModel)
                activeThreads.append(SeoulActiveThread(
                    title: cleanTitle.isEmpty ? (language == .en ? "Claude session" : "Claude 会话") : cleanTitle,
                    state: rawItemState,
                    model: cleanModel.isEmpty ? (ambientModel.isEmpty ? "Claude" : ambientModel) : cleanModel
                ))
            }
        }

        var todayUsage: SeoulTodayUsage?
        if let usageObj = obj["todayUsage"] as? [String: Any],
           let turnsNum = usageObj["turns"] as? NSNumber,
           CFGetTypeID(turnsNum) != CFBooleanGetTypeID(),
           let turns = Int(exactly: turnsNum),
           turns > 0 {
            let rawUsageModel = (usageObj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanUsageModel = redactEmails(in: rawUsageModel)
            todayUsage = SeoulTodayUsage(
                turns: turns,
                model: cleanUsageModel.isEmpty ? (ambientModel.isEmpty ? "Claude" : ambientModel) : cleanUsageModel
            )
        }

        return SeoulClaudeSnapshot(
            card: card,
            ambientState: ambientState,
            ambientModel: ambientModel,
            ambientThreadTitle: ambientThreadTitle,
            activeSessionCount: activeSessions,
            activeThreads: activeThreads,
            todayUsage: todayUsage,
            fetchedAt: now
        )
    }

    private static let historyTimestampRegex = try? NSRegularExpression(pattern: #""timestamp"\s*:\s*(\d+(?:\.\d+)?)"#)

    /// Counts today's numeric `timestamp` entries in `history.jsonl` incrementally using inode + offset.
    /// Tolerates invalid UTF-8 bytes and partial trailing lines without double-counting.
    public static func countTodayTurns(historyURL: URL, now: Date, cursor: inout LocalHistoryCursor?) -> Int {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: historyURL.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            cursor = nil
            return 0
        }
        let fileSize = sizeNum.uint64Value
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let dayKey = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)

        let canResume = cursor.map { $0.inode == inode && $0.dayKey == dayKey && fileSize >= $0.offset } ?? false
        if canResume, let c = cursor, fileSize == c.offset {
            return c.turns
        }

        let startOffset: UInt64 = canResume ? (cursor?.offset ?? 0) : 0
        let baseTurns: Int = canResume ? (cursor?.turns ?? 0) : 0

        guard let fh = try? FileHandle(forReadingFrom: historyURL) else {
            cursor = nil
            return 0
        }
        defer { try? fh.close() }
        if startOffset > 0 {
            do {
                try fh.seek(toOffset: startOffset)
            } catch {
                cursor = nil
                return 0
            }
        }
        let delta = (try? fh.readToEnd()) ?? Data()
        guard let tsRegex = historyTimestampRegex else {
            return baseTurns
        }

        func lineMatchesToday(_ slice: Data) -> Bool {
            let s = String(decoding: slice, as: UTF8.self)
            let range = NSRange(s.startIndex..<s.endIndex, in: s)
            guard let match = tsRegex.firstMatch(in: s, range: range),
                  match.numberOfRanges >= 2,
                  let numRange = Range(match.range(at: 1), in: s),
                  let raw = Double(s[numRange]),
                  raw.isFinite,
                  raw >= 1_577_836_800 else { return false }
            let sec = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
            return cal.isDate(Date(timeIntervalSince1970: sec), inSameDayAs: now)
        }

        var committedTurns = baseTurns
        var committedOffset = startOffset
        var partialCount = 0

        var lineStart = delta.startIndex
        while lineStart < delta.endIndex {
            if let nl = delta[lineStart...].firstIndex(of: 0x0A) {
                let slice = delta[lineStart..<nl]
                if lineMatchesToday(Data(slice)) {
                    committedTurns += 1
                }
                committedOffset += UInt64(delta.distance(from: lineStart, to: nl) + 1)
                lineStart = delta.index(after: nl)
            } else {
                // Trailing line without newline: include in returned count but hold offset back until completed.
                let slice = delta[lineStart..<delta.endIndex]
                if lineMatchesToday(Data(slice)) {
                    partialCount = 1
                }
                break
            }
        }

        cursor = LocalHistoryCursor(inode: inode, offset: committedOffset, dayKey: dayKey, turns: committedTurns)
        return committedTurns + partialCount
    }

    /// Reads local `~/.claude` read-only when no remote SSH host is configured.
    /// Never reads `.credentials.json` or message text (`display`/`pastedContents`).
    public static func parseLocalClaudeDirectory(home: URL, now: Date, language: CoreLanguage = .zh) -> SeoulClaudeSnapshot? {
        var cursor: LocalHistoryCursor? = nil
        return parseLocalClaudeDirectory(home: home, now: now, language: language, historyCursor: &cursor)
    }

    public static func parseLocalClaudeDirectory(
        home: URL,
        now: Date,
        language: CoreLanguage = .zh,
        historyCursor: inout LocalHistoryCursor?
    ) -> SeoulClaudeSnapshot? {
        let fm = FileManager.default
        let claudeDir = home.appendingPathComponent(".claude", isDirectory: true)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: claudeDir.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let planMap: [String: String] = [
            "claude_pro": "Pro",
            "claude_max": "Max",
            "claude_team": "Team",
            "claude_enterprise": "Enterprise",
        ]
        var plan = ""
        var accountHint: String?
        let metaURL = home.appendingPathComponent(".claude.json")
        if let metaData = try? Data(contentsOf: metaURL),
           let metaObj = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
           let oauth = metaObj["oauthAccount"] as? [String: Any] {
            let org = ((oauth["organizationType"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let mapped = planMap[org] {
                plan = mapped
            } else if org.hasPrefix("claude_"), org.count > 7 {
                plan = String(org.dropFirst(7)).replacingOccurrences(of: "_", with: " ").capitalized
            }
            if let email = (oauth["emailAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !email.isEmpty {
                let local = email.prefix { $0 != "@" }
                if !local.isEmpty {
                    accountHint = String(local.prefix(2)) + "…"
                }
            }
        }

        // Optional local quota cache (never touches credentials).
        var readAt: Date?
        var defaultModel = ""
        var windows: [QuotaWindow] = []
        let stateDir = claudeDir.appendingPathComponent("state", isDirectory: true)
        let quotaCandidates = [
            stateDir.appendingPathComponent("claude-quota.json"),
            stateDir.appendingPathComponent("seoul-quota.json"),
        ]
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        func parseDate(_ val: Any?) -> Date? {
            if let num = val as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
                let raw = num.doubleValue
                guard raw.isFinite, raw > 0 else { return nil }
                return Date(timeIntervalSince1970: raw > 1_000_000_000_000 ? raw / 1000.0 : raw)
            }
            if let s = (val as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return isoFrac.date(from: s) ?? isoPlain.date(from: s)
            }
            return nil
        }

        for qURL in quotaCandidates {
            guard let qData = try? Data(contentsOf: qURL),
                  let qObj = try? JSONSerialization.jsonObject(with: qData) as? [String: Any] else { continue }
            readAt = parseDate(qObj["readAt"])
            defaultModel = redactEmails(in: ((qObj["model"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            if let rawWins = qObj["windows"] as? [[String: Any]] {
                for w in rawWins {
                    guard let rawName = w["name"] as? String else { continue }
                    let name = redactEmails(in: rawName.trimmingCharacters(in: .whitespacesAndNewlines))
                    guard !name.isEmpty,
                          let usedNum = w["usedPercent"] as? NSNumber,
                          CFGetTypeID(usedNum) != CFBooleanGetTypeID(),
                          usedNum.doubleValue.isFinite else { continue }
                    windows.append(QuotaWindow(
                        name: name,
                        usedPercent: max(0, min(100, usedNum.doubleValue)),
                        resetsAt: parseDate(w["resetsAt"])
                    ))
                }
            }
            break
        }
        windows.sort { lhs, rhs in
            func rank(_ n: String) -> Int { n == "5 hours" ? 0 : (n == "7 days" ? 1 : 2) }
            let rl = rank(lhs.name), rr = rank(rhs.name)
            return rl != rr ? rl < rr : lhs.name < rhs.name
        }

        // Live local sessions
        let statePriority: [String: Int] = ["idle": 0, "completed": 1, "working": 2, "error": 3, "waiting": 4]
        let nowMs = now.timeIntervalSince1970 * 1000.0
        var bestState = "idle"
        var bestTitle = ""
        var activeSessions = 0
        var activeThreads: [SeoulActiveThread] = []
        let modelLabel = defaultModel.isEmpty ? "Claude" : defaultModel
        let sessionsDir = claudeDir.appendingPathComponent("sessions", isDirectory: true)
        if let files = try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let pidNum = obj["pid"] as? NSNumber,
                      CFGetTypeID(pidNum) != CFBooleanGetTypeID(),
                      let pid = Int32(exactly: pidNum), pid > 0 else { continue }
                let alive = kill(pid, 0) == 0 || errno == EPERM
                guard alive else { continue }
                activeSessions += 1

                let rawStatus = ((obj["status"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let name = redactEmails(in: ((obj["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                let updatedMs: Double? = {
                    for key in ["statusUpdatedAt", "updatedAt"] {
                        if let n = obj[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite {
                            return n.doubleValue
                        }
                    }
                    return nil
                }()

                var candidateState = "idle"
                var candidateTitle = name
                if rawStatus == "waiting" {
                    candidateState = "waiting"
                    candidateTitle = language == .en
                        ? (name.isEmpty ? "waiting" : "\(name) · waiting")
                        : (name.isEmpty ? "等待确认" : "\(name) · 等待确认")
                } else if ["running", "working", "busy", "active", "thinking", "executing"].contains(rawStatus) {
                    candidateState = "working"
                } else if ["error", "failed"].contains(rawStatus) {
                    candidateState = "error"
                } else if rawStatus == "idle", let updatedMs, (0...8000).contains(nowMs - updatedMs) {
                    candidateState = "completed"
                }

                if candidateState != "idle" {
                    activeThreads.append(SeoulActiveThread(
                        title: name.isEmpty ? (language == .en ? "Claude session" : "Claude 会话") : name,
                        state: candidateState,
                        model: modelLabel
                    ))
                }
                if (statePriority[candidateState] ?? 0) > (statePriority[bestState] ?? 0) {
                    bestState = candidateState
                    bestTitle = candidateTitle
                }
            }
        }
        activeThreads.sort { lhs, rhs in
            let lp = statePriority[lhs.state] ?? 0
            let rp = statePriority[rhs.state] ?? 0
            if lp != rp { return lp > rp }
            return lhs.title < rhs.title
        }

        // Incremental timestamp-only today turn count from ~/.claude/history.jsonl (never decodes JSON message contents)
        let historyURL = claudeDir.appendingPathComponent("history.jsonl")
        let turns = countTodayTurns(historyURL: historyURL, now: now, cursor: &historyCursor)
        let todayUsage = turns > 0 ? SeoulTodayUsage(turns: turns, model: modelLabel) : nil

        var card = QuotaCard(
            provider: "seoul-claude",
            title: "Claude",
            plan: plan,
            readAt: readAt,
            windows: windows,
            unavailableReason: windows.isEmpty
                ? (language == .en ? "No remote Claude host or quota cache" : "未配置远端 Claude 主机或额度缓存")
                : nil,
            accountID: "seoul-claude"
        )
        card.accountHint = accountHint

        return SeoulClaudeSnapshot(
            card: card,
            ambientState: bestState,
            ambientModel: defaultModel.isEmpty ? (activeSessions > 0 ? "Claude" : "") : defaultModel,
            ambientThreadTitle: bestTitle,
            activeSessionCount: activeSessions,
            activeThreads: activeThreads,
            todayUsage: todayUsage,
            fetchedAt: now
        )
    }
}
