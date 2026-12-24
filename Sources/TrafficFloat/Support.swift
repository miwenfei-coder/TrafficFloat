import Foundation

/// Runs bounded system commands without a shell.
enum Shell {
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
    }

    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 8) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let deadline = Date().addingTimeInterval(timeout)
        let buf = Buffer()
        let reader = DispatchQueue(label: "shell.read")
        let group = DispatchGroup()
        group.enter()
        reader.async {
            let read = pipe.fileHandleForReading.readDataToEndOfFile()
            buf.set(read)
            group.leave()
        }
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        var timedOut = false
        if p.isRunning {
            timedOut = true
            p.terminate()
            let termDeadline = Date().addingTimeInterval(0.5)
            while p.isRunning && Date() < termDeadline { Thread.sleep(forTimeInterval: 0.02) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            p.waitUntilExit()
        }
        let finished = group.wait(timeout: .now() + 1) == .success
        if timedOut { return (-1, "") }
        let data = finished ? buf.get() : Data()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

struct Paths {
    static let root: URL = {
        let u: URL
        if let custom = ProcessInfo.processInfo.environment["TRAFFICFLOAT_DATA_DIR"], !custom.isEmpty {
            u = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("TrafficFloat", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return u
    }()
    static var events: URL { root.appendingPathComponent("events.jsonl") }
    static var settings: URL { root.appendingPathComponent("settings.json") }
    static var quotaAlerts: URL { root.appendingPathComponent("quota-alerts.json") }
    static var codexAlerts: URL { root.appendingPathComponent("codex-alert-state.json") }
    static var instanceLock: URL { root.appendingPathComponent("instance.lock") }
}

enum InstanceLock {
    enum Result { case acquired, alreadyRunning, failed }
    private static var fd: Int32 = -1

    /// Acquires a non-blocking exclusive advisory lock (O_CLOEXEC) for GUI mode so duplicate instances never coexist.
    static func acquire() -> Result {
        if fd >= 0 { return .acquired }
        let path = Paths.instanceLock.path
        let handle = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return .failed }
        if flock(handle, LOCK_EX | LOCK_NB) == 0 {
            fd = handle
            return .acquired
        }
        let busy = errno == EWOULDBLOCK || errno == EAGAIN
        close(handle)
        return busy ? .alreadyRunning : .failed
    }
}

struct ModelSlotConfig: Codable, Equatable, Identifiable, Sendable {
    var provider: String
    var enabled: Bool
    var badge: String
    var title: String
    var shortTitle: String

    var id: String { provider }

    static let defaults: [ModelSlotConfig] = [
        ModelSlotConfig(provider: "factory", enabled: true, badge: "F", title: "Factory", shortTitle: "Factory"),
        ModelSlotConfig(provider: "codex", enabled: true, badge: "O", title: "OpenAI", shortTitle: "OpenAI"),
        ModelSlotConfig(provider: "agy-cli", enabled: true, badge: "G", title: "Gemini", shortTitle: "Gemini"),
        ModelSlotConfig(provider: "seoul-claude", enabled: true, badge: "C", title: "Claude", shortTitle: "Claude"),
    ]

    static func defaultSlot(for provider: String) -> ModelSlotConfig {
        defaults.first { $0.provider == provider }
            ?? ModelSlotConfig(provider: provider, enabled: true, badge: String(provider.prefix(1)).uppercased(), title: provider, shortTitle: provider)
    }

    static func normalized(_ raw: [ModelSlotConfig]?) -> [ModelSlotConfig] {
        guard let raw, !raw.isEmpty else { return defaults }
        let byProvider = Dictionary(raw.map { ($0.provider, $0) }, uniquingKeysWith: { first, _ in first })
        return defaults.map { def in
            guard let item = byProvider[def.provider] else { return def }
            let cleanBadge = String(item.badge.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().prefix(2))
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanShort = item.shortTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = cleanTitle.isEmpty ? def.title : cleanTitle
            return ModelSlotConfig(
                provider: def.provider,
                enabled: item.enabled,
                badge: cleanBadge.isEmpty ? def.badge : cleanBadge,
                title: resolvedTitle,
                shortTitle: cleanShort.isEmpty ? resolvedTitle : cleanShort
            )
        }
    }
}

struct Settings: Codable, Equatable {
    var alwaysOnTop = true
    var sound = true
    var autoStart = false
    var autoEgressCheck = false
    var launchedBefore = false
    var showFloatingWindow = false
    var language: AppLanguage = .auto
    var modelSlots: [ModelSlotConfig] = ModelSlotConfig.defaults
    var enableCodexAlerts = true
    var showVpnPlan = true
    var remoteClaudeHost = ""
    var remoteClaudeScriptPath = "~/.claude/scripts/read-trafficfloat-status.py"
    var codexAccountAliases: [String: String] = [:]

    init() {}

    enum CodingKeys: String, CodingKey {
        case alwaysOnTop, sound, autoStart, autoEgressCheck, launchedBefore, showFloatingWindow
        case language, modelSlots, enableCodexAlerts, showVpnPlan
        case remoteClaudeHost, remoteClaudeScriptPath, codexAccountAliases
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? true
        sound = try c.decodeIfPresent(Bool.self, forKey: .sound) ?? true
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? false
        autoEgressCheck = try c.decodeIfPresent(Bool.self, forKey: .autoEgressCheck) ?? false
        launchedBefore = try c.decodeIfPresent(Bool.self, forKey: .launchedBefore) ?? false
        showFloatingWindow = try c.decodeIfPresent(Bool.self, forKey: .showFloatingWindow) ?? false
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .auto
        modelSlots = ModelSlotConfig.normalized(try c.decodeIfPresent([ModelSlotConfig].self, forKey: .modelSlots))
        enableCodexAlerts = try c.decodeIfPresent(Bool.self, forKey: .enableCodexAlerts) ?? true
        showVpnPlan = try c.decodeIfPresent(Bool.self, forKey: .showVpnPlan) ?? true
        remoteClaudeHost = try c.decodeIfPresent(String.self, forKey: .remoteClaudeHost) ?? ""
        remoteClaudeScriptPath = try c.decodeIfPresent(String.self, forKey: .remoteClaudeScriptPath)
            ?? "~/.claude/scripts/read-trafficfloat-status.py"
        codexAccountAliases = try c.decodeIfPresent([String: String].self, forKey: .codexAccountAliases) ?? [:]
    }
}

enum Persist {
    static func load<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }
    static func save<T: Encodable>(_ value: T, _ url: URL) {
        guard let d = try? JSONEncoder().encode(value) else { return }
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func append(_ line: Data, to url: URL, maxBytes: Int = 1_000_000) {
        if let a = try? FileManager.default.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > maxBytes {
            let old = url.deletingPathExtension().appendingPathExtension("previous.jsonl")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line + Data("\n".utf8))
        }
    }
}
