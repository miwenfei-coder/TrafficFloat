import Foundation
import Darwin

public struct FlowMemory: Decodable, Equatable, Sendable {
    public struct Entry: Decodable, Equatable, Sendable {
        public let name: String
        public let pid: Int
        public let gib: Double
    }
    public let at: Int
    public let level: Int?
    public let ramGiB: Double?
    public let swapGiB: Double?
    public let top: [Entry]?
    public let alerts: [String]?

    public let monitor: String?
    public var complete: Bool {
        level != nil && ramGiB != nil && swapGiB != nil && top?.isEmpty == false
            && (monitor == nil || monitor == "ok" || monitor == "recovered")
    }
    public func healthy(_ now: Int, remote: Bool = false) -> Bool {
        fresh(now, remote: remote) && complete && level == 1
    }
    public var notice: String {
        let rows = alerts ?? []
        if level == 4 || rows.contains(where: { $0.hasPrefix("内存压力严重") || $0.hasPrefix("内存压力持续") }) { return "pressure" }
        if rows.contains(where: { $0.contains("采样不完整") }) { return "monitor" }
        if !rows.isEmpty && rows.allSatisfy({ $0.contains("已恢复") }) { return "recovery" }
        return "usage"
    }

    public static func decode(_ data: Data) -> Self? {
        guard data.count <= 16384, let m = try? JSONDecoder().decode(Self.self, from: data),
              m.at > 0, [nil, 1, 2, 4].contains(m.level),
              m.ramGiB.map({ $0 > 0 }) ?? true, (m.swapGiB ?? 0) >= 0,
              (m.top ?? []).count <= 3, (m.alerts ?? []).count <= 64,
              (m.top ?? []).allSatisfy({ $0.pid > 0 && $0.gib >= 0 && !$0.name.isEmpty && $0.name.count <= 64 && !$0.name.contains("/") && !$0.name.contains(where: \.isNewline) }),
              (m.alerts ?? []).allSatisfy({ !$0.isEmpty && $0.count <= 256 && !$0.contains(where: \.isNewline) })
        else { return nil }
        return m
    }

    public func fresh(_ now: Int, remote: Bool = false) -> Bool { at >= now - 90 && at <= now + (remote ? 15 : 5) }
    public func shouldAlert(_ now: Int, remote: Bool = false) -> Bool { fresh(now, remote: remote) && alerts?.isEmpty == false }

    // The local watchdog and FLOW serialize delivery against the same timestamp.
    public func claim(_ file: URL, now: Int, remote: Bool = false) -> Bool {
        guard shouldAlert(now, remote: remote) else { return false }
        let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: 32)
        let count = pread(fd, &bytes, bytes.count, 0)
        guard count >= 0, (Int(String(decoding: bytes.prefix(count), as: UTF8.self)) ?? 0) < at else { return false }
        let value = String(at)
        return value.withCString { pwrite(fd, $0, value.utf8.count, 0) == value.utf8.count }
            && ftruncate(fd, off_t(value.utf8.count)) == 0
    }
}

public enum FlowPeer {
    // One configured SSH alias, one fixed command. No interpolation into a shell.
    public static func arguments(_ host: String) -> [String]? {
        guard host.range(of: #"\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z"#, options: .regularExpression) != nil else { return nil }
        return ["-nT", "-S", "none", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
                "-oUpdateHostKeys=no", "-oForwardAgent=no", "-oForwardX11=no",
                "-oPermitLocalCommand=no", "-oClearAllForwardings=yes", "-oConnectTimeout=4",
                "--", host, "exec /usr/bin/head -c 16385 ~/.local/state/flow-memory/flow.json"]
    }
}
