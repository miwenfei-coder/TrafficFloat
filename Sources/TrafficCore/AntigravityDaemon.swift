import Foundation
import Darwin

public struct AntigravityDaemonEndpoint: Equatable, Sendable, CustomStringConvertible {
    public let port: Int
    public let csrfToken: String
    public let pid: Int32?
    public let modifiedAt: Date

    public init(port: Int, csrfToken: String, pid: Int32?, modifiedAt: Date) {
        self.port = port
        self.csrfToken = csrfToken
        self.pid = pid
        self.modifiedAt = modifiedAt
    }

    public var description: String {
        "AntigravityDaemonEndpoint(port: \(port), pid: \(pid.map(String.init) ?? "nil"))"
    }
}

public enum AntigravityDaemon {
    public static func isProcessAlive(_ pid: Int32) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    /// Discovers live Antigravity local language-server daemon endpoints from `~/.gemini/antigravity/daemon`
    /// and (when `includeT3ACP` is true) `~/.t3/userdata/providers/antigravity/*/antigravity-acp/daemon`.
    public static func discoverEndpoints(
        home: URL,
        includeT3ACP: Bool = true,
        isProcessAlive: (Int32) -> Bool = AntigravityDaemon.isProcessAlive
    ) -> [AntigravityDaemonEndpoint] {
        let fm = FileManager.default
        var directories: [URL] = [
            home.appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        ]

        if includeT3ACP {
            let acpRoot = home.appendingPathComponent(".t3/userdata/providers/antigravity", isDirectory: true)
            if let subdirs = try? fm.contentsOfDirectory(
                at: acpRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) {
                for dir in subdirs {
                    let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                    if isDir {
                        directories.append(dir.appendingPathComponent("antigravity-acp/daemon", isDirectory: true))
                    }
                }
            }
        }

        var candidates: [AntigravityDaemonEndpoint] = []
        for dir in directories {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in files {
                let name = url.lastPathComponent
                guard (name.hasPrefix("hub_") || name.hasPrefix("cli_")) && name.hasSuffix(".json") else { continue }
                guard let raw = try? Data(contentsOf: url),
                      let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else { continue }
                guard let portNumber = obj["httpPort"] as? NSNumber,
                      CFGetTypeID(portNumber) != CFBooleanGetTypeID(),
                      let port = Int(exactly: portNumber),
                      (1...65535).contains(port),
                      let token = obj["csrfToken"] as? String,
                      !token.isEmpty else { continue }

                var parsedPid: Int32?
                if let rawPid = obj["pid"], !(rawPid is NSNull) {
                    guard let pidNumber = rawPid as? NSNumber,
                          CFGetTypeID(pidNumber) != CFBooleanGetTypeID(),
                          let pid = Int32(exactly: pidNumber),
                          isProcessAlive(pid) else { continue }
                    parsedPid = pid
                }

                let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                candidates.append(AntigravityDaemonEndpoint(
                    port: port,
                    csrfToken: token,
                    pid: parsedPid,
                    modifiedAt: modifiedAt
                ))
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.port < rhs.port
        }

        var seenPorts: Set<Int> = []
        var unique: [AntigravityDaemonEndpoint] = []
        unique.reserveCapacity(candidates.count)
        for endpoint in candidates where seenPorts.insert(endpoint.port).inserted {
            unique.append(endpoint)
        }
        return unique
    }

    /// Parses `RetrieveUserQuotaSummary` JSON into a Gemini `QuotaCard`.
    public static func parseGeminiQuota(data: Data, now: Date) -> QuotaCard? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let groups = response["groups"] as? [[String: Any]] else { return nil }

        guard let gemini = groups.first(where: { ($0["displayName"] as? String)?.localizedCaseInsensitiveContains("gemini") == true }),
              let buckets = gemini["buckets"] as? [[String: Any]] else { return nil }

        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        func parseDate(_ text: String?) -> Date? {
            guard let text else { return nil }
            return isoWithFractional.date(from: text) ?? isoPlain.date(from: text)
        }

        var windows: [QuotaWindow] = []
        for bucket in buckets {
            guard let kind = bucket["window"] as? String,
                  let remNum = bucket["remainingFraction"] as? NSNumber,
                  CFGetTypeID(remNum) != CFBooleanGetTypeID() else { continue }
            let remaining = remNum.doubleValue
            let name = kind == "5h" ? "5 hours" : (kind == "weekly" ? "7 days" : kind)
            windows.append(QuotaWindow(
                name: name,
                usedPercent: max(0, min(100, (1.0 - remaining) * 100.0)),
                resetsAt: parseDate(bucket["resetTime"] as? String)
            ))
        }

        guard !windows.isEmpty else { return nil }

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

        return QuotaCard(
            provider: "agy-cli",
            title: "Gemini",
            plan: "",
            readAt: now,
            windows: windows,
            unavailableReason: nil
        )
    }
}
