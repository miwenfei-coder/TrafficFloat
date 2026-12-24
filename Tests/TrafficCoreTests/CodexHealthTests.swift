import Foundation
import XCTest
@testable import TrafficCore

final class CodexHealthTests: XCTestCase {
    private let acct1 = "alpha-acct@example.test"
    private let acct2 = "beta-acct@example.test"

    private var labels: [String: String] {
        [
            CodexHealthEvaluator.accountHash(acct1): "1 号",
            CodexHealthEvaluator.accountHash(acct2): "2 号",
        ]
    }

    func testDefaultHashLabelsAreEmptyAndCustomAliasesMaskEmails() {
        XCTAssertTrue(CodexHealthEvaluator.defaultAccountHashLabels.isEmpty)
        let custom = [CodexHealthEvaluator.accountHash("someone@example.test"): "Alias 1"]
        XCTAssertEqual(CodexHealthEvaluator.accountLabel(for: "someone@example.test", hashLabels: custom), "Alias 1")
        XCTAssertEqual(CodexHealthEvaluator.accountLabel(for: "someone@example.test", hashLabels: [:]), "so…")
        XCTAssertFalse(CodexHealthEvaluator.accountLabel(for: "someone@example.test", hashLabels: [:]).contains("@"))
    }

    func testParseCapsAndPoolOutputIgnoresSecrets() throws {
        let providersJSON = Data("""
        {
          "providers": [
            {
              "id": "codex",
              "key": "sk-must-not-be-used",
              "capCareful": true,
              "accountCaps": {"  \(acct1.uppercased()) ": 90},
              "accountWindowCaps": {"\(acct2)": {"7 days": 70}}
            }
          ]
        }
        """.utf8)
        let caps = CodexCapConfig.parse(providersJSON: providersJSON)
        XCTAssertTrue(caps.capCareful)
        XCTAssertEqual(caps.effectiveCap(for: acct1, window: "5 hours"), 90)
        XCTAssertEqual(caps.effectiveCap(for: acct2, window: "7 days"), 70)
        XCTAssertEqual(caps.effectiveCap(for: acct2, window: "5 hours"), 100)

        let cliOut = """
        1. on  \(acct1.uppercased()) · no cap: used to 100%
        2. off \(acct2) · capped on some windows
        stop at caps · off
        """
        let pool = CodexPoolStatus.parse(cliOutput: cliOut)
        XCTAssertNil(pool.readError)
        XCTAssertEqual(pool.onAccounts, [acct1])
        XCTAssertEqual(pool.offAccounts, [acct2])
    }

    func testParseQuotasSupportsGatewayCLILocalFileAndMicroseconds() throws {
        let now = try XCTUnwrap(CodexHealthEvaluator.parseTimestamp("2026-12-23T22:40:00.000000+08:00"))

        // 1. Gateway format with 6-digit fractional seconds and Image generation window
        let gatewayJSON = Data("""
        {
          "data": [
            {
              "provider": "codex",
              "plan": "pro",
              "user": "\(acct1)",
              "readAt": "2026-12-23T22:39:41.628729+08:00",
              "windows": [
                {"name": "Image generation", "used": 99},
                {"name": "7 days", "used": 41, "resetsAt": "2026-12-26T06:31:05.686391Z"}
              ]
            },
            {"provider": "factory", "user": "other@example.test", "windows": [{"name": "5 hours", "used": 10}]}
          ]
        }
        """.utf8)
        let fromGateway = CodexHealthEvaluator.parseQuotas(data: gatewayJSON, now: now)
        XCTAssertEqual(fromGateway.count, 1)
        let q1 = try XCTUnwrap(fromGateway[acct1])
        XCTAssertEqual(q1.plan, "pro")
        XCTAssertEqual(q1.windows.map(\.name), ["7 days"])
        XCTAssertEqual(q1.windows.first?.usedPercent, 41)
        XCTAssertEqual(q1.ageSeconds, 18.372, accuracy: 0.01)
        XCTAssertNotNil(q1.windows.first?.resetsAt)

        // 2. CLI array format with preamble line
        let cliData = Data("""
        note: refreshing cache
        [{"provider":"codex","user":"\(acct2)","readAt":"2026-12-23T22:39:50.123456+08:00","windows":[{"name":"7 days","used":85}]}]
        """.utf8)
        let fromCLI = CodexHealthEvaluator.parseQuotas(data: cliData, now: now)
        XCTAssertEqual(fromCLI[acct2]?.windows.first?.usedPercent, 85)

        // 3. Local quotas.json format
        let localJSON = Data("""
        {
          "codex/\(acct1)": {
            "at": "2026-12-23T22:39:30.500Z",
            "quota": {
              "plan": "pro",
              "readAt": "2026-12-23T22:39:30.500Z",
              "windows": [{"name": "7 days", "used": 42}, {"name": "Image generation", "used": 100}]
            }
          }
        }
        """.utf8)
        let fromLocal = CodexHealthEvaluator.parseQuotas(data: localJSON, now: now)
        XCTAssertEqual(fromLocal[acct1]?.windows.map(\.name), ["7 days"])
        XCTAssertEqual(fromLocal[acct1]?.windows.first?.usedPercent, 42)
    }

