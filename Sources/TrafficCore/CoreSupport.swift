import Foundation

public enum CoreLanguage: String, Sendable, Equatable {
    case zh
    case en
}

public struct SystemProxyEndpoint: Equatable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    public var displayAddress: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    public var httpProxyURL: String {
        "http://\(displayAddress)"
    }
}

public enum SystemProxyParser {
    /// Parses `scutil --proxy` output and returns the active HTTPS proxy endpoint, or nil when disabled/invalid.
    public static func parse(scutilOutput: String) -> SystemProxyEndpoint? {
        func value(for key: String) -> String {
            let prefix = key + " :"
            for line in scutilOutput.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix(prefix) {
                    return trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                }
            }
            return ""
        }

        guard value(for: "HTTPSEnable") == "1" else { return nil }
        let rawHost = value(for: "HTTPSProxy").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPort = value(for: "HTTPSPort").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawHost.isEmpty,
              !rawHost.hasPrefix("-"),
              !rawHost.contains("/"),
              rawHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              rawHost.rangeOfCharacter(from: .controlCharacters) == nil,
              let port = Int(rawPort),
              (1...65535).contains(port) else {
            return nil
        }
        return SystemProxyEndpoint(host: rawHost, port: port)
    }
}
