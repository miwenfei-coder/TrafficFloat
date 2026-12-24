import Foundation
import XCTest
@testable import TrafficCore

final class TrafficCoreTests: XCTestCase {
    private let mib = UInt64(1024 * 1024)
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        return c
    }

    private func counters(_ up: UInt64, _ down: UInt64 = 0) -> [String: Counters] {
        ["en0": Counters(upload: up, download: down)]
    }

    private func local(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Double {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!.timeIntervalSince1970
    }

    private func tick(_ s: MonitorState, _ at: Double, up: UInt64, down: UInt64 = 0, boot: String = "b",
                      idle: Double = 0) -> Evaluation {
        MonitorEngine.evaluate(s, counters: counters(up, down), boot: boot, now: at,
                               thresholds: .default, calendar: calendar, idleSeconds: idle)
    }

    func testParsesOnlyPhysicalLinkRows() {
        let text = """
        Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll
        lo0 16384 <Link#1> 1 0 999999 1 0 999999 0
        en0 1500 <Link#16> aa:bb 1 0 20 1 0 30 0
        en0 1500 192.168.1 192.168.1.2 1 0 20 1 0 30 0
        utun0 1500 <Link#20> 1 0 999999 1 0 999999 0
        bridge0 1500 <Link#21> aa 1 0 888 1 0 888 0
        en5* 1500 <Link#22> aa 1 0 5 1 0 6 0
        """
        XCTAssertEqual(NetstatParser.counters(from: text), ["en0": Counters(upload: 30, download: 20), "en5": Counters(upload: 6, download: 5)])
    }

    func testFirstSampleDoesNotCountStartupHistory() {
        let r = tick(MonitorState(), local(15, 10), up: 900 * 1024 * mib)
        XCTAssertTrue(r.state.baseline)
        XCTAssertEqual(r.state.todayUpload, 0)
        XCTAssertTrue(r.events.isEmpty)
    }

    func testSustainedUploadWarnsThenPausesAndRecordsEvents() {
        var s = tick(MonitorState(), local(15, 12), up: 0).state
        var kinds: [AlertEvent.Kind] = []
        for i in 1...45 {
            let r = tick(s, local(15, 12) + Double(i * 15), up: UInt64(i * 15) * 6 * mib)
            s = r.state
            kinds += r.events.map(\.kind)
        }
        XCTAssertTrue(kinds.contains(.warning))
        XCTAssertTrue(kinds.contains(.pause))
        XCTAssertEqual(s.protection, .paused)
        XCTAssertEqual(s.pausedBy, .upload)
    }

    func testBriefSpikeDoesNotPause() {
        var s = tick(MonitorState(), local(15, 12), up: 0).state
        var up: UInt64 = 0
        for i in 1...6 {
            up += 90 * mib
            s = tick(s, local(15, 12) + Double(i * 15), up: up).state
        }
        for i in 7...40 {
            s = tick(s, local(15, 12) + Double(i * 15), up: up).state
        }
        XCTAssertNotEqual(s.protection, .paused)
        XCTAssertTrue(s.anomalySince.isEmpty)
    }

    func testWarningRecoversWithoutPause() {
        var s = tick(MonitorState(), local(15, 12), up: 0).state
        var up: UInt64 = 0
        var events: [AlertEvent] = []
        for i in 1...12 {
            up += 90 * mib
            let r = tick(s, local(15, 12) + Double(i * 15), up: up)
            s = r.state; events += r.events
        }
        XCTAssertEqual(s.protection, .warning)
        for i in 13...60 {
            let r = tick(s, local(15, 12) + Double(i * 15), up: up)
            s = r.state; events += r.events
        }
        XCTAssertEqual(s.protection, .monitoring)
        XCTAssertTrue(events.contains { $0.kind == .recovered })
        XCTAssertFalse(events.contains { $0.kind == .pause })
    }

    func testTemporaryAllowanceSuppressesAndExpires() {
        var s = tick(MonitorState(), local(15, 12), up: 0).state
        s = MonitorEngine.allow(s, now: local(15, 12), minutes: 30)
        for i in 1...100 {
            s = tick(s, local(15, 12) + Double(i * 15), up: UInt64(i * 15) * 6 * mib).state
        }
        XCTAssertEqual(s.protection, .allowed)
        s = tick(s, local(15, 12, 31), up: 100000 * mib).state
        XCTAssertNotEqual(s.protection, .allowed)
    }

    func testRecoveryAfterManualReleaseRestartsObservation() {
        var s = MonitorState()
        s.protection = .paused
        s.pausedBy = .upload
        let released = MonitorEngine.resumeAfterManualRelease(s)
        XCTAssertEqual(released.protection, .monitoring)
        XCTAssertNil(released.pausedBy)
    }

    func testCounterResetBootGapAndMidnightAreVisible() {
        var s = tick(MonitorState(), local(15, 23, 59) + 55, up: 100 * mib).state
        let r = tick(s, local(16, 0) + 5, up: 160 * mib)
        s = r.state
        XCTAssertEqual(s.todayDate, "2026-11-16")
        XCTAssertEqual(s.todayUpload, 30 * mib)
        s = tick(s, local(16, 0) + 20, up: 1).state
        XCTAssertEqual(s.resetInterfaces, ["en0"])
        XCTAssertTrue(s.coverageGap)
        s = tick(s, local(16, 0) + 35, up: 10 * mib, boot: "new").state
        XCTAssertTrue(s.baseline)
        s = tick(s, local(16, 3), up: 2000 * mib, boot: "new").state
        XCTAssertTrue(s.coverageGap)
        XCTAssertTrue(s.samples.isEmpty)
    }

    func testNightIdleHasLowerUploadLimit() {
        var s = tick(MonitorState(), local(15, 2), up: 0, idle: 3600).state
        var kinds: [AlertEvent.Kind] = []
        for i in 1...12 {
            let r = tick(s, local(15, 2) + Double(i * 15), up: UInt64(Double(i * 15) * 0.7 * Double(mib)), idle: 3600)
            s = r.state; kinds += r.events.map(\.kind)
        }
        XCTAssertTrue(kinds.contains(.warning))
        var daytime = tick(MonitorState(), local(15, 14), up: 0, idle: 3600).state
        var dayKinds: [AlertEvent.Kind] = []
        for i in 1...12 {
            let r = tick(daytime, local(15, 14) + Double(i * 15), up: UInt64(Double(i * 15) * 0.7 * Double(mib)), idle: 3600)
            daytime = r.state; dayKinds += r.events.map(\.kind)
        }
        XCTAssertFalse(dayKinds.contains(.warning))
    }

    func testLastNightScaleUploadWarnsAndCanPause() {
        var s = tick(MonitorState(), local(15, 3), up: 0, idle: 3600).state
        var kinds: [AlertEvent.Kind] = []
        for i in 1...45 {
            let r = tick(s, local(15, 3) + Double(i * 15), up: UInt64(Double(i * 15) * 1.7 * Double(mib)), idle: 3600)
            s = r.state; kinds += r.events.map(\.kind)
        }
        XCTAssertTrue(kinds.contains(.warning))
        XCTAssertTrue(kinds.contains(.pause))
    }

    func testCooldownLimitsNotificationButStillTracksState() {
        var s = tick(MonitorState(), local(15, 12), up: 0).state
        var notifications = 0
        for i in 1...80 {
            let r = tick(s, local(15, 12) + Double(i * 15), up: UInt64(i * 15) * 6 * mib)
            s = r.state; notifications += r.events.filter { $0.kind == .warning && $0.notify }.count
        }
        XCTAssertEqual(notifications, 1)
        XCTAssertEqual(s.protection, .paused)
    }

    func testNettopCandidateSelectionIsConservative() {
        let text = """
        ,bytes_in,bytes_out,
        node.1,1,2,
        ,bytes_in,bytes_out,
        language_server.65697,10,800000,
        FlClashCore.97853,900000,800000,
        Google Chrome H.33453,1,30000,
        """
        let rows = NettopParser.lastSample(from: text)
        XCTAssertEqual(PausePolicy.candidate(rows)?.pid, 65697)
        XCTAssertNil(PausePolicy.candidate([ProcessTraffic(name: "FlClashCore", pid: 1, bytesOut: 900000, bytesIn: 1)]))
        XCTAssertNil(PausePolicy.candidate([ProcessTraffic(name: "DoubaoIme", pid: 9, bytesOut: 900000, bytesIn: 1)]))
        XCTAssertEqual(PausePolicy.candidate([ProcessTraffic(name: "dl_worker", pid: 42, bytesOut: 100, bytesIn: 900000)],
                                             direction: .download)?.pid, 42)
        XCTAssertNil(PausePolicy.candidate([ProcessTraffic(name: "a", pid: 2, bytesOut: 500000, bytesIn: 0),
                                            ProcessTraffic(name: "b", pid: 3, bytesOut: 500000, bytesIn: 0)]))
    }

    func testPlanUsageParsesOnlyDisplayFields() {
        let json = #"{"planCode":"gold","todayUsed":"64.9 GiB","totalUsed":"364.5 GiB","totalTraffic":"400 GiB","usageProgress":0.91125,"remaining":"35.5 GiB","balance":"9.99","expireTime":"2026-11-27T23:30:01.000Z"}"#
        let u = PlanUsage.parse(json)
        XCTAssertEqual(u?.totalUsed, "364.5 GiB")
        XCTAssertEqual(u?.remaining, "35.5 GiB")
        XCTAssertEqual(u?.todayUsed, "64.9 GiB")
        XCTAssertEqual(u?.progress ?? 0, 0.91125, accuracy: 0.0001)
        XCTAssertNil(PlanUsage.parse("not json"))
        XCTAssertNil(PlanUsage.parse(#"{"planCode":"x"}"#))
    }

    func testModelUsageAggregatesTodayOnlyAndSkipsBadLines() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 18))!
        let lines = [
            #"{"t":"2026-11-15T10:00:00.000+09:00","model":"a","in":10,"out":5,"up_bytes":1000,"down_bytes":200,"status":200}"#,
            #"{"t":"2026-11-15T11:00:00+09:00","model":"a","in":1,"out":1,"up_bytes":500,"status":502}"#,
            #"{"t":"2026-11-14T23:59:00.000+09:00","model":"a","in":999,"out":999,"up_bytes":9999,"status":200}"#,
            #"{"t":"2026-11-15T12:00:00.000+09:00","model":"b","in":0,"out":0,"up_bytes":9000,"status":200}"#,
            "garbage", #"{"t":"bad","model":"a"}"#, #"{"model":"a"}"#,
        ]
        let r = ModelUsageAggregator.today(lines: lines, now: now, calendar: cal)
        XCTAssertEqual(r.map(\.model), ["b", "a"])
        XCTAssertEqual(r[1].requests, 2)
        XCTAssertEqual(r[1].inputTokens, 11)
        XCTAssertEqual(r[1].upBytes, 1500)
        XCTAssertEqual(r[1].errors, 1)
    }

    func testQuotaCardsUsePercentagesPoolsAndShowMissingProviders() {
        let quotas = #"""
        {"codex/a@b.c":{"at":"2026-11-15T18:24:22+09:00","quota":{"plan":"prolite","user":"a@b.c","readAt":"2026-11-15T18:24:22+09:00",
          "windows":[{"name":"7 days","used":65,"resetsAt":"2026-11-18T18:52:06+09:00"}]}},
         "antigravity/a@b.c":{"at":"2026-11-15T18:24:22+09:00","quota":{"plan":"Ultra","readAt":"2026-11-15T18:24:22+09:00",
          "windows":[{"name":"5 hours","used":48,"pool":"Claude & GPT","family":""}]}},
         "agy-cli/a@b.c":{"at":"2026-11-14T13:10:33+09:00","quota":{"plan":"Ultra","readAt":"2026-11-14T13:10:33+09:00",
          "windows":[{"name":"Gemini 3 Flash","used":11.7,"pool":"Gemini","family":"Gemini"},
                     {"name":"5 hours","used":11.7,"pool":"Gemini","family":""},
                     {"name":"7 days","used":0,"pool":"Claude & GPT"}]}}}
        """#
        let history = #"""
        {"factory|a@b.c":{"7 days":[{"at":"2026-11-15T08:00:00Z","left":80},{"at":"2026-11-15T09:25:54Z","left":69,"resetsAt":"2026-11-22T02:46:14Z"}],
                          "5 hours":[{"at":"2026-11-15T09:25:54Z","left":35}]},
         "antigravity|a@b.c":{"Claude & GPT · 5 hours":[{"at":"2026-11-15T09:25:54Z","left":52}]},
         "codex|a@b.c":{"7 days":[{"at":"2026-11-15T09:00:00Z","left":1}]}}
        """#
        let cards = QuotaParser.cards(quotas: Data(quotas.utf8), history: Data(history.utf8))
        XCTAssertEqual(cards.map(\.provider), ["factory", "codex", "agy-cli", "claude"])
        let factory = cards[0]
        XCTAssertEqual(factory.windows.first { $0.name == "7 days" }?.usedPercent, 31)
        XCTAssertEqual(factory.windows.first { $0.name == "5 hours" }?.usedPercent, 65)
        XCTAssertEqual(cards[1].windows.first?.usedPercent, 65, "live quota must win over history")
        XCTAssertEqual(cards[1].plan, "prolite")
        XCTAssertEqual(cards[2].windows.map(\.name), ["Gemini · 5 hours", "Claude & GPT · 7 days"])
        XCTAssertTrue(cards[2].isStale(now: cards[1].readAt!, maxAge: 6 * 3600))
        XCTAssertNotNil(cards[3].unavailableReason)
        XCTAssertTrue(cards[3].windows.isEmpty)

        // Real Magpie Claude Code sign-in uses "claude/<email>" in quotas.json and "claude|<email>" in quota-history.json.
        let claudeQuotas = #"""
        {"claude/u@example.com":{"at":"2026-11-16T15:50:40+09:00","quota":{"plan":"pro","readAt":"2026-11-16T15:50:40+09:00",
          "windows":[{"name":"5 hours","used":4,"resetsAt":"2026-11-16T20:29:00+09:00"},
                     {"name":"7 days","used":1,"resetsAt":"2026-11-16T21:59:00+09:00"}]}}}
        """#
        let claudeCards = QuotaParser.cards(quotas: Data(claudeQuotas.utf8), history: nil)
        let claudeCard = claudeCards[3]
        XCTAssertEqual(claudeCard.provider, "claude")
        XCTAssertEqual(claudeCard.title, "Claude Code")
        XCTAssertEqual(claudeCard.plan, "pro")
        XCTAssertEqual(claudeCard.tightest?.usedPercent, 4)
        let mini = MiniSummary.items(plan: nil, quotas: claudeCards, now: claudeCard.readAt!, maxAge: 6 * 3600)
        XCTAssertEqual(mini.first { $0.id == "claude" }?.label, "Claude")
        XCTAssertEqual(mini.first { $0.id == "claude" }?.percentText, "4%")

        // Also cover "claude|..." in quota-history.json and legacy "claude-code/..." compatibility.
        let claudeHistory = #"""
        {"claude|u@example.com":{"5 hours":[{"at":"2026-11-16T07:00:00Z","left":93,"resetsAt":"2026-11-16T11:29:00Z"}]}}
        """#
        let fromHistory = QuotaParser.cards(quotas: nil, history: Data(claudeHistory.utf8))[3]
        XCTAssertEqual(fromHistory.provider, "claude")
        XCTAssertEqual(fromHistory.tightest?.usedPercent, 7)

        let legacyQuotas = #"""
        {"claude-code/u@example.com":{"at":"2026-11-16T16:00:00+09:00","quota":{"plan":"pro","readAt":"2026-11-16T16:00:00+09:00",
          "windows":[{"name":"5 hours","used":12}]}}}
        """#
        let fromLegacy = QuotaParser.cards(quotas: Data(legacyQuotas.utf8), history: nil)[3]
        XCTAssertEqual(fromLegacy.provider, "claude")
        XCTAssertEqual(fromLegacy.tightest?.usedPercent, 12)
        XCTAssertTrue(QuotaParser.cards(quotas: Data("bad".utf8), history: nil).allSatisfy { $0.windows.isEmpty })
    }

    func testActiveQuotaPicksTightestFreshWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = QuotaCard(provider: "codex", title: "Codex", plan: "", readAt: now.addingTimeInterval(-600),
                              windows: [QuotaWindow(name: "7 days", usedPercent: 30, resetsAt: nil),
                                        QuotaWindow(name: "5 hours", usedPercent: 82, resetsAt: nil)], unavailableReason: nil)
        XCTAssertTrue(fresh.isActive(now: now, maxAge: 6 * 3600))
        XCTAssertEqual(fresh.tightest?.name, "5 hours")
        var old = fresh; old.readAt = now.addingTimeInterval(-2 * 86400)
        XCTAssertFalse(old.isActive(now: now, maxAge: 6 * 3600))
        let empty = QuotaCard(provider: "claude", title: "Claude Code", plan: "", readAt: nil, windows: [], unavailableReason: "无")
        XCTAssertFalse(empty.isActive(now: now, maxAge: 6 * 3600))
        XCTAssertNil(empty.tightest)
    }

    func testFixedFormatNeverExceedsWidestSample() {
        let probes: [Double] = [0, 1, 999, 1023, 1024, 10_239, 102_399, 1_048_575, 1_048_576, 1_073_741_823,
                                1_073_741_824, 1_099_511_627_775, 1_099_511_627_776 * 900]
        for v in probes {
            let b = FixedFormat.bytes(UInt64(v))
            let r = FixedFormat.rate(v)
            XCTAssertLessThanOrEqual(b.count, FixedFormat.widestBytes.count, b)
            XCTAssertLessThanOrEqual(r.count, FixedFormat.widestRate.count, r)
            XCTAssertFalse(b.contains(","), b)
        }
        XCTAssertEqual(FixedFormat.bytes(0), "0 B")
        XCTAssertEqual(FixedFormat.bytes(1_048_575), "1023 KiB")
        XCTAssertEqual(FixedFormat.rate(1_536), "1.5 KiB/s")
        XCTAssertEqual(FixedFormat.bytes(393_000_000_000), "366 GiB")
    }

    func testQuotaAlertTrackerSeedsPerSourceAndHandlesMissedReset() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset1 = now.addingTimeInterval(3600)
        let plan91 = PlanUsage(plan: "p", todayUsed: "1 GiB", totalUsed: "333 GiB", totalTraffic: "366 GiB",
                               remaining: "33 GiB", progress: 0.91, expire: "2026-12-01")
        let codex65 = QuotaCard(provider: "codex", title: "Codex", plan: "", readAt: now.addingTimeInterval(-60),
                                windows: [QuotaWindow(name: "7 days", usedPercent: 65, resetsAt: reset1)], unavailableReason: nil)
        let staleHigh = QuotaCard(provider: "antigravity", title: "Antigravity", plan: "", readAt: now.addingTimeInterval(-30 * 3600),
                                  windows: [QuotaWindow(name: "5 hours", usedPercent: 99, resetsAt: nil)], unavailableReason: nil)

        // 1. First poll with plan == nil and stale antigravity: codex65 is baselined at tier 0; missing sources are NOT marked seeded yet.
        let r0 = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: nil, quotas: [codex65, staleHigh],
                                            now: now, resetFormatter: { _ in "" })
        XCTAssertTrue(r0.alerts.isEmpty)
        XCTAssertEqual(r0.state.items["quota|codex|7 days"]?.tier, 0)
        XCTAssertNil(r0.state.items["plan"])
        XCTAssertNil(r0.state.items["quota|antigravity|5 hours"])

        // 2. Plan later becomes readable at 91% -> first valid observation for plan seeds tier 90 without false popup.
        let r1 = QuotaAlertTracker.evaluate(state: r0.state, plan: plan91, quotas: [codex65, staleHigh],
                                            now: now, resetFormatter: { _ in "重置" })
        XCTAssertTrue(r1.alerts.isEmpty)
        XCTAssertEqual(r1.state.items["plan"]?.tier, 90)

        // 3. Jitter down to 89% keeps hysteresis at 90; returning to 91% does not re-alert.
        var plan89 = plan91; plan89.progress = 0.89
        let r2 = QuotaAlertTracker.evaluate(state: r1.state, plan: plan89, quotas: [codex65], now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(r2.state.items["plan"]?.tier, 90)
        let r3 = QuotaAlertTracker.evaluate(state: r2.state, plan: plan91, quotas: [codex65], now: now, resetFormatter: { _ in "" })
        XCTAssertTrue(r3.alerts.isEmpty)

        // 4. Plan crosses 95% (severe) and Codex (already baselined at 0) crosses 90% (warning) -> emits both once.
        var plan96 = plan91; plan96.progress = 0.96
        var codex95 = codex65; codex95.windows[0].usedPercent = 95
        let r4 = QuotaAlertTracker.evaluate(state: r3.state, plan: plan96, quotas: [codex95], now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(r4.alerts.count, 2)
        XCTAssertTrue(r4.alerts.first { $0.key == "plan" }?.severe == true)
        XCTAssertEqual(r4.alerts.first { $0.key == "plan" }?.provider, "plan")
        XCTAssertTrue(r4.alerts.first { $0.key == "quota|codex|7 days" }?.severe == true)
        XCTAssertEqual(r4.alerts.first { $0.key == "quota|codex|7 days" }?.provider, "codex")

        // 5. Offline across reset1: when back online after reset1 with a new resetsAt and already at 91%, it alerts in the new cycle.
        let afterReset = reset1.addingTimeInterval(600)
        let reset2 = afterReset.addingTimeInterval(7 * 86400)
        let codexNewCycle91 = QuotaCard(provider: "codex", title: "Codex", plan: "", readAt: afterReset.addingTimeInterval(-30),
                                        windows: [QuotaWindow(name: "7 days", usedPercent: 91, resetsAt: reset2)], unavailableReason: nil)
        let r5 = QuotaAlertTracker.evaluate(state: r4.state, plan: plan96, quotas: [codexNewCycle91], now: afterReset, resetFormatter: { _ in "" })
        XCTAssertEqual(r5.alerts.map(\.key), ["quota|codex|7 days"])
        XCTAssertEqual(r5.alerts.first?.tier, 90)
    }

    func testMiniSummaryShowsKeyPercentagesAndSkipsStale() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let plan = PlanUsage.parse(#"{"totalUsed":"364.5 GiB","totalTraffic":"400 GiB","usageProgress":0.91125,"remaining":"35.5 GiB"}"#)
        let cards = [
            QuotaCard(provider: "factory", title: "Factory", plan: "", readAt: now.addingTimeInterval(-60),
                      windows: [QuotaWindow(name: "7 days", usedPercent: 36, resetsAt: nil)], unavailableReason: nil),
            QuotaCard(provider: "codex", title: "Codex", plan: "plus", readAt: now.addingTimeInterval(-10),
                      windows: [QuotaWindow(name: "5 hours", usedPercent: 1.2, resetsAt: nil),
                                QuotaWindow(name: "7 days", usedPercent: 0, resetsAt: nil)], unavailableReason: nil),
            QuotaCard(provider: "agy-cli", title: "Antigravity CLI", plan: "", readAt: now.addingTimeInterval(-120),
                      windows: [QuotaWindow(name: "Gemini · 7 days", usedPercent: 19.1, resetsAt: nil)], unavailableReason: nil),
            QuotaCard(provider: "antigravity", title: "Antigravity", plan: "", readAt: now.addingTimeInterval(-40_000),
                      windows: [QuotaWindow(name: "7 days", usedPercent: 80, resetsAt: nil)], unavailableReason: nil),
        ]
        let items = MiniSummary.items(plan: plan, quotas: cards, now: now, maxAge: 6 * 3600)
        XCTAssertEqual(items.map(\.label), ["套餐", "Factory", "Codex", "AGY CLI"])
        XCTAssertEqual(items.map(\.percentText), ["91%", "36%", "1%", "19%"])
        XCTAssertEqual(items[2].dualPercentText, "1/0%")
        XCTAssertEqual(items[2].shortFraction ?? -1, 0.012, accuracy: 0.0001)
        XCTAssertEqual(items[2].longFraction ?? -1, 0.0, accuracy: 0.0001)
    }

    func testQuotaPairGroupsShort5hAndLong1wWindowsByPool() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let agy = QuotaCard(
            provider: "agy-cli", title: "Antigravity CLI", plan: "Ultra", readAt: now,
            windows: [
                QuotaWindow(name: "Gemini · 5 hours", usedPercent: 3, resetsAt: nil),
                QuotaWindow(name: "Gemini · 7 days", usedPercent: 58, resetsAt: nil),
                QuotaWindow(name: "Claude & GPT · 5 hours", usedPercent: 75, resetsAt: nil),
                QuotaWindow(name: "Claude & GPT · 7 days", usedPercent: 81, resetsAt: nil),
            ],
            unavailableReason: nil
        )
        XCTAssertEqual(agy.pairs.map(\.pool), ["Gemini", "Claude & GPT"])
        XCTAssertEqual(agy.primaryPair?.pool, "Claude & GPT")
        XCTAssertEqual(agy.primaryPair?.shortWindow?.usedPercent, 75)
        XCTAssertEqual(agy.primaryPair?.longWindow?.usedPercent, 81)

        let factory = QuotaCard(
            provider: "factory", title: "Factory", plan: "", readAt: now,
            windows: [
                QuotaWindow(name: "30 days", usedPercent: 11, resetsAt: nil),
                QuotaWindow(name: "5 hours", usedPercent: 63, resetsAt: nil),
                QuotaWindow(name: "7 days", usedPercent: 22, resetsAt: nil),
                QuotaWindow(name: "Droid Core · 5 hours", usedPercent: 0, resetsAt: nil),
                QuotaWindow(name: "Droid Core · 7 days", usedPercent: 0, resetsAt: nil),
            ],
            unavailableReason: nil
        )
        XCTAssertEqual(factory.primaryPair?.pool, "")
        XCTAssertEqual(factory.primaryPair?.shortWindow?.usedPercent, 63)
        XCTAssertEqual(factory.primaryPair?.longWindow?.usedPercent, 22)
        XCTAssertEqual(factory.primaryPair?.extraWindows.map(\.name), ["30 days"])
    }

    func testNewerQuotaHistorySupersedesStaleQuotasSnapshotPreservingPlanAndOrder() {
        let quotas = #"""
        {"agy-cli/a@b.c":{"at":"2026-11-14T13:10:33+09:00","quota":{"plan":"Google AI Ultra","readAt":"2026-11-14T13:10:33+09:00",
          "windows":[{"name":"7 days","used":4,"pool":"Gemini","family":""},
                     {"name":"5 hours","used":12,"pool":"Gemini","family":""}]}}}
        """#
        let history = #"""
        {"agy-cli|a@b.c":{"Gemini · 5 hours":[{"at":"2026-11-16T01:25:30Z","left":99,"resetsAt":"2026-11-16T04:44:12Z"}],
                          "Gemini · 7 days":[{"at":"2026-11-16T01:25:30Z","left":79,"resetsAt":"2026-11-21T01:49:54Z"}]}}
        """#
        let cards = QuotaParser.cards(quotas: Data(quotas.utf8), history: Data(history.utf8))
        XCTAssertNil(cards.first { $0.provider == "antigravity" })
        let agy = cards.first { $0.provider == "agy-cli" }!
        XCTAssertEqual(agy.plan, "Google AI Ultra")
        XCTAssertEqual(agy.windows.map(\.name), ["Gemini · 7 days", "Gemini · 5 hours"])
        XCTAssertEqual(agy.windows.map(\.usedPercent), [21, 1])
        XCTAssertFalse(agy.isStale(now: agy.readAt!.addingTimeInterval(60), maxAge: 6 * 3600))
    }

    func testAllowModesCanSwitchBetweenTimedMidnightIndefiniteAndManualRestore() {
        let t0 = local(16, 14, 20)
        var s = tick(MonitorState(), t0, up: 0).state

        // 1. Start with 30-min temporary allow, then switch to indefinite allow and sustain high upload past 30 min.
        s = MonitorEngine.allow(s, now: t0, minutes: 30)
        XCTAssertEqual(s.protection, .allowed)
        XCTAssertEqual(s.allowUntil, t0 + 1800)

        s = MonitorEngine.allowIndefinitely(s)
        XCTAssertEqual(s.protection, .allowed)
        XCTAssertNil(s.allowUntil)

        var upBytes: UInt64 = 0
        for i in 1...160 { // 40 minutes (> 30 min) of 4 MiB/s upload
            upBytes += 60 * mib
            let r = tick(s, t0 + Double(i * 15), up: upBytes)
            s = r.state
            XCTAssertTrue(r.events.isEmpty)
            XCTAssertEqual(s.protection, .allowed)
        }

        // 2. Switch from indefinite allow to today-until-midnight allow; expires right at 00:00 next day.
        let nowAfternoon = local(16, 23, 59)
        let midnight = MonitorEngine.nextMidnight(after: nowAfternoon, calendar: calendar)
        XCTAssertEqual(midnight, local(17, 0, 0))
        s = MonitorEngine.allowUntil(s, until: midnight)
        XCTAssertEqual(s.protection, .allowed)
        let beforeMidnight = tick(s, local(16, 23, 59) + 30, up: upBytes + 10 * mib)
        XCTAssertEqual(beforeMidnight.state.protection, .allowed)
        let atMidnight = tick(beforeMidnight.state, midnight, up: upBytes + 20 * mib)
        XCTAssertEqual(atMidnight.state.protection, .monitoring)
        XCTAssertNil(atMidnight.state.allowUntil)

        // 3. Switching indefinite -> timed 30m sets allowUntil, and manual restore from timed allow clears allowUntil.
        let indef = MonitorEngine.allowIndefinitely(atMidnight.state)
        let backToTimed = MonitorEngine.allow(indef, now: midnight, minutes: 30)
        XCTAssertEqual(backToTimed.protection, .allowed)
        XCTAssertEqual(backToTimed.allowUntil, midnight + 1800)
        let restoredFromTimed = MonitorEngine.resumeAfterManualRelease(backToTimed)
        XCTAssertEqual(restoredFromTimed.protection, .monitoring)
        XCTAssertNil(restoredFromTimed.allowUntil)

        // 4. Gap during active allow records event silently (notify == false) instead of popping up a banner.
        var indefForGap = MonitorEngine.allowIndefinitely(tick(MonitorState(), t0, up: 0).state)
        let gapEval = tick(indefForGap, t0 + 600, up: 2048 * mib)
        XCTAssertEqual(gapEval.state.protection, .allowed)
        XCTAssertEqual(gapEval.events.first?.kind, .gap)
        XCTAssertEqual(gapEval.events.first?.notify, false)

        // 5. Restarting preserves active indefinite/unexpired allow, and immediately expires past timed allow.
        indefForGap.at = 0
        indefForGap.counters = [:]
        let reloadedIndef = tick(indefForGap, t0 + 3600, up: 100 * mib)
        XCTAssertEqual(reloadedIndef.state.protection, .allowed)
        XCTAssertNil(reloadedIndef.state.allowUntil)

        var activeTimedReloaded = MonitorEngine.allow(MonitorState(), now: t0, minutes: 30)
        activeTimedReloaded.at = 0
        activeTimedReloaded.counters = [:]
        let reloadedActiveTimed = tick(activeTimedReloaded, t0 + 600, up: 100 * mib)
        XCTAssertEqual(reloadedActiveTimed.state.protection, .allowed)
        XCTAssertEqual(reloadedActiveTimed.state.allowUntil, t0 + 1800)

        var expiredReloaded = MonitorEngine.allow(MonitorState(), now: t0, minutes: 30)
        expiredReloaded.at = 0
        expiredReloaded.counters = [:]
        let reloadedEval = tick(expiredReloaded, t0 + 3600, up: 100 * mib)
        XCTAssertEqual(reloadedEval.state.protection, .monitoring)
        XCTAssertNil(reloadedEval.state.allowUntil)
    }

    func testExpiredResetWindowZeroesEffectiveUsageAndSuppressesAlert() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = base.addingTimeInterval(600)
        let card = QuotaCard(
            provider: "factory",
            title: "Factory",
            plan: "",
            readAt: base,
            windows: [
                QuotaWindow(name: "5 hours", usedPercent: 91, resetsAt: resetAt),
                QuotaWindow(name: "7 days", usedPercent: 40, resetsAt: base.addingTimeInterval(86400)),
            ],
            unavailableReason: nil
        )

        // Before reset: real 91% is preserved
        XCTAssertFalse(card.windows[0].hasReset(readAt: card.readAt, now: resetAt.addingTimeInterval(-1)))
        XCTAssertEqual(card.tightest(now: resetAt.addingTimeInterval(-1))?.usedPercent, 91)

        // At/after reset while cached readAt < resetsAt: 91% zeroes out and won't trigger 90% alert
        let afterReset = resetAt.addingTimeInterval(60)
        XCTAssertTrue(card.windows[0].hasReset(readAt: card.readAt, now: afterReset))
        XCTAssertEqual(card.windows[0].effectiveUsedPercent(readAt: card.readAt, now: afterReset), 0)
        XCTAssertEqual(card.tightest(now: afterReset)?.name, "7 days")
        XCTAssertEqual(card.tightest(now: afterReset)?.usedPercent, 40)
        XCTAssertEqual(card.primaryPair(now: afterReset)?.shortWindow?.usedPercent, 0)

        let seeded = QuotaAlertTracker.evaluate(
            state: QuotaAlertState(items: ["quota|factory|5 hours": QuotaItemRecord(tier: 0, resetsAt: resetAt.timeIntervalSince1970)]),
            plan: nil,
            quotas: [card],
            now: afterReset,
            resetFormatter: { _ in "" }
        )
        XCTAssertTrue(seeded.alerts.isEmpty)
        XCTAssertEqual(seeded.state.items["quota|factory|5 hours"]?.tier, 0)

        // If a fresh reading taken at/after reset still reports 91%, keep real 91%
        var freshAfterReset = card
        freshAfterReset.readAt = afterReset
        XCTAssertFalse(freshAfterReset.windows[0].hasReset(readAt: freshAfterReset.readAt, now: afterReset.addingTimeInterval(10)))
        XCTAssertEqual(freshAfterReset.tightest(now: afterReset.addingTimeInterval(10))?.usedPercent, 91)
    }

    func testModelUsageMergeDeduplicatesAndSortsByActivity() {
        let magpie = [
            ModelUsage(model: "gpt-6.3-astra", requests: 1400, inputTokens: 1_000_000, outputTokens: 200_000, upBytes: 1000, downBytes: 2000, errors: 300, source: "magpie")
        ]
        let t3 = [
            ModelUsage(model: "GPT-6.3-Astra", requests: 60, inputTokens: 0, outputTokens: 0, upBytes: 0, downBytes: 0, errors: 2, source: "t3"),
            ModelUsage(model: "gemini-pro-orchestrator-neon", requests: 273, inputTokens: 0, outputTokens: 0, upBytes: 0, downBytes: 0, errors: 14, source: "t3"),
            ModelUsage(model: "claude-opus-5-5", requests: 50, inputTokens: 0, outputTokens: 0, upBytes: 0, downBytes: 0, errors: 2, source: "t3"),
        ]
        let merged = ModelUsageAggregator.merge(magpie: magpie, t3Runs: t3)
        XCTAssertEqual(merged.map(\.model), ["gpt-6.3-astra", "gemini-pro-orchestrator-neon", "claude-opus-5-5"])
        XCTAssertEqual(merged.map(\.source), ["magpie", "t3", "t3"])
        XCTAssertEqual(merged[0].requests, 1400)
        XCTAssertEqual(merged[1].requests, 273)
        XCTAssertEqual(merged[2].requests, 50)

        let seoul = [
            ModelUsage(model: "Opus 5.6 (Claude)", requests: 23, inputTokens: 0, outputTokens: 0, upBytes: 0, downBytes: 0, errors: 0, source: "seoul"),
            ModelUsage(model: "Zero (Claude)", requests: 0, inputTokens: 0, outputTokens: 0, upBytes: 0, downBytes: 0, errors: 0, source: "seoul"),
        ]
        let mergedWithSeoul = ModelUsageAggregator.merge(magpie: magpie, t3Runs: t3, seoul: seoul)
        XCTAssertEqual(mergedWithSeoul.map(\.model), ["gpt-6.3-astra", "gemini-pro-orchestrator-neon", "claude-opus-5-5", "Opus 5.6 (Claude)"])
        XCTAssertEqual(mergedWithSeoul.map(\.source), ["magpie", "t3", "t3", "seoul"])
        XCTAssertEqual(mergedWithSeoul[3].requests, 23)
    }

    func testMenuBarRingLayoutMapsPositionsForOneToFourRings() {
        XCTAssertEqual(MenuBarRingLayout.stripWidth(ringCount: 1), 19.5, accuracy: 0.01)
        XCTAssertEqual(MenuBarRingLayout.stripWidth(ringCount: 4), 76.5, accuracy: 0.01)

        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 50, buttonWidth: 40, ringCount: 1), 0)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 5, buttonWidth: 60, ringCount: 2), 0)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 55, buttonWidth: 60, ringCount: 2), 1)

        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 12, buttonWidth: 94, ringCount: 4), 0)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 35, buttonWidth: 94, ringCount: 4), 1)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 55, buttonWidth: 94, ringCount: 4), 2)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 80, buttonWidth: 94, ringCount: 4), 3)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: 200, buttonWidth: 94, ringCount: 4), 3)
        XCTAssertEqual(MenuBarRingLayout.ringIndex(atX: -10, buttonWidth: 94, ringCount: 4), 0)
    }

    func testSystemProxyParserHandlesLocalRemoteIPv6AndDisabled() {
        let local = """
        <dictionary> {
          HTTPSEnable : 1
          HTTPSPort : 7893
          HTTPSProxy : 127.0.0.1
        }
        """
        XCTAssertEqual(SystemProxyParser.parse(scutilOutput: local), SystemProxyEndpoint(host: "127.0.0.1", port: 7893))
        XCTAssertEqual(SystemProxyParser.parse(scutilOutput: local)?.httpProxyURL, "http://127.0.0.1:7893")

        let remote = """
        <dictionary> {
          HTTPSEnable : 1
          HTTPSPort : 8080
          HTTPSProxy : proxy.corp.example
        }
        """
        XCTAssertEqual(SystemProxyParser.parse(scutilOutput: remote)?.displayAddress, "proxy.corp.example:8080")
        XCTAssertEqual(SystemProxyParser.parse(scutilOutput: remote)?.httpProxyURL, "http://proxy.corp.example:8080")

        let ipv6 = """
        <dictionary> {
          HTTPSEnable : 1
          HTTPSPort : 1080
          HTTPSProxy : ::1
        }
        """
        XCTAssertEqual(SystemProxyParser.parse(scutilOutput: ipv6)?.displayAddress, "[::1]:1080")

        let disabled = """
        <dictionary> {
          HTTPSEnable : 0
          HTTPSPort : 7893
          HTTPSProxy : 127.0.0.1
        }
        """
        XCTAssertNil(SystemProxyParser.parse(scutilOutput: disabled))

        let badHost = """
        <dictionary> {
          HTTPSEnable : 1
          HTTPSPort : 8080
          HTTPSProxy : -badhost
        }
        """
        XCTAssertNil(SystemProxyParser.parse(scutilOutput: badHost))

        let badPort = """
        <dictionary> {
          HTTPSEnable : 1
          HTTPSPort : 99999
          HTTPSProxy : 127.0.0.1
        }
        """
        XCTAssertNil(SystemProxyParser.parse(scutilOutput: badPort))
    }

    func testQuotaAlertsAndParserEnglishModeHaveZeroCJK() {
        func hasCJK(_ s: String) -> Bool {
            s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        }
        let cards = QuotaParser.cards(quotas: nil, history: nil, language: .en)
        for c in cards {
            if let r = c.unavailableReason { XCTAssertFalse(hasCJK(r), r) }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let plan80 = PlanUsage(plan: "p", todayUsed: "1 GiB", totalUsed: "80 GiB", totalTraffic: "100 GiB",
                               remaining: "20 GiB", progress: 0.80, expire: "2027-01-01")
        let plan96 = PlanUsage(plan: "p", todayUsed: "1 GiB", totalUsed: "96 GiB", totalTraffic: "100 GiB",
                               remaining: "4 GiB", progress: 0.96, expire: "2027-01-01")
        let q80 = QuotaCard(provider: "factory", title: "Factory", plan: "", readAt: now,
                            windows: [QuotaWindow(name: "7 days", usedPercent: 80, resetsAt: now.addingTimeInterval(3600))],
                            unavailableReason: nil)
        let q92 = QuotaCard(provider: "factory", title: "Factory", plan: "", readAt: now,
                            windows: [QuotaWindow(name: "7 days", usedPercent: 92, resetsAt: now.addingTimeInterval(3600))],
                            unavailableReason: nil)
        let base = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: plan80, quotas: [q80],
                                              now: now, language: .en, resetFormatter: { _ in "Resets 12:00" })
        let fired = QuotaAlertTracker.evaluate(state: base.state, plan: plan96, quotas: [q92],
                                               now: now, language: .en, resetFormatter: { _ in "Resets 12:00" }).alerts
        XCTAssertEqual(fired.count, 2)
        for a in fired {
            XCTAssertFalse(hasCJK(a.title), a.title)
            XCTAssertFalse(hasCJK(a.detail), a.detail)
        }

        let miniItems = MiniSummary.items(plan: plan96, quotas: [q92], now: now, language: .en)
        for item in miniItems {
            XCTAssertFalse(hasCJK(item.label), item.label)
            XCTAssertFalse(hasCJK(item.detail), item.detail)
        }
    }

    func testQuotaAlertTrackerRearmKeysRefiresWithoutReseedingBaseline() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let plan80 = PlanUsage(plan: "p", todayUsed: "1 GiB", totalUsed: "80 GiB", totalTraffic: "100 GiB",
                               remaining: "20 GiB", progress: 0.80, expire: "2027-01-01")
        let plan96 = PlanUsage(plan: "p", todayUsed: "1 GiB", totalUsed: "96 GiB", totalTraffic: "100 GiB",
                               remaining: "4 GiB", progress: 0.96, expire: "2027-01-01")
        let q80 = QuotaCard(provider: "factory", title: "Factory", plan: "", readAt: now,
                            windows: [QuotaWindow(name: "7 days", usedPercent: 80, resetsAt: now.addingTimeInterval(3600))],
                            unavailableReason: nil)
        let q95 = QuotaCard(provider: "factory", title: "Factory", plan: "", readAt: now,
                            windows: [QuotaWindow(name: "7 days", usedPercent: 95, resetsAt: now.addingTimeInterval(3600))],
                            unavailableReason: nil)

        let baseline = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: plan80, quotas: [q80],
                                                  now: now, resetFormatter: { _ in "" })
        let firstFire = QuotaAlertTracker.evaluate(state: baseline.state, plan: plan96, quotas: [q95],
                                                   now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(firstFire.alerts.count, 2)

        // Suppressed while tier == 95
        let suppressed = QuotaAlertTracker.evaluate(state: firstFire.state, plan: plan96, quotas: [q95],
                                                    now: now, resetFormatter: { _ in "" })
        XCTAssertTrue(suppressed.alerts.isEmpty)

        // Rearm keeps resetsAt/cycle and sets tier=0 so re-enabling fires immediately
        let rearmed = QuotaAlertTracker.rearmKeys(["plan", "quota|factory|7 days"], in: firstFire.state)
        XCTAssertEqual(rearmed.items["plan"]?.tier, 0)
        XCTAssertEqual(rearmed.items["plan"]?.cycle, firstFire.state.items["plan"]?.cycle)
        XCTAssertEqual(rearmed.items["quota|factory|7 days"]?.tier, 0)
        XCTAssertEqual(rearmed.items["quota|factory|7 days"]?.resetsAt, firstFire.state.items["quota|factory|7 days"]?.resetsAt)

        let refired = QuotaAlertTracker.evaluate(state: rearmed, plan: plan96, quotas: [q95],
                                                 now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(Set(refired.alerts.map(\.key)), Set(["plan", "quota|factory|7 days"]))
    }
}
