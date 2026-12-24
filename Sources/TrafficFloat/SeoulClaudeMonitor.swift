import Foundation
import CryptoKit
import Darwin
import TrafficCore

actor SeoulClaudeMonitor {
    private var lastSnapshot: SeoulClaudeSnapshot?
    private var lastAttemptAt: Date?
    private var lastConfigKey: String?
    private var localHistoryCursor: LocalHistoryCursor?
    private var inFlight: Task<SeoulClaudeSnapshot?, Never>?
    private var inFlightKey: String?

    private static func socketPath(for host: String) -> String {
        let digest = SHA256.hash(data: Data(host.utf8))
        let hex = digest.prefix(6).map { String(format: "%02x", $0) }.joined()
        let filename = "c-\(hex).sock"
        let fm = FileManager.default
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrafficFloat", isDirectory: true)
        try? fm.createDirectory(at: base, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let candidate = base.appendingPathComponent(filename).path
        // Reserve headroom for OpenSSH ControlMaster temporary suffixes inside macOS 104-byte sun_path.
        if candidate.utf8.count <= 80 {
            return candidate
        }
        let fallbackDir = URL(fileURLWithPath: "/tmp/tf-\(getuid())", isDirectory: true)
        var st = stat()
        let pathStr = fallbackDir.path
        if lstat(pathStr, &st) != 0 {
            try? fm.createDirectory(at: fallbackDir, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        }
        if lstat(pathStr, &st) == 0,
           (st.st_mode & S_IFMT) == S_IFDIR,
           st.st_uid == getuid(),
           (st.st_mode & 0o077) == 0 {
            return fallbackDir.appendingPathComponent(filename).path
        }
        // Final safe fallback: per-user temporary directory (0700).
        return fm.temporaryDirectory.appendingPathComponent(filename).path
    }

    private func validCachedSnapshot(at now: Date) -> SeoulClaudeSnapshot? {
        guard let cached = lastSnapshot,
              SeoulClaudeParser.isCacheValid(fetchedAt: cached.fetchedAt, now: now) else {
            return nil
        }
        return cached
    }

    func resetCache() {
        inFlight?.cancel()
        inFlight = nil
        inFlightKey = nil
        lastSnapshot = nil
        lastAttemptAt = nil
        lastConfigKey = nil
        localHistoryCursor = nil
    }

    func fetch(host rawHost: String = "", scriptPath rawScriptPath: String = "~/.claude/scripts/read-trafficfloat-status.py", force: Bool = false, language: CoreLanguage = .zh) async -> SeoulClaudeSnapshot? {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let scriptPath = rawScriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let configKey = "\(host)|\(scriptPath)|\(language.rawValue)"
        if configKey != lastConfigKey {
            inFlight?.cancel()
            inFlight = nil
            inFlightKey = nil
            lastConfigKey = configKey
            lastSnapshot = nil
            lastAttemptAt = nil
            localHistoryCursor = nil
        }

        // Empty host -> read local ~/.claude directory directly (zero SSH).
        // Poll every 5s so brief 8s "completed" states aren't missed; history.jsonl uses an incremental cursor.
        if host.isEmpty {
            let now = Date()
            if !force, let last = lastAttemptAt, now.timeIntervalSince(last) < 5 {
                return validCachedSnapshot(at: now)
            }
            lastAttemptAt = now
            let expectedKey = configKey
            let startingCursor = localHistoryCursor
            let (localSnap, nextCursor) = await Task.detached(priority: .utility) { () -> (SeoulClaudeSnapshot?, LocalHistoryCursor?) in
                var cursor = startingCursor
                let snap = SeoulClaudeParser.parseLocalClaudeDirectory(
                    home: FileManager.default.homeDirectoryForCurrentUser,
                    now: Date(),
                    language: language,
                    historyCursor: &cursor
                )
                return (snap, cursor)
            }.value
            guard lastConfigKey == expectedKey else {
                return nil
            }
            localHistoryCursor = nextCursor
            if let localSnap {
                lastSnapshot = localSnap
                return localSnap
            }
            return nil
        }

        guard RemoteClaudeConfigValidator.isValidSSHHost(host),
              RemoteClaudeConfigValidator.isValidScriptPath(scriptPath) else {
            return nil
        }

        if let existing = inFlight, inFlightKey == configKey {
            let fetched = await existing.value
            return fetched ?? (lastConfigKey == configKey ? validCachedSnapshot(at: Date()) : nil)
        }

        let now = Date()
        if !force, let last = lastAttemptAt, now.timeIntervalSince(last) < 15 {
            return validCachedSnapshot(at: now)
        }

        lastAttemptAt = now
        let expectedKey = configKey
        let task = Task<SeoulClaudeSnapshot?, Never> {
            let sock = Self.socketPath(for: host)
            let result = await Task.detached(priority: .utility) {
                Shell.run(
                    "/usr/bin/ssh",
                    [
                        "-o", "BatchMode=yes",
                        "-o", "ConnectTimeout=4",
                        "-o", "ServerAliveInterval=15",
                        "-o", "ControlMaster=auto",
                        "-o", "ControlPath=\(sock)",
                        "-o", "ControlPersist=120",
                        "--",
                        host,
                        "python3 \(scriptPath)"
                    ],
                    timeout: 6
                )
            }.value

            let finishedAt = Date()
            if result.code == 0,
               let snap = SeoulClaudeParser.parse(Data(result.out.utf8), now: finishedAt, language: language) {
                return snap
            }
            return nil
        }

        inFlight = task
        inFlightKey = expectedKey
        let fetched = await task.value
        if inFlightKey == expectedKey {
            inFlight = nil
            inFlightKey = nil
        }

        guard lastConfigKey == expectedKey else {
            return nil
        }
        if let snap = fetched {
            lastSnapshot = snap
            return snap
        }
        return validCachedSnapshot(at: Date())
    }
}
