import Foundation

public enum NetstatParser {
    /// Parse `netstat -ibn`: only physical `enN` Link rows, de-duplicated by name.
    public static func counters(from text: String) -> [String: Counters] {
        var result: [String: Counters] = [:]
        for line in text.split(separator: "\n") {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard p.count >= 10, p[2].hasPrefix("<Link#") else { continue }
            let name = p[0].hasSuffix("*") ? String(p[0].dropLast()) : p[0]
            guard name.range(of: #"^en\d+$"#, options: .regularExpression) != nil,
                  let down = UInt64(p[p.count - 5]), let up = UInt64(p[p.count - 2]) else { continue }
            result[name] = Counters(upload: up, download: down)
        }
        return result
    }
}

public struct ProcessTraffic: Equatable, Sendable {
    public var name: String
    public var pid: Int32
    public var bytesOut: UInt64
    public var bytesIn: UInt64
    public init(name: String, pid: Int32, bytesOut: UInt64, bytesIn: UInt64) {
        self.name = name
        self.pid = pid
        self.bytesOut = bytesOut
        self.bytesIn = bytesIn
    }
}

public enum NettopParser {
    /// Parse the final sample of `nettop -P -d -L 2 -J bytes_in,bytes_out`.
    public static func lastSample(from text: String) -> [ProcessTraffic] {
        var samples: [[ProcessTraffic]] = []
        var current: [ProcessTraffic] = []
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            if cols.count > 2, cols[1] == "bytes_in" {
                if !current.isEmpty { samples.append(current) }
                current = []
                continue
            }
            guard cols.count >= 3, !cols[0].isEmpty, let rin = UInt64(cols[1]), let out = UInt64(cols[2]),
                  let dot = cols[0].lastIndex(of: "."), let pid = Int32(cols[0][cols[0].index(after: dot)...]) else { continue }
            current.append(ProcessTraffic(name: String(cols[0][..<dot]), pid: pid, bytesOut: out, bytesIn: rin))
        }
        if !current.isEmpty { samples.append(current) }
        return samples.last ?? []
    }
}

public enum PausePolicy {
    public static let protectedNames: [String] = [
        "FlClash", "FlClashCore", "TrafficFloat", "cloudflared", "launchd", "WindowServer", "kernel_task",
        "mDNSResponder", "configd", "networkd", "sshd", "screensharingd", "ScreensharingAgent", "ARDAgent",
        "remoted", "apsd", "T3", "ToDesk", "magpie", "droid", "codex", "Finder", "Dock", "loginwindow",
        "SystemUIServer", "DoubaoIme",
    ]

    public static func isProtected(_ name: String) -> Bool {
        let lower = name.lowercased()
        return protectedNames.contains { lower.contains($0.lowercased()) }
    }

    /// A conservative candidate: one non-protected process must account for a clear majority of traffic.
    public static func candidate(_ rows: [ProcessTraffic], direction: Direction = .upload,
                                 minimumBytes: UInt64 = 256 * 1024,
                                 minimumShare: Double = 0.6) -> ProcessTraffic? {
        let metric: (ProcessTraffic) -> UInt64 = direction == .download ? \.bytesIn : \.bytesOut
        let eligible = rows.filter { !isProtected($0.name) && metric($0) >= minimumBytes }
        let total = eligible.reduce(UInt64(0)) { $0 + metric($1) }
        guard total > 0, let top = eligible.max(by: { metric($0) < metric($1) }) else { return nil }
        return Double(metric(top)) / Double(total) >= minimumShare ? top : nil
    }
}
