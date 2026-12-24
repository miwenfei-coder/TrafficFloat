import Foundation
import XCTest
@testable import TrafficCore

final class AntigravityDaemonTests: XCTestCase {
    func testDiscoverEndpointsFiltersDeadOrMalformedPidsDeduplicatesAndRedactsToken() throws {
        let fm = FileManager.default
        let tempHome = fm.temporaryDirectory.appendingPathComponent("agy-daemon-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempHome) }

        let legacyDir = tempHome.appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        let acpDir = tempHome.appendingPathComponent(".t3/userdata/providers/antigravity/hash1/antigravity-acp/daemon", isDirectory: true)
        try fm.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: acpDir, withIntermediateDirectories: true)

        func writeDaemon(_ url: URL, port: Any, token: String, pid: Any?, modifiedAt: Date) throws {
            var payload: [String: Any] = ["httpPort": port, "csrfToken": token]
            if let pid { payload["pid"] = pid }
            let data = try JSONSerialization.data(withJSONObject: payload)
            try data.write(to: url)
            try fm.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        // Dead PID should be filtered out even if newest.
        try writeDaemon(legacyDir.appendingPathComponent("hub_11111.json"),
                        port: 11111, token: "secret-dead-tok", pid: 1001, modifiedAt: base.addingTimeInterval(300))
        // Live legacy hub.
        try writeDaemon(legacyDir.appendingPathComponent("hub_22222.json"),
                        port: 22222, token: "secret-legacy-tok", pid: 2002, modifiedAt: base.addingTimeInterval(100))
        // Duplicate port with older mtime.
        try writeDaemon(acpDir.appendingPathComponent("cli_22222_old.json"),
                        port: 22222, token: "secret-dup-old", pid: 2003, modifiedAt: base.addingTimeInterval(50))
        // Newer live T3 ACP daemon.
        try writeDaemon(acpDir.appendingPathComponent("cli_33333.json"),
                        port: 33333, token: "secret-acp-tok", pid: 3003, modifiedAt: base.addingTimeInterval(200))
        // Missing PID key is permitted for backward compatibility.
        try writeDaemon(legacyDir.appendingPathComponent("hub_55555_nopid.json"),
                        port: 55555, token: "secret-nopid-tok", pid: nil, modifiedAt: base.addingTimeInterval(150))

        // Invalid ports (0, 99999, boolean true, fractional) and empty token.
        try writeDaemon(acpDir.appendingPathComponent("cli_0.json"),
                        port: 0, token: "secret-zero", pid: 3003, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_99999.json"),
                        port: 99999, token: "secret-high", pid: 3003, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_bool.json"),
                        port: true, token: "secret-bool", pid: 3003, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_float_port.json"),
                        port: 1234.5, token: "secret-float-port", pid: 3003, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_empty_tok.json"),
                        port: 44444, token: "", pid: 3003, modifiedAt: base.addingTimeInterval(400))

        // Malformed PIDs (boolean, string, fractional, Int32 overflow) must be rejected instead of bypassing liveness.
        try writeDaemon(acpDir.appendingPathComponent("cli_bool_pid.json"),
                        port: 41001, token: "secret-badpid-1", pid: true, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_str_pid.json"),
                        port: 41002, token: "secret-badpid-2", pid: "3003", modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_float_pid.json"),
                        port: 41003, token: "secret-badpid-3", pid: 3003.5, modifiedAt: base.addingTimeInterval(400))
        try writeDaemon(acpDir.appendingPathComponent("cli_overflow_pid.json"),
                        port: 41004, token: "secret-badpid-4", pid: Int64(9_999_999_999), modifiedAt: base.addingTimeInterval(400))

        let livePids: Set<Int32> = [2002, 2003, 3003]
        let endpoints = AntigravityDaemon.discoverEndpoints(
            home: tempHome,
            includeT3ACP: true,
            isProcessAlive: { livePids.contains($0) }
        )

        XCTAssertEqual(endpoints.map(\.port), [33333, 55555, 22222])
        let first = try XCTUnwrap(endpoints.first)
        let last = try XCTUnwrap(endpoints.last)
        XCTAssertEqual(first.csrfToken, "secret-acp-tok")
        XCTAssertEqual(first.pid, 3003)
        XCTAssertNil(endpoints[1].pid)
        XCTAssertEqual(last.csrfToken, "secret-legacy-tok")
        XCTAssertFalse(String(describing: first).contains("secret-acp-tok"))

        let legacyOnly = AntigravityDaemon.discoverEndpoints(
            home: tempHome,
            includeT3ACP: false,
            isProcessAlive: { livePids.contains($0) }
        )
        XCTAssertEqual(legacyOnly.map(\.port), [55555, 22222])
    }

    func testParseGeminiQuotaOrdersWindowsAndIgnoresOtherGroups() throws {
        let json = """
        {
          "response": {
            "groups": [
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  { "window": "weekly", "remainingFraction": 1.0 }
                ]
              },
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {
                    "window": "weekly",
                    "remainingFraction": 0.5435,
                    "resetTime": "2026-12-20T04:01:03Z"
                  },
                  {
                    "window": "5h",
                    "remainingFraction": 0.89,
                    "resetTime": "2026-12-18T17:53:05.250Z"
                  }
                ]
              }
            ]
          }
        }
        """
        let now = Date(timeIntervalSince1970: 1_797_700_000)
        let card = try XCTUnwrap(AntigravityDaemon.parseGeminiQuota(data: Data(json.utf8), now: now))
        XCTAssertEqual(card.provider, "agy-cli")
        XCTAssertEqual(card.title, "Gemini")
        XCTAssertEqual(card.readAt, now)
        XCTAssertEqual(card.windows.map(\.name), ["5 hours", "7 days"])
        XCTAssertEqual(card.windows[0].usedPercent, 11.0, accuracy: 0.01)
        XCTAssertEqual(card.windows[1].usedPercent, 45.65, accuracy: 0.01)
        XCTAssertNotNil(card.windows[0].resetsAt)
        XCTAssertNotNil(card.windows[1].resetsAt)

        XCTAssertNil(AntigravityDaemon.parseGeminiQuota(data: Data("bad json".utf8), now: now))
        XCTAssertNil(AntigravityDaemon.parseGeminiQuota(
            data: Data(#"{"response":{"groups":[{"displayName":"Claude","buckets":[{"window":"5h","remainingFraction":0.5}]}]}}"#.utf8),
            now: now
        ))
    }
}