    func testPoolBlockedAllCasesAnd429SummaryWithoutEmailLeak() throws {
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let caps = CodexCapConfig(accountWindowCaps: [acct2: ["7 days": 70]], capCareful: true)

        // Case A: Enabled account hit cap + active 429
        let poolCapped = CodexPoolStatus(onAccounts: [acct2], offAccounts: [acct1])
        let qCapped = [
            acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(-10), ageSeconds: 10,
                                     windows: [QuotaWindow(name: "7 days", usedPercent: 85, resetsAt: nil)]),
            acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now.addingTimeInterval(-10), ageSeconds: 10,
                                     windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: nil)]),
        ]
        let active429 = CodexRecent429(active: true, count: 3, codexAgentCount: 1, magpieToolCount: 2,
                                       latest429: now.addingTimeInterval(-60), latest200: nil, lastError: "cap hit \(acct2)")
        let resA = CodexHealthEvaluator.evaluate(
            now: now, pool: poolCapped, quotasByUser: qCapped, caps: caps,
            recent429: active429, prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertTrue(resA.snapshot.poolBlocked)
        XCTAssertEqual(resA.snapshot.severity, .critical)
        XCTAssertEqual(resA.snapshot.menuBarBadge, "Codex 卡死")
        XCTAssertEqual(resA.snapshot.issues.map(\.kind), [.poolBlocked, .active429])
        XCTAssertEqual(resA.alerts.count, 1, "poolBlocked absorbs active429 popup to avoid duplicate banners")
        XCTAssertEqual(resA.alerts[0].kind, .poolBlocked)
        XCTAssertTrue(resA.alerts[0].detail.contains("2 号"))
        XCTAssertTrue(resA.alerts[0].detail.contains("85%"))
        XCTAssertTrue(resA.alerts[0].detail.contains("70%"))
        XCTAssertTrue(resA.alerts[0].detail.contains("3 次"))
        let encodedState = String(decoding: try JSONEncoder().encode(resA.state), as: UTF8.self)
        XCTAssertFalse(encodedState.contains("@"))
        XCTAssertFalse(resA.alerts[0].detail.contains("@"))

        // Case B: All accounts disabled
        let resB = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(onAccounts: [], offAccounts: [acct1, acct2]),
            quotasByUser: [:], caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertTrue(resB.snapshot.poolBlocked)
        XCTAssertEqual(resB.alerts.first?.kind, .poolBlocked)

        // Case C: Stale quota with capCareful=true blocks; capCareful=false allows
        let qStale = [
            acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now.addingTimeInterval(-1500), ageSeconds: 1500,
                                     windows: [QuotaWindow(name: "7 days", usedPercent: 40, resetsAt: nil)])
        ]
        let resC1 = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(onAccounts: [acct1]),
            quotasByUser: qStale, caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertTrue(resC1.snapshot.poolBlocked)
        XCTAssertEqual(resC1.snapshot.accounts.first?.status, .blockedUnreadable)

        let relaxedCaps = CodexCapConfig(capCareful: false)
        let resC2 = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(onAccounts: [acct1]),
            quotasByUser: qStale, caps: relaxedCaps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertFalse(resC2.snapshot.poolBlocked)
        XCTAssertEqual(resC2.snapshot.accounts.first?.status, .unreadableAllowed)

        // Case D: CLI pool read error
        let resD = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(readError: "timeout \(acct1)"),
            quotasByUser: [:], caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertTrue(resD.snapshot.poolBlocked)
        XCTAssertFalse((resD.snapshot.poolReadError ?? "").contains("@"))
    }

    func testRecent429IgnoresGoogleFallbackDeduplicatesAndRollsMidnight() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("codex-health-test-\(UUID().uuidString)")
        let routingDir = tmp.appendingPathComponent("routing", isDirectory: true)
        let usageFile = tmp.appendingPathComponent("usage.jsonl")
        try fm.createDirectory(at: routingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let now = try XCTUnwrap(CodexHealthEvaluator.parseTimestamp("2026-12-24T00:10:00+08:00"))
        let yesterdayFile = routingDir.appendingPathComponent("2026-12-23.jsonl")
        let todayFile = routingDir.appendingPathComponent("2026-12-24.jsonl")

        let yLines = [
            #"{"time":"2026-12-23T23:58:00+08:00","provider":"magpie","agent":"codex","model":"codex/gpt-6.3-astra","status":429,"error":"cap for user@example.test"}"#,
            #"{"time":"2026-12-23T23:58:01+08:00","provider":"google","agent":"magpie","model":"google/models/gemini-3-flash-preview","status":200}"#,
        ]
        try (yLines.joined(separator: "\n") + "\n").write(to: yesterdayFile, atomically: true, encoding: .utf8)

        let tLines = [
            #"{"time":"2026-12-24T00:02:00+08:00","provider":"magpie","agent":"magpie","model":"codex/gpt-6.3-astra","status":429,"error":"every account capped"}"#,
        ]
        try (tLines.joined(separator: "\n") + "\n").write(to: todayFile, atomically: true, encoding: .utf8)

        // Duplicate 00:02 429 in usage.jsonl must be deduplicated.
        let usageDup = #"{"t":"2026-12-24T00:02:00+08:00","provider":"","agent":"magpie","model":"codex/gpt-6.3-astra","status":429}"# + "\n"
        try usageDup.write(to: usageFile, atomically: true, encoding: .utf8)

        let r1 = CodexHealthEvaluator.scanRecent429(routingDir: routingDir, usageFile: usageFile, now: now, calendar: cal)
        XCTAssertTrue(r1.active)
        XCTAssertEqual(r1.count, 2)
        XCTAssertEqual(r1.codexAgentCount, 1)
        XCTAssertEqual(r1.magpieToolCount, 1)
        XCTAssertFalse(r1.lastError.contains("@"))

        // Healthy pool with active 429 triggers critical active_429 alert & "Codex 429" badge
        let poolHealthy = CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2])
        let qHealthy = [acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now.addingTimeInterval(-10), ageSeconds: 10,
                                                 windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: nil)])]
        let ev1 = CodexHealthEvaluator.evaluate(
            now: now, pool: poolHealthy, quotasByUser: qHealthy, caps: CodexCapConfig(),
            recent429: r1, prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertFalse(ev1.snapshot.poolBlocked)
        XCTAssertEqual(ev1.snapshot.severity, .critical)
        XCTAssertEqual(ev1.snapshot.menuBarBadge, "Codex 429")
        XCTAssertEqual(ev1.alerts.map(\.kind), [.active429])

        // Second check within 15 min suppresses duplicate active_429 alert
        let ev2 = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(300), pool: poolHealthy, quotasByUser: qHealthy, caps: CodexCapConfig(),
            recent429: r1, prevState: ev1.state, hashLabels: labels
        )
        XCTAssertTrue(ev2.alerts.isEmpty)

        // Newer provider=="codex" 200 clears active 429
        let usageRecovered = usageDup + #"{"t":"2026-12-24T00:05:00+08:00","provider":"codex","agent":"magpie","model":"gpt-6.3-astra","status":200}"# + "\n"
        try usageRecovered.write(to: usageFile, atomically: true, encoding: .utf8)
        let r2 = CodexHealthEvaluator.scanRecent429(routingDir: routingDir, usageFile: usageFile, now: now, calendar: cal)
        XCTAssertFalse(r2.active)
    }

    func testNearCapCooldownStepUpAndOpenAICardsExcludeDisabledAccounts() throws {
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let caps = CodexCapConfig(accountWindowCaps: [acct2: ["7 days": 70]], capCareful: true)

        // Capped acct2 at 61% alerts (bucket 60), 62% suppressed within 1h, 66% alerts again (bucket 65)
        let pool2 = CodexPoolStatus(onAccounts: [acct2], offAccounts: [acct1])
        let e1 = CodexHealthEvaluator.evaluate(
            now: now, pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now, ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 61, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertEqual(e1.snapshot.severity, .warning)
        XCTAssertEqual(e1.snapshot.menuBarBadge, "Codex 61%")
        XCTAssertEqual(e1.alerts.map(\.kind), [.nearCap])

        let e2 = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(600), pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(600), ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 62, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: e1.state, hashLabels: labels
        )
        XCTAssertTrue(e2.alerts.isEmpty)

        let e3 = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(700), pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(700), ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 66, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: e2.state, hashLabels: labels
        )
        XCTAssertEqual(e3.alerts.map(\.kind), [.nearCap])

        // Uncapped acct1 at 82% warns at 80% line; at 41% produces 0 alerts
        let pool1 = CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2])
        let qDisabledNewer = [
            acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now.addingTimeInterval(-10), ageSeconds: 10,
                                     windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: nil)]),
            acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(-1), ageSeconds: 1,
                                     windows: [QuotaWindow(name: "7 days", usedPercent: 85, resetsAt: nil)]),
        ]
        let healthy = CodexHealthEvaluator.evaluate(
            now: now, pool: pool1, quotasByUser: qDisabledNewer, caps: caps,
            recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertEqual(healthy.snapshot.severity, .healthy)
        XCTAssertNil(healthy.snapshot.menuBarBadge)
        XCTAssertTrue(healthy.alerts.isEmpty)

        // OpenAI QuotaCard strictly reflects enabled 1 号 (41%), ignoring closed 2 号 (85%) even though 2 号 is newer.
        let cards = CodexHealthEvaluator.openAIQuotaCards(from: healthy.snapshot)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].title, "OpenAI")
        XCTAssertEqual(cards[0].accountHint, "1 号")
        XCTAssertNil(cards[0].accountNumber)
        XCTAssertEqual(cards[0].windows.first?.usedPercent, 41)
        XCTAssertFalse(cards[0].id.contains("@"))

        // Two enabled accounts -> numbered OpenAI (1 号) / OpenAI (2 号)
        let bothOn = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(onAccounts: [acct1, acct2]), quotasByUser: qDisabledNewer,
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        let multiCards = CodexHealthEvaluator.openAIQuotaCards(from: bothOn.snapshot)
        XCTAssertEqual(multiCards.map(\.title), ["OpenAI (1 号)", "OpenAI (2 号)"])
        XCTAssertEqual(multiCards.map(\.accountNumber), [1, 2])
        XCTAssertEqual(multiCards.map(\.accountHint), ["1 号", "2 号"])

        // Uncapped acct1 at 82% warns
        let warn82 = CodexHealthEvaluator.evaluate(
            now: now, pool: pool1,
            quotasByUser: [acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now, ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 82, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertEqual(warn82.snapshot.severity, .warning)
        XCTAssertTrue(warn82.alerts[0].detail.contains("1 号"))
        XCTAssertTrue(warn82.alerts[0].detail.contains("80%"))

        // Zero enabled accounts -> unavailable card
        let zeroOn = CodexHealthEvaluator.evaluate(
            now: now, pool: CodexPoolStatus(onAccounts: [], offAccounts: [acct1, acct2]),
            quotasByUser: qDisabledNewer, caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        let zeroCards = CodexHealthEvaluator.openAIQuotaCards(from: zeroOn.snapshot)
        XCTAssertEqual(zeroCards.count, 1)
        XCTAssertNotNil(zeroCards[0].unavailableReason)

        // Pool blocked recovery clears cooldown so subsequent outage alerts immediately
        let out1 = CodexHealthEvaluator.evaluate(
            now: now, pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now, ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 75, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels
        )
        XCTAssertEqual(out1.alerts.count, 1)
        let outCooldown = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(300), pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(300), ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 75, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: out1.state, hashLabels: labels
        )
        XCTAssertTrue(outCooldown.alerts.isEmpty)
        let recovered = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(400), pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(400), ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 50, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: outCooldown.state, hashLabels: labels
        )
        XCTAssertNil(recovered.state.poolBlockedAt)
        let outAgain = CodexHealthEvaluator.evaluate(
            now: now.addingTimeInterval(450), pool: pool2,
            quotasByUser: [acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now.addingTimeInterval(450), ageSeconds: 0,
                                                    windows: [QuotaWindow(name: "7 days", usedPercent: 75, resetsAt: nil)])],
            caps: caps, recent429: CodexRecent429(), prevState: recovered.state, hashLabels: labels
        )
        XCTAssertEqual(outAgain.alerts.map(\.kind), [.poolBlocked])
    }

    func testMergeQuotasFreshnessAndUnmappedLabelAvoidsCollision() {
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let staleAcct1 = CodexAccountQuota(
            user: acct1, plan: "pro", readAt: now.addingTimeInterval(-1800), ageSeconds: 1800,
            windows: [QuotaWindow(name: "7 days", usedPercent: 50, resetsAt: nil)]
        )
        let freshAcct1 = CodexAccountQuota(
            user: acct1, plan: "pro", readAt: now.addingTimeInterval(-30), ageSeconds: 30,
            windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: nil)]
        )
        let emptyAcct2 = CodexAccountQuota(
            user: acct2, plan: "pro", readAt: now.addingTimeInterval(-5), ageSeconds: 5,
            windows: []
        )
        let validAcct2 = CodexAccountQuota(
            user: acct2, plan: "pro", readAt: now.addingTimeInterval(-120), ageSeconds: 120,
            windows: [QuotaWindow(name: "7 days", usedPercent: 60, resetsAt: nil)]
        )

        XCTAssertTrue(CodexHealthEvaluator.needsFresherQuotas(for: [acct1], quotasByUser: [acct1: staleAcct1]))
        XCTAssertTrue(CodexHealthEvaluator.needsFresherQuotas(for: [acct2], quotasByUser: [acct2: emptyAcct2]))

        let merged = CodexHealthEvaluator.mergeQuotas(
            [acct1: staleAcct1, acct2: emptyAcct2],
            with: [acct1: freshAcct1, acct2: validAcct2]
        )
        XCTAssertEqual(merged[acct1]?.windows.first?.usedPercent, 41)
        XCTAssertEqual(merged[acct2]?.windows.first?.usedPercent, 60)
        XCTAssertFalse(CodexHealthEvaluator.needsFresherQuotas(for: [acct1, acct2], quotasByUser: merged))

        // Older incoming reading must NOT overwrite a fresher valid reading
        let keptFresher = CodexHealthEvaluator.mergeQuotas([acct1: freshAcct1], with: [acct1: staleAcct1])
        XCTAssertEqual(keptFresher[acct1]?.windows.first?.usedPercent, 41)

        // Unmapped account gets "3 号" instead of colliding with mapped "1 号" / "2 号"
        let third = "gamma-acct@example.test"
        let res = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [third], offAccounts: [acct2]),
            quotasByUser: [
                third: CodexAccountQuota(user: third, plan: "pro", readAt: now, ageSeconds: 0,
                                         windows: [QuotaWindow(name: "7 days", usedPercent: 10, resetsAt: nil)])
            ],
            caps: CodexCapConfig(),
            recent429: CodexRecent429(),
            prevState: CodexAlertState(),
            hashLabels: labels
        )
        XCTAssertEqual(res.snapshot.onLabels, ["3 号"])
        XCTAssertEqual(res.snapshot.offLabels, ["2 号"])
        XCTAssertFalse(res.snapshot.accounts.map(\.label).joined().contains("@"))
    }

    func testWakeGraceSuppressesStaleAndPoolReadErrors() {
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let caps = CodexCapConfig(accountCaps: [:], accountWindowCaps: [acct2: ["7 days": 70]], capCareful: true)
        let pool1 = CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2])
        let staleQ = [
            acct1: CodexAccountQuota(
                user: acct1, plan: "pro", readAt: now.addingTimeInterval(-1800), ageSeconds: 1800,
                windows: [QuotaWindow(name: "7 days", usedPercent: 42, resetsAt: nil)]
            )
        ]
        var prior = CodexAlertState()
        prior.poolBlockedAt = now.addingTimeInterval(-120).timeIntervalSince1970
        let nearKey = "\(CodexHealthEvaluator.accountHash(acct1))|7 days"
        let nearRecord = CodexNearCapRecord(at: now.addingTimeInterval(-60).timeIntervalSince1970, bucket: 80)
        prior.nearCap[nearKey] = nearRecord

        let staleGrace = CodexHealthEvaluator.evaluate(
            now: now, pool: pool1, quotasByUser: staleQ, caps: caps,
            recent429: CodexRecent429(), prevState: prior, hashLabels: labels,
            suppressTransientUnreadable: true
        )
        XCTAssertFalse(staleGrace.snapshot.poolBlocked)
        XCTAssertEqual(staleGrace.snapshot.severity, .healthy)
        XCTAssertTrue(staleGrace.alerts.isEmpty)
        XCTAssertEqual(staleGrace.snapshot.accounts.first?.status, .warmingUp)
        XCTAssertEqual(staleGrace.state.poolBlockedAt, prior.poolBlockedAt)
        XCTAssertEqual(staleGrace.state.nearCap[nearKey], nearRecord)

        let missingGrace = CodexHealthEvaluator.evaluate(
            now: now, pool: pool1, quotasByUser: [:], caps: caps,
            recent429: CodexRecent429(), prevState: CodexAlertState(), hashLabels: labels,
            suppressTransientUnreadable: true
        )
        XCTAssertFalse(missingGrace.snapshot.poolBlocked)
        XCTAssertTrue(missingGrace.alerts.isEmpty)
        let missingCard = CodexHealthEvaluator.openAIQuotaCards(from: missingGrace.snapshot)
        XCTAssertEqual(missingCard.first?.unavailableReason, "1 号刚唤醒，等待刷新")

        let readErrPool = CodexPoolStatus(readError: "timeout")
        let errGrace = CodexHealthEvaluator.evaluate(
            now: now, pool: readErrPool, quotasByUser: [:], caps: caps,
            recent429: CodexRecent429(), prevState: prior, hashLabels: labels,
            suppressTransientUnreadable: true
        )
        XCTAssertFalse(errGrace.snapshot.poolBlocked)
        XCTAssertTrue(errGrace.alerts.isEmpty)
        XCTAssertEqual(errGrace.state.poolBlockedAt, prior.poolBlockedAt)
        XCTAssertEqual(errGrace.state.nearCap[nearKey], nearRecord)
        let errCard = CodexHealthEvaluator.openAIQuotaCards(from: errGrace.snapshot)
        XCTAssertEqual(errCard.first?.unavailableReason, "刚唤醒，等待读取账号池")
    }

    func testWakeGraceStillAlertsOnHardCapAllOffAndActive429() {
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let caps = CodexCapConfig(accountCaps: [:], accountWindowCaps: [acct2: ["7 days": 70]], capCareful: true)
        // (a) Fresh quota hit cap
        let capped = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [acct2], offAccounts: [acct1]),
            quotasByUser: [
                acct2: CodexAccountQuota(
                    user: acct2, plan: "pro", readAt: now, ageSeconds: 10,
                    windows: [QuotaWindow(name: "7 days", usedPercent: 72, resetsAt: nil)]
                )
            ],
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(),
            hashLabels: labels, suppressTransientUnreadable: true
        )
        XCTAssertTrue(capped.snapshot.poolBlocked)
        XCTAssertEqual(capped.alerts.map(\.kind), [.poolBlocked])

        // (b) All accounts off with no readError
        let allOff = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [], offAccounts: [acct1, acct2]),
            quotasByUser: [:],
            caps: caps, recent429: CodexRecent429(), prevState: CodexAlertState(),
            hashLabels: labels, suppressTransientUnreadable: true
        )
        XCTAssertTrue(allOff.snapshot.poolBlocked)
        XCTAssertEqual(allOff.alerts.map(\.kind), [.poolBlocked])

        // (c) Active unrecovered 429 even while quota is stale during grace
        let active429 = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2]),
            quotasByUser: [:],
            caps: caps,
            recent429: CodexRecent429(active: true, count: 2, codexAgentCount: 1, magpieToolCount: 1, latest429: now),
            prevState: CodexAlertState(), hashLabels: labels, suppressTransientUnreadable: true
        )
        XCTAssertFalse(active429.snapshot.poolBlocked)
        XCTAssertEqual(active429.snapshot.severity, .critical)
        XCTAssertEqual(active429.alerts.map(\.kind), [.active429])
    }

    func testEnglishModeOutputsZeroCJKCharacters() {
        func hasCJK(_ s: String) -> Bool {
            s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
        let now = Date(timeIntervalSince1970: 1_798_036_800)
        let caps = CodexCapConfig(accountCaps: [:], accountWindowCaps: [acct2: ["7 days": 70]], capCareful: true)

        let blocked = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [acct2], offAccounts: [acct1]),
            quotasByUser: [
                acct2: CodexAccountQuota(user: acct2, plan: "pro", readAt: now, ageSeconds: 10,
                                         windows: [QuotaWindow(name: "7 days", usedPercent: 75, resetsAt: nil)])
            ],
            caps: caps,
            recent429: CodexRecent429(active: true, count: 2, codexAgentCount: 1, magpieToolCount: 1, latest429: now),
            prevState: CodexAlertState(),
            hashLabels: [:],
            language: .en
        )
        let near = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [acct1]),
            quotasByUser: [
                acct1: CodexAccountQuota(user: acct1, plan: "pro", readAt: now, ageSeconds: 10,
                                         windows: [QuotaWindow(name: "7 days", usedPercent: 85, resetsAt: nil)])
            ],
            caps: caps,
            recent429: CodexRecent429(),
            prevState: CodexAlertState(),
            hashLabels: [:],
            language: .en
        )
        let warming = CodexHealthEvaluator.evaluate(
            now: now,
            pool: CodexPoolStatus(onAccounts: [acct1]),
            quotasByUser: [:],
            caps: caps,
            recent429: CodexRecent429(),
            prevState: CodexAlertState(),
            hashLabels: [:],
            suppressTransientUnreadable: true,
            language: .en
        )
        for res in [blocked, near, warming] {
            for acct in res.snapshot.accounts { XCTAssertFalse(hasCJK(acct.label), acct.label) }
            for issue in res.snapshot.issues {
                XCTAssertFalse(hasCJK(issue.title), issue.title)
                XCTAssertFalse(hasCJK(issue.detail), issue.detail)
            }
            for alert in res.alerts {
                XCTAssertFalse(hasCJK(alert.title), alert.title)
                XCTAssertFalse(hasCJK(alert.detail), alert.detail)
            }
            for card in CodexHealthEvaluator.openAIQuotaCards(from: res.snapshot, language: .en) {
                if let r = card.unavailableReason { XCTAssertFalse(hasCJK(r), r) }
            }
        }
        XCTAssertEqual(blocked.snapshot.onLabels, ["Account 1"])
    }
}
