import Foundation
import XCTest
@testable import TrafficCore

final class SeoulClaudeTests: XCTestCase {
    func testParseValidSnapshotOrdersWindowsRedactsEmailAndReadsAmbient() throws {
        let json = """
        {
          "plan": "Pro",
          "accountHint": "target@example.com",
          "readAt": "2026-12-18T16:24:30.500Z",
          "windows": [
            {"name": "7 days", "usedPercent": 22.0, "resetsAt": 1797696000000},
            {"name": "5 hours", "usedPercent": 108.5, "resetsAt": 1797622800}
          ],
          "unavailableReason": null,
          "ambient": {
            "state": "waiting",
            "model": "Opus 5.5",
            "threadTitle": "demo-app · 等待确认"
          },
          "activeSessions": 3
        }
        """
        let now = Date(timeIntervalSince1970: 1_797_611_100)
        let snap = try XCTUnwrap(SeoulClaudeParser.parse(Data(json.utf8), now: now))

        XCTAssertEqual(snap.card.provider, "seoul-claude")
        XCTAssertEqual(snap.card.id, "seoul-claude")
        XCTAssertEqual(snap.card.title, "Claude")
        XCTAssertEqual(snap.card.plan, "Pro")
        XCTAssertEqual(snap.card.accountHint, "ta…")
        XCTAssertFalse((snap.card.accountHint ?? "").contains("@"))
        XCTAssertNil(snap.card.unavailableReason)
        XCTAssertNotNil(snap.card.readAt)
        XCTAssertEqual(snap.card.windows.map(\.name), ["5 hours", "7 days"])
        XCTAssertEqual(snap.card.windows[0].usedPercent, 100.0, accuracy: 0.001)
        XCTAssertEqual(snap.card.windows[0].resetsAt, Date(timeIntervalSince1970: 1_797_622_800))
        XCTAssertEqual(snap.card.windows[1].usedPercent, 22.0, accuracy: 0.001)
        XCTAssertEqual(snap.card.windows[1].resetsAt, Date(timeIntervalSince1970: 1_797_696_000))
        XCTAssertTrue(snap.card.isActive(now: now, maxAge: 6 * 3600))
        XCTAssertEqual(snap.ambientState, "waiting")
        XCTAssertEqual(snap.ambientModel, "Opus 5.5")
        XCTAssertEqual(snap.ambientThreadTitle, "demo-app · 等待确认")
        XCTAssertEqual(snap.activeSessionCount, 3)

        let mini = MiniSummary.items(plan: nil, quotas: [snap.card], now: now)
        let seoulMini = try XCTUnwrap(mini.first { $0.id == "seoul-claude" })
        XCTAssertEqual(seoulMini.label, "Claude")
        XCTAssertEqual(seoulMini.dualPercentText, "100/22%")
    }

    func testParseEmptyWindowsAndMalformedInputs() throws {
        let now = Date(timeIntervalSince1970: 1_797_611_100)
        let emptyJSON = """
        {
          "plan": "Pro",
          "accountHint": "ta…",
          "readAt": null,
          "windows": [
            {"name": "5 hours", "usedPercent": true},
            {"name": "", "usedPercent": 15}
          ],
          "ambient": {"state": "bogus", "model": "Opus", "threadTitle": ""},
          "activeSessions": true
        }
        """
        let emptySnap = try XCTUnwrap(SeoulClaudeParser.parse(Data(emptyJSON.utf8), now: now))
        XCTAssertTrue(emptySnap.card.windows.isEmpty)
        XCTAssertEqual(emptySnap.card.unavailableReason, "暂无 Claude 额度数据")
        XCTAssertFalse(emptySnap.card.isActive(now: now, maxAge: 6 * 3600))
        XCTAssertEqual(emptySnap.ambientState, "idle")
        XCTAssertEqual(emptySnap.activeSessionCount, 0)

        XCTAssertNil(SeoulClaudeParser.parse(Data("not json".utf8), now: now))
        XCTAssertNil(SeoulClaudeParser.parse(Data("[]".utf8), now: now))
    }

