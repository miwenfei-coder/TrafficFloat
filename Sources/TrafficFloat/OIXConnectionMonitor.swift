import Foundation
import SQLite3
import TrafficCore

private final class LocalControllerSession: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

actor OIXConnectionMonitor {
    enum RateSource: Equatable {
        case none
        case controller
        case tunFallback
    }

    struct Reading: Equatable {
        var rate: OIXTrafficRate?
        var waitingForSample = false
        var agyExits: [String] = []
        var isConnected = false
        var rateSource: RateSource = .none
        var agyFromSelectedMap = false
    }

    private struct ControllerConfig: Equatable {
        let port: Int
        let secret: String
    }

    private struct NodeScope {
        let profileID: Int
        let names: Set<String>
        let refreshedAt: Date
    }

    private struct ProxyPorts: Decodable {
        let mixed: Int
        let http: Int

        enum CodingKeys: String, CodingKey {
            case mixed = "mixed-port"
            case http = "port"
        }
    }

    private struct TunSnapshot {
        let iface: String
        let upload: UInt64
        let download: UInt64
        let at: Date
    }

    private enum ReadError: Error { case unavailable }

    private let home = FileManager.default.homeDirectoryForCurrentUser
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        configuration.timeoutIntervalForRequest = 1.5
        configuration.timeoutIntervalForResource = 2
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration, delegate: LocalControllerSession(), delegateQueue: nil)
    }()
    private var scope: NodeScope?
    private var lastConfig: ControllerConfig?
    private var tracker = OIXTrafficTracker()
    private var cachedTunIface: (name: String, refreshedAt: Date)?
    private var lastTun: TunSnapshot?
    private var cachedSelectedMapNodes: (nodes: [String], refreshedAt: Date)?

    enum AGYProbeOutcome: Equatable, Sendable {
        case ok([String])
        case failed
        case unavailable
    }

    func sample() async -> Reading {
        guard activeClashBundle != nil else {
            discardScope()
            return Reading()
        }
        if let config = readConfig() {
            if config != lastConfig {
                discardScope()
                lastConfig = config
            }
            if let snapshot = try? await get(ProxyConnectionSnapshot.self, at: "/connections", config: config) {
                let now = Date()
                var reading = Reading(agyExits: snapshot.agyExits(), isConnected: true, rateSource: .controller)
                if reading.agyExits.isEmpty {
                    let fallbackNodes = readSelectedMapAGYNodes(now: now)
                    if !fallbackNodes.isEmpty {
                        reading.agyExits = fallbackNodes
                        reading.agyFromSelectedMap = true
                    }
                }
                guard let oixNodes = await nodeNames(config: config, now: now) else {
                    tracker = OIXTrafficTracker()
                    return reading
                }
                reading.rate = tracker.sample(snapshot, nodes: oixNodes, at: now)
                reading.waitingForSample = reading.rate == nil
                return reading
            }
        }

        // Controller unavailable or 401 (e.g. FlClash encrypted config.age): fall back to TUN interface counters + selected_map.
        discardScope()
        return sampleTunFallback(now: Date())
    }

    private func sampleTunFallback(now: Date) -> Reading {
        let iface: String?
        if let cached = cachedTunIface, now.timeIntervalSince(cached.refreshedAt) < 15 {
            iface = cached.name
        } else {
            let ifconfigOut = Shell.run("/sbin/ifconfig", [], timeout: 1.5).out
            if let found = OIXTunCounterParser.tunInterfaceName(fromIfconfig: ifconfigOut) {
                cachedTunIface = (found, now)
                iface = found
            } else {
                cachedTunIface = nil
                lastTun = nil
                iface = nil
            }
        }
        guard let iface else { return Reading() }

        let netstatOut = Shell.run("/usr/sbin/netstat", ["-ibn"], timeout: 1.5).out
        guard let counters = OIXTunCounterParser.linkCounters(for: iface, fromNetstat: netstatOut) else {
            lastTun = nil
            return Reading(isConnected: true, rateSource: .tunFallback)
        }

        var rate: OIXTrafficRate?
        if let prev = lastTun, prev.iface == iface {
            let elapsed = now.timeIntervalSince(prev.at)
            if elapsed > 0, elapsed <= 5,
               counters.upload >= prev.upload,
               counters.download >= prev.download {
                rate = OIXTrafficRate(
                    upload: Double(counters.upload - prev.upload) / elapsed,
                    download: Double(counters.download - prev.download) / elapsed
                )
            }
        }
        lastTun = TunSnapshot(iface: iface, upload: counters.upload, download: counters.download, at: now)

        let agyNodes = readSelectedMapAGYNodes(now: now)
        return Reading(
            rate: rate,
            waitingForSample: rate == nil,
            agyExits: agyNodes,
            isConnected: true,
            rateSource: .tunFallback,
            agyFromSelectedMap: !agyNodes.isEmpty
        )
    }

    private func hasActiveTunInterface(now: Date) -> Bool {
        guard activeClashBundle != nil else { return false }
        if let cached = cachedTunIface, now.timeIntervalSince(cached.refreshedAt) < 15 {
            return true
        }
        let ifconfigOut = Shell.run("/sbin/ifconfig", [], timeout: 1.5).out
        if let found = OIXTunCounterParser.tunInterfaceName(fromIfconfig: ifconfigOut) {
            cachedTunIface = (found, now)
            return true
        }
        cachedTunIface = nil
        lastTun = nil
        return false
    }

    /// Opens a TLS handshake against AGY's actual API host and observes the node chosen by FlClash.
    /// When the local controller returns 401/unavailable, probes connectivity through the system proxy
    /// (or directly only when a FlClash TUN interface is genuinely present) and reports the active AGY
    /// node from FlClash's read-only `profiles.selected_map`.
    func checkAGY(proxy: SystemProxyEndpoint?) async -> AGYProbeOutcome {
        if let config = readConfig(),
           let ports = try? await get(ProxyPorts.self, at: "/configs", config: config) {
            let proxyPort = ports.mixed > 0 ? ports.mixed : ports.http
            if (1...65535).contains(proxyPort) {
                let target = ProxyConnectionSnapshot.agyProbeHost
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
                process.arguments = ["s_client", "-proxy", "127.0.0.1:\(proxyPort)",
                                     "-connect", "\(target):443", "-servername", target, "-quiet"]
                let input = Pipe()
                process.standardInput = input
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                if (try? process.run()) != nil {
                    defer {
                        try? input.fileHandleForWriting.close()
                        if process.isRunning { process.terminate() }
                    }
                    let deadline = ContinuousClock.now + .seconds(4)
                    var sourcePort: String?
                    while process.isRunning && ContinuousClock.now < deadline {
                        do {
                            try await Task.sleep(for: .milliseconds(220))
                            if sourcePort == nil {
                                sourcePort = probeSourcePort(pid: process.processIdentifier, proxyPort: proxyPort)
                            }
                            guard let sourcePort else { continue }
                            let snapshot = try await get(ProxyConnectionSnapshot.self, at: "/connections", config: config)
                            let exits = snapshot.agyExits(sourcePort: sourcePort)
                            if !exits.isEmpty { return .ok(exits) }
                        } catch { break }
                    }
                }
            }
        }

        // Fallback: verify reachability through system proxy or a confirmed active TUN interface.
        let targetURL = "https://\(ProxyConnectionSnapshot.agyProbeHost)"
        let curlArgs: [String]
        if let proxy {
            curlArgs = ["--proxy", proxy.httpProxyURL, "--noproxy", "",
                        "--connect-timeout", "4", "--max-time", "6", "-sS", "-o", "/dev/null",
                        "-w", "%{http_code}", targetURL]
        } else if hasActiveTunInterface(now: Date()) {
            curlArgs = ["--connect-timeout", "4", "--max-time", "6", "-sS", "-o", "/dev/null",
                        "-w", "%{http_code}", targetURL]
        } else {
            return .unavailable
        }
        let probe = Shell.run("/usr/bin/curl", curlArgs, timeout: 8)
        let code = probe.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard probe.code == 0, let status = Int(code), status >= 100 else { return .failed }
        let nodes = readSelectedMapAGYNodes(now: Date(), force: true)
        return .ok(nodes.isEmpty ? ["HTTP \(status)"] : nodes)
    }

    private func probeSourcePort(pid: Int32, proxyPort: Int) -> String? {
        let sockets = Shell.run("/usr/sbin/lsof", ["-a", "-p", String(pid), "-iTCP", "-nP", "-Fn"], timeout: 0.5).out
        let tail = "->127.0.0.1:\(proxyPort)"
        for line in sockets.split(whereSeparator: \.isNewline) where line.hasPrefix("n127.0.0.1:") && line.hasSuffix(tail) {
            let source = line.dropFirst("n127.0.0.1:".count).dropLast(tail.count)
            if let port = Int(source), (1...65535).contains(port) { return String(port) }
        }
        return nil
    }

    private static let clashBundleCandidates = ["com.oixcloud.clash", "com.follow.clash"]

    nonisolated static func resolveActiveClashBundle(home: URL) -> String? {
        let fm = FileManager.default
        var plistMatches: [(bundle: String, modified: Date)] = []
        for bundle in clashBundleCandidates {
            let plist = home.appendingPathComponent("Library/Preferences/\(bundle).plist")
            guard fm.fileExists(atPath: plist.path) else { continue }
            let modified = (try? plist.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            plistMatches.append((bundle, modified))
        }
        if let newest = plistMatches.max(by: { $0.modified < $1.modified }) {
            return newest.bundle
        }
        for bundle in clashBundleCandidates {
            let dir = home.appendingPathComponent("Library/Application Support/\(bundle)", isDirectory: true)
            if fm.fileExists(atPath: dir.path) {
                return bundle
            }
        }
        return nil
    }

    private var activeClashBundle: String? {
        Self.resolveActiveClashBundle(home: home)
    }

    private var dataDirectory: URL? {
        activeClashBundle.map { home.appendingPathComponent("Library/Application Support/\($0)", isDirectory: true) }
    }

    private func discardScope() {
        scope = nil
        tracker = OIXTrafficTracker()
    }

    private func readConfig() -> ControllerConfig? {
        guard let dataDirectory else { return nil }
        let url = dataDirectory.appendingPathComponent("config.yaml")
        guard let config = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        func scalar(_ key: String) -> String? {
            let prefix = key + ":"
            guard let line = config.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }) else { return nil }
            return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        guard let address = scalar("external-controller"), address.hasPrefix("127.0.0.1:"),
              let port = Int(address.dropFirst("127.0.0.1:".count)), (1...65535).contains(port),
              let secret = scalar("secret") else { return nil }
        return ControllerConfig(port: port, secret: secret)
    }

    private func get<Value: Decodable>(_ type: Value.Type, at path: String, config: ControllerConfig) async throws -> Value {
        guard let url = URL(string: "http://127.0.0.1:\(config.port)" + path) else { throw ReadError.unavailable }
        var request = URLRequest(url: url)
        if !config.secret.isEmpty { request.setValue("Bearer " + config.secret, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ReadError.unavailable }
        return try JSONDecoder().decode(type, from: data)
    }

    private func currentProfileID() -> Int? {
        guard let activeClashBundle else { return nil }
        let url = home.appendingPathComponent("Library/Preferences/\(activeClashBundle).plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let config = plist["flutter.config"] as? String,
              let object = try? JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any] else { return nil }
        return object["currentProfileId"] as? Int
    }

    private func readSelectedMapAGYNodes(now: Date, force: Bool = false) -> [String] {
        if !force, let cached = cachedSelectedMapNodes, now.timeIntervalSince(cached.refreshedAt) < 10 {
            return cached.nodes
        }
        guard let id = currentProfileID(), let dataDirectory else {
            cachedSelectedMapNodes = ([], now)
            return []
        }
        let databaseURL = dataDirectory.appendingPathComponent("database.sqlite")
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK, let db else { return cachedSelectedMapNodes?.nodes ?? [] }
        sqlite3_busy_timeout(db, 150)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT selected_map FROM profiles WHERE id = ?", -1, &stmt, nil) == SQLITE_OK else {
            return cachedSelectedMapNodes?.nodes ?? []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(id))
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let raw = sqlite3_column_text(stmt, 0) else {
            cachedSelectedMapNodes = ([], now)
            return []
        }
        let nodes = OIXTunCounterParser.parseAGYNodes(fromSelectedMapJSON: String(cString: raw))
        cachedSelectedMapNodes = (nodes, now)
        return nodes
    }

    private func nodeNames(config: ControllerConfig, now: Date) async -> Set<String>? {
        guard let id = currentProfileID() else {
            scope = nil
            return nil
        }
        if let scope, scope.profileID == id, (0..<15).contains(now.timeIntervalSince(scope.refreshedAt)) {
            return scope.names
        }
        scope = nil
        guard let customNodes = customNodesForOIXProfile(id),
              let catalog = try? await get(OIXNodeCatalog.self, at: "/providers/proxies/default", config: config),
              currentProfileID() == id else { return nil }
        let names = catalog.names(excluding: customNodes)
        guard !names.isEmpty else { return nil }
        scope = NodeScope(profileID: id, names: names, refreshedAt: now)
        return names
    }

    private func customNodesForOIXProfile(_ id: Int) -> Set<String>? {
        guard let dataDirectory else { return nil }
        let databaseURL = dataDirectory.appendingPathComponent("database.sqlite")
        var db: OpaquePointer?
        let opened = sqlite3_open_v2(databaseURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK, let db else { return nil }
        sqlite3_busy_timeout(db, 150)

        var profile: OpaquePointer?
        let profileSQL = "SELECT 1 FROM profiles WHERE id = ? AND profile_type IS NULL AND subscription_info IS NOT NULL"
        guard sqlite3_prepare_v2(db, profileSQL, -1, &profile, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(profile) }
        sqlite3_bind_int64(profile, 1, Int64(id))
        guard sqlite3_step(profile) == SQLITE_ROW else { return nil }

        var proxies: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT definition FROM custom_proxies WHERE enabled = 1", -1, &proxies, nil)
                == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(proxies) }
        var names: Set<String> = []
        var status = sqlite3_step(proxies)
        while status == SQLITE_ROW {
            guard let definition = sqlite3_column_text(proxies, 0),
                  let parsed = try? JSONSerialization.jsonObject(with: Data(String(cString: definition).utf8)) as? [String: Any],
                  let name = parsed["name"] as? String else { return nil }
            names.insert(name)
            status = sqlite3_step(proxies)
        }
        return status == SQLITE_DONE ? names : nil
    }
}
