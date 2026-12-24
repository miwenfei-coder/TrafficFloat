import Foundation

public struct ProxyConnectionSnapshot: Decodable, Sendable {
    public struct Connection: Decodable, Sendable {
        struct Metadata: Decodable, Sendable {
            let host: String?
            let sourcePort: String?
        }

        let id: String
        let start: String
        let upload: UInt64
        let download: UInt64
        let chains: [String]
        let metadata: Metadata?
    }

    public let connections: [Connection]

    private enum CodingKeys: String, CodingKey { case connections }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connections = try container.decode([Connection]?.self, forKey: .connections) ?? []
    }

    public static let agyProbeHost = "daily-cloudcode-pa.googleapis.com"

    public func agyExits(sourcePort: String? = nil) -> [String] {
        let nodes = connections.lazy
            .filter { (sourcePort == nil || $0.metadata?.sourcePort == sourcePort) && Self.isAGY($0) }
            .compactMap { $0.chains.first }
        return Set(nodes).sorted()
    }

    private static func isAGY(_ connection: Connection) -> Bool {
        guard let host = connection.metadata?.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) else {
            return false
        }
        return host == agyProbeHost || host == "cloudcode-pa.googleapis.com"
            || host == "antigravity.google" || host.hasSuffix(".antigravity.google")
            || host == "antigravity.google.com" || host.hasSuffix(".antigravity.google.com")
    }
}

public struct OIXNodeCatalog: Decodable, Sendable {
    private struct Proxy: Decodable, Sendable {
        let name: String
        let type: String
        let all: [String]?
    }

    private let proxies: [Proxy]

    public func names(excluding customNodes: Set<String>) -> Set<String> {
        let builtInTypes: Set<String> = [
            "Direct", "Reject", "RejectDrop", "Pass", "PassRule", "Compatible",
            "Selector", "URLTest", "Fallback", "LoadBalance", "Relay"
        ]
        return Set(proxies.lazy.filter {
            $0.all == nil && !builtInTypes.contains($0.type) && !customNodes.contains($0.name)
        }.map(\.name))
    }
}

public struct OIXTrafficRate: Equatable, Sendable {
    public let upload: Double
    public let download: Double

    public init(upload: Double, download: Double) {
        self.upload = upload
        self.download = download
    }
}

/// Calculates payload rates from consecutive snapshots of connections that traversed OIX nodes.
public struct OIXTrafficTracker: Sendable {
    private var previous: [String: ProxyConnectionSnapshot.Connection] = [:]
    private var lastSample: Date?
    private var lastNodes: Set<String> = []

    public init() {}

    public mutating func sample(_ snapshot: ProxyConnectionSnapshot, nodes: Set<String>, at now: Date) -> OIXTrafficRate? {
        var current: [String: ProxyConnectionSnapshot.Connection] = [:]
        for connection in snapshot.connections where connection.chains.contains(where: nodes.contains) {
            current[connection.id] = connection
        }

        defer {
            previous = current
            lastSample = now
            lastNodes = nodes
        }

        guard let start = lastSample, nodes == lastNodes, !nodes.isEmpty else { return nil }
        let elapsed = now.timeIntervalSince(start)
        guard elapsed > 0, elapsed <= 4 else { return nil }

        var upload = 0.0
        var download = 0.0
        for (id, connection) in current {
            if let last = previous[id] {
                if connection.upload >= last.upload { upload += Double(connection.upload - last.upload) }
                if connection.download >= last.download { download += Double(connection.download - last.download) }
            } else if let opened = try? Date(connection.start, strategy: .iso8601),
                      opened >= start && opened <= now {
                upload += Double(connection.upload)
                download += Double(connection.download)
            }
        }
        return OIXTrafficRate(upload: upload / elapsed, download: download / elapsed)
    }
}

public enum OIXTunCounterParser {
    /// Finds the active `utun*` interface bound to FlClash's TUN address (default `198.18.0.1`).
    public static func tunInterfaceName(fromIfconfig text: String, address: String = "198.18.0.1") -> String? {
        var current: String?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if !line.hasPrefix("\t") && !line.hasPrefix(" "), let colon = line.firstIndex(of: ":") {
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                current = name.isEmpty ? nil : name
            } else if let current, current.hasPrefix("utun"), line.contains("inet \(address) ") || line.contains("inet \(address)\t") || line.hasSuffix("inet \(address)") {
                return current
            }
        }
        return nil
    }

    /// Parses `<Link#...>` byte counters from `netstat -ibn`.
    /// Reads right-to-left so both 10-column `utun*` rows (no MAC address) and 11-column `en*` rows work accurately.
    public static func linkCounters(for interfaceName: String, fromNetstat text: String) -> (upload: UInt64, download: UInt64)? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let cols = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard cols.count >= 10,
                  cols[0] == interfaceName,
                  cols[2].hasPrefix("<Link#"),
                  let ibytes = UInt64(cols[cols.count - 5]),
                  let obytes = UInt64(cols[cols.count - 2]) else {
                continue
            }
            return (upload: obytes, download: ibytes)
        }
        return nil
    }

    /// Extracts preferred AGY exit nodes from FlClash `profiles.selected_map` JSON (non-secret field).
    public static func parseAGYNodes(fromSelectedMapJSON json: String) -> [String] {
        guard let data = json.data(using: .utf8),
              let map = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var out: [String] = []
        for key in ["antigravity-api", "antigravity-sg", "AI Suite"] {
            guard let raw = (map[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            if !out.contains(raw) { out.append(raw) }
        }
        return out
    }
}