    func testQuotaAlertTrackerTriggers90And95ForSeoulClaude() throws {
        let now = Date(timeIntervalSince1970: 1_797_611_100)
        let reset = now.addingTimeInterval(3600)
        let initial = SeoulClaudeParser.parse(Data("""
        {
          "readAt": \(now.timeIntervalSince1970),
          "windows": [
            {"name": "5 hours", "usedPercent": 80, "resetsAt": \(reset.timeIntervalSince1970)},
            {"name": "7 days", "usedPercent": 50, "resetsAt": \(reset.addingTimeInterval(86400).timeIntervalSince1970)}
          ]
        }
        """.utf8), now: now)!

        let baseline = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: nil, quotas: [initial.card],
                                                  now: now, resetFormatter: { _ in "重置" })
        XCTAssertTrue(baseline.alerts.isEmpty)

        var crossed = initial.card
        crossed.windows[0].usedPercent = 91
        crossed.windows[1].usedPercent = 96
        let alerts = QuotaAlertTracker.evaluate(state: baseline.state, plan: nil, quotas: [crossed],
                                                now: now, resetFormatter: { _ in "重置" }).alerts
        XCTAssertEqual(alerts.map(\.key), ["quota|seoul-claude|5 hours", "quota|seoul-claude|7 days"])
        XCTAssertEqual(alerts.map(\.tier), [90, 95])
        XCTAssertTrue(alerts[0].title.contains("Claude"))
        XCTAssertTrue(alerts[1].severe)
    }

    func testRedactsEmailsInThreadTitleAndEnforcesAmbientAndCacheTTLs() throws {
        let now = Date(timeIntervalSince1970: 1_797_611_100)
        let json = """
        {
          "plan": "Pro",
          "accountHint": "ta…",
          "readAt": "2026-12-18T16:24:30Z",
          "windows": [{"name": "5 hours", "usedPercent": 10}],
          "ambient": {
            "state": "waiting",
            "model": "Opus 5.5",
            "threadTitle": "demo-app user@example.com · 等待确认"
          },
          "activeSessions": 1
        }
        """
        let snap = try XCTUnwrap(SeoulClaudeParser.parse(Data(json.utf8), now: now))
        XCTAssertEqual(snap.fetchedAt, now)
        XCTAssertEqual(snap.ambientThreadTitle, "demo-app us… · 等待确认")
        XCTAssertFalse(snap.ambientThreadTitle.contains("@"))

        let freshAmbient = SeoulClaudeParser.effectiveAmbientState(for: snap, now: now.addingTimeInterval(90), ttl: 90)
        XCTAssertEqual(freshAmbient.state, "waiting")
        XCTAssertEqual(freshAmbient.model, "Opus 5.5")
        XCTAssertEqual(freshAmbient.threadTitle, "demo-app us… · 等待确认")

        let expiredAmbient = SeoulClaudeParser.effectiveAmbientState(for: snap, now: now.addingTimeInterval(91), ttl: 90)
        XCTAssertEqual(expiredAmbient.state, "idle")
        XCTAssertEqual(expiredAmbient.model, "")
        XCTAssertEqual(expiredAmbient.threadTitle, "")
        XCTAssertEqual(SeoulClaudeParser.effectiveAmbientState(for: nil, now: now).state, "idle")

        XCTAssertTrue(SeoulClaudeParser.isCacheValid(fetchedAt: now, now: now.addingTimeInterval(6 * 3600 - 1)))
        XCTAssertFalse(SeoulClaudeParser.isCacheValid(fetchedAt: now, now: now.addingTimeInterval(6 * 3600)))
        XCTAssertFalse(SeoulClaudeParser.isCacheValid(fetchedAt: now, now: now.addingTimeInterval(-1)))
        XCTAssertFalse(SeoulClaudeParser.isCacheValid(fetchedAt: nil, now: now))
    }

    func testParseActiveThreadListAndTodayUsage() throws {
        let now = Date(timeIntervalSince1970: 1_798_111_000)
        let json = """
        {
          "plan": "Pro",
          "accountHint": "ta…",
          "readAt": "2026-12-24T11:35:10Z",
          "windows": [{"name": "7 days", "usedPercent": 53}],
          "ambient": {"state": "waiting", "model": "Opus 5.6", "threadTitle": "demo-app · 等待确认"},
          "activeSessions": 2,
          "activeThreadList": [
            {"title": "demo-app user@example.com", "state": "waiting", "model": "Opus 5.6"},
            {"title": "", "state": "working", "model": "owner@example.test"},
            {"title": "should-ignore-idle", "state": "idle", "model": "Opus 5.6"},
            {"title": "should-ignore-bad", "state": "unknown", "model": "Opus 5.6"}
          ],
          "todayUsage": {
            "turns": 23,
            "model": "Opus 5.6"
          }
        }
        """
        let snap = try XCTUnwrap(SeoulClaudeParser.parse(Data(json.utf8), now: now))
        XCTAssertEqual(snap.activeThreads.count, 2)
        XCTAssertEqual(snap.activeThreads[0].title, "demo-app us…")
        XCTAssertFalse(snap.activeThreads[0].title.contains("@"))
        XCTAssertEqual(snap.activeThreads[0].state, "waiting")
        XCTAssertEqual(snap.activeThreads[1].title, "Claude 会话")
        XCTAssertEqual(snap.activeThreads[1].state, "working")
        XCTAssertFalse(snap.activeThreads[1].model.contains("@"))

        XCTAssertEqual(snap.todayUsage, SeoulTodayUsage(turns: 23, model: "Opus 5.6"))
        let modelUsage = try XCTUnwrap(snap.todayModelUsage(now: now))
        XCTAssertEqual(modelUsage.model, "Opus 5.6 (Claude)")
        XCTAssertEqual(modelUsage.requests, 23)
        XCTAssertEqual(modelUsage.source, "seoul")
        XCTAssertNil(snap.todayModelUsage(now: now.addingTimeInterval(24 * 3600)))

        // Boolean or zero turns should be ignored
        let zeroJSON = """
        {"windows": [], "todayUsage": {"turns": 0, "model": "Opus 5.6"}}
        """
        let zeroSnap = try XCTUnwrap(SeoulClaudeParser.parse(Data(zeroJSON.utf8), now: now))
        XCTAssertNil(zeroSnap.todayUsage)
        XCTAssertNil(zeroSnap.todayModelUsage(now: now))
    }

    func testRemoteClaudeConfigValidatorAllowsSafeAndRejectsUnsafe() {
        XCTAssertTrue(RemoteClaudeConfigValidator.isValidSSHHost("my-box"))
        XCTAssertTrue(RemoteClaudeConfigValidator.isValidSSHHost("user@10.0.0.2"))
        XCTAssertTrue(RemoteClaudeConfigValidator.isValidSSHHost("dev.internal"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidSSHHost("dev.internal:2222"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidSSHHost(""))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidSSHHost("-oProxyCommand=id"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidSSHHost("host; rm -rf /"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidSSHHost("host name"))

        XCTAssertTrue(RemoteClaudeConfigValidator.isValidScriptPath("~/.claude/scripts/read-trafficfloat-status.py"))
        XCTAssertTrue(RemoteClaudeConfigValidator.isValidScriptPath("/home/user/.claude/status.py"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidScriptPath(""))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidScriptPath("-c"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidScriptPath("/tmp/a && whoami"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidScriptPath("/home/../etc/passwd"))
        XCTAssertFalse(RemoteClaudeConfigValidator.isValidScriptPath("/tmp/$(id).py"))
    }

    func testParseLocalClaudeDirectoryReadsTimestampsAndSessionsWithoutCredentials() throws {
        let fm = FileManager.default
        let tmpHome = fm.temporaryDirectory.appendingPathComponent("tf-local-claude-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpHome) }

        XCTAssertNil(SeoulClaudeParser.parseLocalClaudeDirectory(home: tmpHome, now: Date()))

        let claudeDir = tmpHome.appendingPathComponent(".claude", isDirectory: true)
        let sessionsDir = claudeDir.appendingPathComponent("sessions", isDirectory: true)
        try fm.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let now = Date()
        let myPid = ProcessInfo.processInfo.processIdentifier
        let sessionJSON = """
        {"pid": \(myPid), "name": "local-project owner@example.test", "status": "working"}
        """
        try sessionJSON.write(to: sessionsDir.appendingPathComponent("live.json"), atomically: true, encoding: .utf8)

        let metaJSON = """
        {"oauthAccount": {"organizationType": "claude_pro", "emailAddress": "alice@example.test"}}
        """
        try metaJSON.write(to: tmpHome.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let todayMs = Int64(now.timeIntervalSince1970 * 1000)
        let yesterdayMs = Int64(now.addingTimeInterval(-2 * 86400).timeIntervalSince1970 * 1000)
        let history = """
        {"timestamp": \(todayMs), "display": "secret prompt text must be ignored"}
        {"timestamp": \(todayMs), "display": "unescaped "quote" text"}
        {"timestamp": \(yesterdayMs), "display": "old"}
        """
        var histData = Data(history.utf8)
        histData.append(contentsOf: [0xFF, 0xFE, 0x0A])
        histData.append(Data("{\"timestamp\": \(todayMs), \"display\": \"after invalid byte\"}\n".utf8))
        try histData.write(to: claudeDir.appendingPathComponent("history.jsonl"))

        let snap = try XCTUnwrap(SeoulClaudeParser.parseLocalClaudeDirectory(home: tmpHome, now: now))
        XCTAssertEqual(snap.card.plan, "Pro")
        XCTAssertEqual(snap.card.accountHint, "al…")
        XCTAssertEqual(snap.ambientState, "working")
        XCTAssertEqual(snap.activeThreads.count, 1)
        XCTAssertEqual(snap.activeThreads[0].title, "local-project ow…")
        XCTAssertFalse(snap.activeThreads[0].title.contains("@"))
        XCTAssertEqual(snap.todayUsage?.turns, 3)
        XCTAssertEqual(snap.todayModelUsage(now: now)?.source, "seoul")

        // Redaction + English mode (no CJK)
        let redactJSON = """
        {
          "plan": "team-admin@example.test",
          "windows": [{"name": "7 days owner@example.test", "usedPercent": 15}],
          "activeThreadList": [{"title": "", "state": "working", "model": "Opus"}]
        }
        """
        let redacted = try XCTUnwrap(SeoulClaudeParser.parse(Data(redactJSON.utf8), now: now, language: .en))
        XCTAssertFalse(redacted.card.plan.contains("@"))
        XCTAssertFalse(redacted.card.windows[0].name.contains("@"))
        XCTAssertEqual(redacted.activeThreads[0].title, "Claude session")

        let reasonJSON = """
        {"windows": [], "unavailableReason": "failed for user@example.test"}
        """
        let reasonSnap = try XCTUnwrap(SeoulClaudeParser.parse(Data(reasonJSON.utf8), now: now, language: .en))
        XCTAssertFalse((reasonSnap.card.unavailableReason ?? "").contains("@"))

        let emptyEn = try XCTUnwrap(SeoulClaudeParser.parse(Data("{\"windows\":[]}".utf8), now: now, language: .en))
        XCTAssertFalse(emptyEn.card.unavailableReason?.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) ?? false)
    }

    func testCountTodayTurnsIncrementalCursorHandlesAppendPartialLineTruncateAndDayRollover() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tf-hist-cursor-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let file = dir.appendingPathComponent("history.jsonl")
        let cal = Calendar.current
        let todayNoon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
        let ms = Int64(todayNoon.timeIntervalSince1970 * 1000)
        var cursor: LocalHistoryCursor? = nil

        // Missing file
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 0)
        XCTAssertNil(cursor)

        // Initial write with 2 complete lines
        let initial = "{\"timestamp\": \(ms)}\n{\"timestamp\": \(ms)}\n"
        try Data(initial.utf8).write(to: file)
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 2)
        let savedOffset = cursor?.offset

        // Unchanged file reuses cursor
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 2)
        XCTAssertEqual(cursor?.offset, savedOffset)

        // Append a partial line without trailing newline
        var handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"timestamp\": \(ms)}".utf8))
        try handle.close()
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 3)
        XCTAssertEqual(cursor?.offset, savedOffset, "partial line must not advance committed offset")

        // Finish partial line and append one more complete line (no double count)
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n{\"timestamp\": \(ms)}\n".utf8))
        try handle.close()
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 4)
        XCTAssertGreaterThan(cursor?.offset ?? 0, savedOffset ?? 0)

        // Truncate/replace resets cursor accurately
        try Data("{\"timestamp\": \(ms)}\n".utf8).write(to: file)
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: todayNoon, cursor: &cursor), 1)

        // Day rollover resets count to 0
        let tomorrow = cal.date(byAdding: .day, value: 1, to: todayNoon)!
        XCTAssertEqual(SeoulClaudeParser.countTodayTurns(historyURL: file, now: tomorrow, cursor: &cursor), 0)
    }
}
