import ServiceManagement
import Foundation
import SwiftUI
import AppKit
import Combine
import SQLite3
import TrafficCore

enum AgentLightState: String, CaseIterable, Equatable {
    case idle
    case working
    case waiting
    case completed
    case error
}

struct ActiveThreadItem: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var state: AgentLightState
    var model: String
    /// `"t3"`, `"seoul"`, or `"agy"`.
    var source: String
    var threadId: String
}

struct ProviderAmbientStatus: Equatable {
    var state: AgentLightState = .idle
    var model: String = ""
    var threadTitle: String = ""
    var activeCount: Int = 0
    var activeThreads: [ActiveThreadItem] = []
}

struct EgressResult: Equatable {
    enum Status: Equatable { case unchecked, checking, ok, failed, notApplicable }
    var status: Status = .unchecked
    var country: String = ""
    var checkedAt: Date?
    var detail: String = ""
}

struct EventRow: Identifiable, Codable {
    var id = UUID()
    var at: Double
    var title: String
    var detail: String
}

struct PopupAlert: Identifiable, Equatable {
    enum Priority: Int, Comparable {
        case test = 0, warning = 1, severe = 2
        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }
    var id = UUID()
    var dedupeKey: String
    var sourceProvider: String? = nil
    var at = Date()
    var title: String
    var detail: String
    var priority: Priority
    var severe: Bool { priority >= .severe }
    var restored: Bool { dedupeKey.hasPrefix("memory.") && (title.hasSuffix("恢复通知") || title.hasSuffix("Recovery")) }
    var isTest: Bool { priority == .test }
}

@MainActor
final class TrafficStore: ObservableObject {
    @Published var settings = Settings()
    @Published var chatgpt = EgressResult()
    @Published var claude = EgressResult()
    @Published private(set) var agy = EgressResult()
    @Published private(set) var oix = OIXConnectionMonitor.Reading()
    @Published private(set) var systemProxy: SystemProxyEndpoint? = nil
    @Published var proxyText = "未检测"
    @Published var recent: [EventRow] = []
    @Published var plan: PlanUsage?
    @Published var models: [ModelUsage] = []
    @Published var quotas: [QuotaCard] = []
    @Published var codexHealth: CodexHealthSnapshot?
    @Published var modelsError: String?
    @Published private(set) var alertQueue: [PopupAlert] = []
    @Published var quickMenuOpen = false
    @Published var agentAmbient: [String: ProviderAmbientStatus] = [:]
    @Published var ambientDemoState: AgentLightState? = nil
    /// Demo shows ONE lamp at a time so the source is unambiguous: 0=V,1=F,2=O,3=G,4=C,5=all.
    @Published var ambientDemoTarget = 0
    static let ambientDemoAllTarget = 5
    var isAmbientDemoAll: Bool { ambientDemoState != nil && ambientDemoTarget == Self.ambientDemoAllTarget }
    var activeAlert: PopupAlert? { alertQueue.first }
    var pendingAlertCount: Int { alertQueue.count }
    var planMenuSymbol: String {
        if let codexHealth {
            if codexHealth.severity == .critical { return "exclamationmark.octagon.fill" }
            if codexHealth.severity == .warning { return "exclamationmark.triangle.fill" }
        }
        guard let plan else { return "questionmark.circle" }
        return plan.progress >= 0.90 ? "exclamationmark.circle.fill" : "gauge.with.dots.needle.50percent"
    }
    private var quotaAlertState = QuotaAlertState()
    private var codexAlertState = CodexAlertState()
    private var planTimer: Timer?
    private var codexTimer: Timer?
    private var ambientTimer: Timer?
    private let oixMonitor = OIXConnectionMonitor()
    private let seoulMonitor = SeoulClaudeMonitor()
    private let codexMonitor = CodexHealthMonitor()
    private var cachedSeoulSnapshot: SeoulClaudeSnapshot?
    private var lastCodexRefreshAt: Date?
    private var codexGraceUntil: Date = .distantPast
    private var wakeObserver: NSObjectProtocol?
    private var graceRecheckWorkItem: DispatchWorkItem?
    private var wakeRefreshWorkItem: DispatchWorkItem?
    private var lastMagpieModels: [ModelUsage] = []
    private var lastT3Models: [ModelUsage] = []
    private var localModelsReadable = false
    private var hasLoadedLocalModels = false
    private var oixTask: Task<Void, Never>?

    private let queue = DispatchQueue(label: "trafficfloat.data", qos: .utility)
    private let egressQueue = DispatchQueue(label: "trafficfloat.egress", qos: .utility)
    private var egressTimer: Timer?
    private var lastEgressAttemptAt: Date?
    private var isLoadingQuotas = false
    private var pendingQuotaReload = false
    private var quotaLoadGeneration = 0
    private var isLoadingAmbient = false
    private var lastShowVpnPlan = true
    private var lastEnableCodexAlerts = true
    private var lastEnabledProviders: Set<String> = []
    private var lastLanguage: AppLanguage = .auto
    private var lastAutoStart = false
    private var loginItemObserver: NSObjectProtocol?

    var coreLanguage: CoreLanguage { L10n.isChinese(settings.language) ? .zh : .en }

    init() {
        if let s = Persist.load(Settings.self, Paths.settings) { settings = s }
        if let qa = Persist.load(QuotaAlertState.self, Paths.quotaAlerts) { quotaAlertState = qa }
        if let ca = Persist.load(CodexAlertState.self, Paths.codexAlerts) { codexAlertState = ca }
        lastRemoteClaudeKey = "\(settings.remoteClaudeHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(settings.remoteClaudeScriptPath.trimmingCharacters(in: .whitespacesAndNewlines))"
        lastShowVpnPlan = settings.showVpnPlan
        lastEnableCodexAlerts = settings.enableCodexAlerts
        lastEnabledProviders = Set(enabledModelSlots.map(\.provider))
        lastLanguage = settings.language
        lastAutoStart = settings.autoStart
        proxyText = localizedProxyText()
        loadRecent()
    }

    @Published private(set) var localMemory: FlowMemory?
    @Published private(set) var peerMemory: FlowMemory?
    @Published private(set) var memoryEnabled = false
    @Published private(set) var peerEnabled = false
    @Published private(set) var peerOffline = false
    private var memoryTasks: [Task<Void, Never>] = []

    private func startMemory() {
        guard memoryTasks.isEmpty else { return }
        memoryEnabled = FileManager.default.fileExists(atPath: MemoryFeed.root.appendingPathComponent("enabled").path)
        guard memoryEnabled else { return }
        let peer = MemoryFeed.peer
        peerEnabled = peer != nil
        for remote in (peerEnabled ? [false, true] : [false]) {
            memoryTasks.append(Task { [weak self] in
                while !Task.isCancelled {
                    let sample = await Task.detached(priority: .utility) {
                        remote ? peer.flatMap(MemoryFeed.remote) : MemoryFeed.local()
                    }.value
                    guard !Task.isCancelled else { return }
                    if remote, let self, self.peerOffline != (sample == nil) { self.peerOffline = sample == nil }
                    if let sample { self?.acceptMemory(sample, remote: remote) }
                    else if remote { self?.peerMemory = nil }
                    else { self?.localMemory = nil }
                    do { try await Task.sleep(for: .seconds(remote ? 20 : 2)) }
                    catch { return }
                }
            })
        }
    }

    private func acceptMemory(_ m: FlowMemory, remote: Bool) {
        if remote {
            if peerMemory != m { peerMemory = m }
        } else if localMemory != m { localMemory = m }
        let file = MemoryFeed.root.appendingPathComponent(remote ? "peer.claim" : "local.claim")
        guard m.claim(file, now: Int(Date().timeIntervalSince1970), remote: remote), let messages = m.alerts else { return }
        let lang = settings.language
        let host = remote ? L10n.t("对端", "Peer", lang) : L10n.t("本机", "Local", lang)
        let title: String
        switch m.notice {
        case "pressure": title = host + L10n.t(" · 内存压力预警", " · Memory pressure", lang)
        case "monitor": title = host + L10n.t(" · 监控异常", " · Monitor fault", lang)
        case "recovery": title = host + L10n.t(" · 恢复通知", " · Recovery", lang)
        default: title = host + L10n.t(" · 内存占用预警", " · Memory usage", lang)
        }
        let detail = messages.prefix(6).joined(separator: "\n")
        triggerAlert(dedupeKey: remote ? "memory.peer" : "memory.local", title: title,
                     detail: detail, priority: m.level == 4 ? .severe : .warning)
    }

    func start() {
        startMemory()
        armCodexWakeGrace()
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.handleSystemWake() }
            }
        }
        if loginItemObserver == nil {
            loginItemObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("local.trafficfloat.loginItemChanged"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                let raw = (note.object as? String)?.lowercased()
                guard raw == "on" || raw == "off" else { return }
                let on = raw == "on"
                Task { @MainActor in
                    guard let self else { return }
                    self.lastAutoStart = on
                    if self.settings.autoStart != on {
                        self.settings.autoStart = on
                    }
                }
            }
        }
        refreshProxyStatus()
        configureEgressTimer()
        loadPlan()
        loadModels()
        loadQuotas()
        loadCodexHealth()
        loadAgentAmbient()
        configureOIXSampling()
        planTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.loadPlan(); self?.loadModels(); self?.loadQuotas() }
        }
        codexTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.loadCodexHealth() }
        }
        ambientTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.loadAgentAmbient() }
        }
        if settings.autoEgressCheck {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.checkEgress()
            }
        }
    }

    private func configureOIXSampling() {
        oixTask?.cancel()
        oixTask = nil
        guard settings.showVpnPlan else {
            let empty = OIXConnectionMonitor.Reading()
            if oix != empty { oix = empty }
            if plan != nil { plan = nil }
            return
        }
        oixTask = Task { [weak self, monitor = oixMonitor] in
            while !Task.isCancelled {
                let reading = await monitor.sample()
                if Task.isCancelled { return }
                if self?.oix != reading { self?.oix = reading }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    func stop() {
        memoryTasks.forEach { $0.cancel() }
        memoryTasks.removeAll()
        planTimer?.invalidate()
        codexTimer?.invalidate()
        ambientTimer?.invalidate()
        egressTimer?.invalidate()
        graceRecheckWorkItem?.cancel()
        graceRecheckWorkItem = nil
        wakeRefreshWorkItem?.cancel()
        wakeRefreshWorkItem = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let loginItemObserver {
            DistributedNotificationCenter.default().removeObserver(loginItemObserver)
            self.loginItemObserver = nil
        }
        oixTask?.cancel()
        oixTask = nil
    }

    private func armCodexWakeGrace(seconds: TimeInterval = CodexHealthEvaluator.wakeGraceSeconds) {
        codexGraceUntil = Date().addingTimeInterval(seconds)
        graceRecheckWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.loadCodexHealth(force: true)
            }
        }
        graceRecheckWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1.0, execute: item)
    }

    private func handleSystemWake() {
        armCodexWakeGrace()
        wakeRefreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.loadPlan()
                self.loadModels()
                self.loadQuotas()
                self.loadAgentAmbient()
            }
        }
        wakeRefreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: item)
    }

    func record(title: String, detail: String, at: Double) {
        let row = EventRow(at: at, title: title, detail: detail)
        recent.insert(row, at: 0)
        if recent.count > 50 { recent.removeLast() }
        if let d = try? JSONEncoder().encode(row) { Persist.append(d, to: Paths.events) }
    }

    func loadRecent() {
        guard let text = try? String(contentsOf: Paths.events, encoding: .utf8) else { return }
        let rows = text.split(separator: "\n").suffix(50).compactMap { try? JSONDecoder().decode(EventRow.self, from: Data($0.utf8)) }
        recent = rows.reversed()
    }

    // MARK: Critical popup alerts (native topmost panel, priority-queued, zero system-notification permission needed)
    func triggerAlert(dedupeKey: String, title: String, detail: String, priority: PopupAlert.Priority, sourceProvider: String? = nil) {
        if priority == .test, alertQueue.contains(where: { !$0.isTest }) {
            return
        }
        if priority != .test {
            alertQueue.removeAll { $0.isTest }
        }
        let item = PopupAlert(dedupeKey: dedupeKey, sourceProvider: sourceProvider, title: title, detail: detail, priority: priority)
        if let idx = alertQueue.firstIndex(where: { $0.dedupeKey == dedupeKey }) {
            alertQueue[idx] = item
        } else {
            let insertAt = alertQueue.firstIndex { $0.priority < priority } ?? alertQueue.endIndex
            alertQueue.insert(item, at: insertAt)
        }
        alertQueue.sort { a, b in a.priority > b.priority }
        if settings.sound {
            if let s = NSSound(named: NSSound.Name("Glass")) { s.play() } else { NSSound.beep() }
        }
        AlertPopupController.shared.show(store: self)
    }

    func triggerTestAlert() {
        let lang = settings.language
        triggerAlert(
            dedupeKey: "test",
            title: L10n.t("机场套餐已用 90%（测试）", "VPN Plan at 90% (Test)", lang),
            detail: L10n.t("示例：已用 360 GiB / 400 GiB · 剩余 40 GiB。", "Sample: 360 GiB / 400 GiB used · 40 GiB left.", lang),
            priority: .test
        )
        record(
            title: L10n.t("已显示套餐测试提醒", "Shown test alert", lang),
            detail: L10n.t("使用示例用量。", "Using sample usage.", lang),
            at: Date().timeIntervalSince1970
        )
    }

    func dismissAlert() {
        if !alertQueue.isEmpty { alertQueue.removeFirst() }
        if alertQueue.isEmpty {
            AlertPopupController.shared.dismiss()
        }
    }

    var enabledModelSlots: [ModelSlotConfig] {
        ModelSlotConfig.normalized(settings.modelSlots).filter(\.enabled)
    }

    func slotConfig(for provider: String) -> ModelSlotConfig {
        let key = Self.canonicalProvider(provider)
        return ModelSlotConfig.normalized(settings.modelSlots).first { $0.provider == key }
            ?? ModelSlotConfig.defaultSlot(for: key)
    }

    func displayTitle(for card: QuotaCard) -> String {
        let slot = slotConfig(for: card.provider)
        if card.provider == "codex", let num = card.accountNumber, let hint = card.accountHint, !hint.isEmpty {
            _ = num
            return "\(slot.title) (\(hint))"
        }
        if let num = card.accountNumber {
            return "\(slot.title) \(num)"
        }
        return slot.title
    }

    func badge(for card: QuotaCard) -> String {
        let base = slotConfig(for: card.provider).badge
        if let num = card.accountNumber {
            return "\(base)\(num)"
        }
        return base
    }

    var visibleQuotas: [QuotaCard] {
        let enabled = Set(enabledModelSlots.map(\.provider))
        return quotas.filter { enabled.contains($0.provider) }
    }

    func visibleActiveQuotas(now: Date = Date()) -> [QuotaCard] {
        visibleQuotas.filter { $0.isActive(now: now, maxAge: 6 * 3600) }
    }

    private var lastRemoteClaudeKey = ""

    // MARK: Plan usage (FlClash cache)
    func loadPlan() {
        guard settings.showVpnPlan else {
            if plan != nil { plan = nil }
            MenuBarController.shared.refreshAppearance()
            return
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var parsed: PlanUsage?
        if let bundle = OIXConnectionMonitor.resolveActiveClashBundle(home: home) {
            let url = home.appendingPathComponent("Library/Preferences/\(bundle).plist")
            if let data = try? Data(contentsOf: url),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let json = plist["flutter.cloud_profile"] as? String {
                parsed = PlanUsage.parse(json)
            }
        }
        plan = parsed
        evaluateQuotaAlerts()
        MenuBarController.shared.refreshAppearance()
    }

    // MARK: Per-model usage (Magpie usage.jsonl + T3 local runs)
    func loadModels() {
        queue.async {
            let now = Date()
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url = home.appendingPathComponent(".config/magpie/usage.jsonl")
            var lines: [String] = []
            var magpieReadable = false
            if let h = try? FileHandle(forReadingFrom: url) {
                defer { try? h.close() }
                magpieReadable = true
                let size = (try? h.seekToEnd()) ?? 0
                let window: UInt64 = 6 * 1024 * 1024
                try? h.seek(toOffset: size > window ? size - window : 0)
                let data = (try? h.readToEnd()) ?? Data()
                lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
                if size > window, !lines.isEmpty { lines.removeFirst() }
            }
            let magpieModels = ModelUsageAggregator.today(lines: lines, now: now)
            let (t3Models, t3Readable) = Self.readTodayT3ModelRuns(home: home, now: now)
            DispatchQueue.main.async {
                self.lastMagpieModels = magpieModels
                self.lastT3Models = t3Models
                self.localModelsReadable = magpieReadable || t3Readable
                self.hasLoadedLocalModels = true
                self.rebuildModels()
            }
        }
    }

    private func rebuildModels() {
        let seoulUsage: [ModelUsage] = cachedSeoulSnapshot?.todayModelUsage(now: Date()).map { [$0] } ?? []
        let merged = ModelUsageAggregator.merge(magpie: lastMagpieModels, t3Runs: lastT3Models, seoul: seoulUsage)
        if models != merged {
            models = merged
        }
        modelsError = (hasLoadedLocalModels && !localModelsReadable && seoulUsage.isEmpty)
            ? L10n.t("未找到 Magpie 或 T3 用量记录", "No Magpie or T3 usage records found", settings.language)
            : nil
    }

    nonisolated private static func readTodayT3ModelRuns(home: URL, now: Date) -> ([ModelUsage], Bool) {
        let dbPath = home.appendingPathComponent(".t3/userdata/statev2.sqlite").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            return ([], false)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

        let startOfDay = Calendar.current.startOfDay(for: now)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let cutoff = iso.string(from: startOfDay)

        let sql = """
        SELECT r.provider, r.status, COALESCE(r.payload_json, '')
        FROM orchestration_v2_projection_runs r
        WHERE r.requested_at >= ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return ([], false) }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        cutoff.withCString { cStr in
            _ = sqlite3_bind_text(stmt, 1, cStr, -1, SQLITE_TRANSIENT)
        }

        func columnText(_ idx: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, idx) else { return "" }
            return String(cString: c)
        }

        var table: [String: ModelUsage] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let providerCol = columnText(0)
            let status = columnText(1)
            let payload = columnText(2)
            var model = ""
            if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
               let sel = obj["modelSelection"] as? [String: Any],
               let m = sel["model"] as? String {
                model = m.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if model.isEmpty {
                model = providerCol.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !model.isEmpty else { continue }
            var u = table[model] ?? ModelUsage(
                model: model,
                requests: 0,
                inputTokens: 0,
                outputTokens: 0,
                upBytes: 0,
                downBytes: 0,
                errors: 0,
                source: "t3"
            )
            u.requests += 1
            if status == "failed" { u.errors += 1 }
            table[model] = u
        }
        return (Array(table.values), true)
    }

    // MARK: Anti Gravity live quota (local daemon, Gemini pool only)
    private final class NoRedirectDaemonDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    nonisolated private static let localDaemonSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        cfg.timeoutIntervalForRequest = 3
        cfg.timeoutIntervalForResource = 4
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg, delegate: NoRedirectDaemonDelegate(), delegateQueue: nil)
    }()

    /// Reads Antigravity's own local hub or T3 ACP daemon: port + CSRF token from its daemon file,
    /// then one localhost request. Token is used only in the request header and is never stored or logged.
    nonisolated static func readAntigravityGeminiQuota(now: Date) -> QuotaCard? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let endpoints = AntigravityDaemon.discoverEndpoints(home: home, includeT3ACP: true)
        let body = "{}".data(using: .utf8) ?? Data()
        let overallDeadline = Date().addingTimeInterval(4)

        for ep in endpoints.prefix(6) {
            let remaining = overallDeadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            guard let url = URL(string: "http://127.0.0.1:\(ep.port)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = body
            request.timeoutInterval = min(1.5, remaining)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            request.setValue(ep.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            // One short blocking request on the background queue (never the main thread).
            let semaphore = DispatchSemaphore(value: 0)
            var responseData: Data?
            localDaemonSession.dataTask(with: request) { data, response, _ in
                if let http = response as? HTTPURLResponse, http.statusCode == 200 { responseData = data }
                semaphore.signal()
            }.resume()
            let waitSlice = min(2.0, max(0.1, overallDeadline.timeIntervalSinceNow))
            if semaphore.wait(timeout: .now() + waitSlice) == .success,
               let data = responseData,
               let card = AntigravityDaemon.parseGeminiQuota(data: data, now: now) {
                return card
            }
        }
        return nil
    }

    // MARK: Anti Gravity activity (local daemon, status fields only)
    /// Highest-priority Anti Gravity state across its conversations. Only run status and the status/type
    /// of each conversation's last two steps are read. Titles, summaries, paths and messages are never
    /// decoded into app state, logged or stored.
    nonisolated static func antigravityState(now: Date) -> AgentLightState? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let endpoints = AntigravityDaemon.discoverEndpoints(home: home, includeT3ACP: false)
        guard !endpoints.isEmpty else { return nil }

        func post(_ method: String, _ body: [String: Any], to ep: AntigravityDaemonEndpoint) -> [String: Any]? {
            guard let url = URL(string: "http://127.0.0.1:\(ep.port)/exa.language_server_pb.LanguageServerService/\(method)"),
                  let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = payload
            request.timeoutInterval = 3
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            request.setValue(ep.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
            let semaphore = DispatchSemaphore(value: 0)
            var data: Data?
            localDaemonSession.dataTask(with: request) { responseData, response, _ in
                if let http = response as? HTTPURLResponse, http.statusCode == 200 { data = responseData }
                semaphore.signal()
            }.resume()
            guard semaphore.wait(timeout: .now() + 4) == .success, let data else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        var matchedEndpoint: AntigravityDaemonEndpoint?
        var summaries: [String: Any]?
        for ep in endpoints.prefix(3) {
            if let root = post("GetAllCascadeTrajectories", [:], to: ep),
               let found = root["trajectorySummaries"] as? [String: Any] {
                matchedEndpoint = ep
                summaries = found
                break
            }
        }
        guard let ep = matchedEndpoint, let summaries else { return nil }
        var best: AgentLightState?
        func consider(_ state: AgentLightState) {
            if best == nil || priority(state) > priority(best!) { best = state }
        }
        for (id, value) in summaries {
            guard let summary = value as? [String: Any],
                  summary["status"] as? String == "CASCADE_RUN_STATUS_RUNNING" else { continue }
            consider(.working)
            // Inspect the end of a running conversation for a pause or a failure.
            let count = (summary["stepCount"] as? Int) ?? 0
            guard count > 0,
                  let stepsRoot = post("GetCascadeTrajectorySteps", ["cascadeId": id, "stepOffset": max(0, count - 2)], to: ep),
                  let steps = stepsRoot["steps"] as? [[String: Any]] else { continue }
            for step in steps {
                let status = step["status"] as? String ?? ""
                let type = step["type"] as? String ?? ""
                if status == "CORTEX_STEP_STATUS_WAITING" { consider(.waiting) }
                else if status == "CORTEX_STEP_STATUS_ERROR" || type == "CORTEX_STEP_TYPE_ERROR_MESSAGE" { consider(.error) }
            }
        }
        return best
    }

    nonisolated static func magpieGatewayPort(home: URL) -> Int {
        let url = home.appendingPathComponent(".config/magpie/gateway.json")
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let addr = obj["addr"] as? String else { return 3425 }
        let parts = addr.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return 3425 }
        let host = parts[0].lowercased()
        let portString = parts[1]
        guard (host == "127.0.0.1" || host == "localhost"),
              !portString.isEmpty,
              portString.allSatisfy(\.isASCII),
              portString.allSatisfy(\.isNumber),
              let port = Int(portString),
              (1...65535).contains(port) else { return 3425 }
        return port
    }

    nonisolated static func readMagpieGatewayQuotasData() async -> Data? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let port = magpieGatewayPort(home: home)
        guard let url = URL(string: "http://127.0.0.1:\(port)/v1/magpie/quotas") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 2
        guard let (data, response) = try? await localDaemonSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return data
    }

    // MARK: Codex pool health & 429 alerts
    func refreshCodexIfStale(minInterval: TimeInterval = 10) {
        if let last = lastCodexRefreshAt, Date().timeIntervalSince(last) < minInterval { return }
        loadCodexHealth()
    }

    func loadCodexHealth(gatewayQuotasData: Data? = nil, force: Bool = false) {
        let codexSlotEnabled = slotConfig(for: "codex").enabled
        guard settings.enableCodexAlerts, codexSlotEnabled else {
            if codexHealth != nil {
                codexHealth = nil
                MenuBarController.shared.refreshAppearance()
            }
            return
        }
        let monitor = codexMonitor
        let aliases = settings.codexAccountAliases
        let coreLang = coreLanguage
        let isZh = L10n.isChinese(settings.language)
        Task { [weak self] in
            let gwData: Data?
            if let gatewayQuotasData {
                gwData = gatewayQuotasData
            } else {
                gwData = await Self.readMagpieGatewayQuotasData()
            }
            let inputs = await monitor.fetch(gatewayQuotasData: gwData, force: force, isChinese: isZh)
            guard let self, !inputs.deferEvaluation else { return }
            guard self.settings.enableCodexAlerts, self.slotConfig(for: "codex").enabled else {
                if self.codexHealth != nil {
                    self.codexHealth = nil
                    MenuBarController.shared.refreshAppearance()
                }
                return
            }
            guard inputs.magpieAvailable else {
                if self.codexHealth != nil {
                    self.codexHealth = nil
                    MenuBarController.shared.refreshAppearance()
                }
                return
            }
            let inGrace = !inputs.isPreview && inputs.checkedAt < self.codexGraceUntil
            let evaluated = CodexHealthEvaluator.evaluate(
                now: inputs.checkedAt,
                pool: inputs.pool,
                quotasByUser: inputs.quotasByUser,
                caps: inputs.caps,
                recent429: inputs.recent429,
                prevState: self.codexAlertState,
                hashLabels: aliases,
                suppressTransientUnreadable: inGrace,
                language: coreLang
            )
            self.lastCodexRefreshAt = inputs.checkedAt
            self.codexHealth = evaluated.snapshot
            self.applyOpenAICards(from: evaluated.snapshot)
            if !inputs.isPreview, evaluated.state != self.codexAlertState {
                self.codexAlertState = evaluated.state
                Persist.save(evaluated.state, Paths.codexAlerts)
            }
            for alert in evaluated.alerts {
                if !inputs.isPreview {
                    self.record(title: alert.title, detail: alert.detail, at: inputs.checkedAt.timeIntervalSince1970)
                }
                self.triggerAlert(
                    dedupeKey: alert.key,
                    title: alert.title,
                    detail: alert.detail,
                    priority: alert.severity >= .critical ? .severe : .warning,
                    sourceProvider: "codex"
                )
            }
        }
    }

    private func applyOpenAICards(from snapshot: CodexHealthSnapshot) {
        let codexCards = CodexHealthEvaluator.openAIQuotaCards(from: snapshot, language: coreLanguage).map { card -> QuotaCard in
            var c = card
            c.title = displayTitle(for: c)
            return c
        }
        var updated = quotas
        if let firstIdx = updated.firstIndex(where: { $0.provider == "codex" }) {
            updated.removeAll { $0.provider == "codex" }
            let insertAt = min(firstIdx, updated.count)
            updated.insert(contentsOf: codexCards, at: insertAt)
        } else {
            let insertAt = updated.firstIndex(where: { $0.provider == "agy-cli" || $0.provider == "seoul-claude" }) ?? updated.count
            updated.insert(contentsOf: codexCards, at: insertAt)
        }
        if updated != quotas {
            quotas = updated
        }
    }

    // MARK: Subscription quotas (Magpie quotas.json + quota-history.json)
    func loadQuotas() {
        if isLoadingQuotas {
            pendingQuotaReload = true
            return
        }
        isLoadingQuotas = true
        pendingQuotaReload = false
        quotaLoadGeneration += 1
        let expectedGen = quotaLoadGeneration
        let workQueue = queue
        let monitor = seoulMonitor
        let claudeSlot = slotConfig(for: "seoul-claude")
        let remoteHost = settings.remoteClaudeHost
        let remoteScript = settings.remoteClaudeScriptPath
        let expectedRemoteKey = "\(remoteHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(remoteScript.trimmingCharacters(in: .whitespacesAndNewlines))"
        let lang = settings.language
        let coreLang = coreLanguage
        Task { [weak self] in
            let now = Date()
            async let gatewayDataTask = Self.readMagpieGatewayQuotasData()
            async let seoulSnapshotTask: SeoulClaudeSnapshot? = claudeSlot.enabled
                ? await monitor.fetch(host: remoteHost, scriptPath: remoteScript, force: true, language: coreLang)
                : nil
            let baseCards: [QuotaCard] = await withCheckedContinuation { continuation in
                workQueue.async {
                    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie")
                    let q = try? Data(contentsOf: dir.appendingPathComponent("quotas.json"))
                    let h = try? Data(contentsOf: dir.appendingPathComponent("quota-history.json"))
                    // Keep configured model slots separate; Claude uses its local directory or optional SSH status script.
                    let cards = QuotaParser.cards(quotas: q, history: h, language: coreLang).compactMap { card -> QuotaCard? in
                        if card.provider == "claude" || card.provider == "claude-code" {
                            return nil
                        }
                        var c = card
                        if c.provider == "codex" {
                            c.title = "OpenAI"
                        } else if c.provider == "agy-cli" {
                            c.title = "Gemini"
                            c.windows = c.windows.compactMap { w in
                                guard !w.name.localizedCaseInsensitiveContains("Claude & GPT") else { return nil }
                                var copy = w
                                if copy.name.hasPrefix("Gemini · ") {
                                    copy.name = String(copy.name.dropFirst("Gemini · ".count))
                                }
                                return copy
                            }
                            if c.windows.isEmpty && c.unavailableReason == nil {
                                c.unavailableReason = L10n.t("本机暂无 Gemini 额度数据", "No local Gemini quota data", lang)
                            }
                        } else if c.provider == "factory" {
                            c.windows = c.windows.filter { !$0.name.hasPrefix("Droid Core") || $0.usedPercent > 0 }
                        }
                        return c
                    }
                    var merged = cards
                    // Antigravity's own daemon is the live source for Gemini quota.
                    if let live = Self.readAntigravityGeminiQuota(now: now) {
                        if let idx = merged.firstIndex(where: { $0.provider == "agy-cli" }) {
                            merged[idx] = live
                        } else {
                            merged.append(live)
                        }
                    }
                    continuation.resume(returning: merged)
                }
            }
            let gatewayData = await gatewayDataTask
            let liveFactoryIDs = gatewayData.flatMap { QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: $0) }
            let seoulSnap = await seoulSnapshotTask
            var finalCards = QuotaParser.filterAndNormalizeFactoryCards(
                baseCards,
                liveFactoryAccountIDs: liveFactoryIDs,
                now: now
            )
            if claudeSlot.enabled {
                var seoulCard = seoulSnap?.card ?? QuotaCard(
                    provider: "seoul-claude",
                    title: claudeSlot.title,
                    plan: "",
                    readAt: nil,
                    windows: [],
                    unavailableReason: remoteHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? L10n.t("本机未检测到 Claude 记录或额度缓存", "No local Claude data or quota cache", lang)
                        : L10n.t("远端 Claude 主机暂未连通", "Remote Claude host unreachable", lang),
                    accountID: "seoul-claude"
                )
                seoulCard.title = claudeSlot.title
                finalCards.append(seoulCard)
            }
            guard let self else { return }
            self.isLoadingQuotas = false
            let currentRemoteKey = "\(self.settings.remoteClaudeHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(self.settings.remoteClaudeScriptPath.trimmingCharacters(in: .whitespacesAndNewlines))"
            if self.quotaLoadGeneration != expectedGen || currentRemoteKey != expectedRemoteKey {
                self.pendingQuotaReload = false
                self.loadQuotas()
                return
            }
            // Apply custom display titles from Settings for every provider including Factory and Codex.
            finalCards = finalCards.map { card in
                var c = card
                c.title = self.displayTitle(for: c)
                return c
            }
            if let seoulSnap {
                self.applySeoulAmbient(from: seoulSnap)
            } else {
                let status = self.currentSeoulAmbient(now: Date())
                if self.agentAmbient["seoul-claude"] != status {
                    self.agentAmbient["seoul-claude"] = status
                }
                self.rebuildModels()
            }
            self.quotas = finalCards
            if let snapshot = self.codexHealth {
                self.applyOpenAICards(from: snapshot)
            }
            self.evaluateQuotaAlerts()
            self.loadCodexHealth(gatewayQuotasData: gatewayData)
            MenuBarController.shared.refreshAppearance()
            if self.pendingQuotaReload {
                self.pendingQuotaReload = false
                self.loadQuotas()
            }
        }
    }

    // MARK: Agent ambient light status (T3 read-only statev2.sqlite + Magpie usage.jsonl)
    func cycleAmbientDemo() {
        // Cycle: off -> (working,waiting,completed,error) x (V,F,O,G,C) one lamp at a time
        //        -> all lamps lit together (target ambientDemoAllTarget, shows neighbouring colours mixing) -> off
        guard let current = ambientDemoState else {
            ambientDemoState = .working; ambientDemoTarget = 0; return
        }
        if ambientDemoTarget == Self.ambientDemoAllTarget { ambientDemoState = nil; ambientDemoTarget = 0; return }
        let order: [AgentLightState] = [.working, .waiting, .completed, .error]
        if ambientDemoTarget < Self.ambientDemoAllTarget - 1 { ambientDemoTarget += 1; return }
        ambientDemoTarget = 0
        if let i = order.firstIndex(of: current), i + 1 < order.count {
            ambientDemoState = order[i + 1]
        } else {
            ambientDemoState = .working
            ambientDemoTarget = Self.ambientDemoAllTarget
        }
    }

    /// The multi-lamp demo shows a different state on each ring so neighbouring colours mix.
    static func mixDemoState(ringIndex: Int) -> AgentLightState {
        let states: [AgentLightState] = [.working, .waiting, .completed, .error]
        return states[abs(ringIndex) % states.count]
    }

    func ambientStatus(for provider: String) -> ProviderAmbientStatus {
        let key = Self.canonicalProvider(provider)
        if let demo = ambientDemoState {
            let demoLabel = L10n.t("灯光演示", "Lamp Demo", settings.language)
            let ring = ["factory", "codex", "agy-cli", "seoul-claude"].firstIndex(of: key).map { $0 + 1 }
            if ambientDemoTarget == Self.ambientDemoAllTarget {
                guard let ring else { return ProviderAmbientStatus() }
                let state = Self.mixDemoState(ringIndex: ring)
                return ProviderAmbientStatus(state: state, model: demoLabel, threadTitle: L10n.stateLabel(state, lang: settings.language))
            }
            guard ring == ambientDemoTarget else { return ProviderAmbientStatus() }
            return ProviderAmbientStatus(state: demo, model: demoLabel, threadTitle: L10n.stateLabel(demo, lang: settings.language))
        }
        var status = agentAmbient[key] ?? ProviderAmbientStatus()
        if key == "codex", settings.enableCodexAlerts, let codexHealth {
            if codexHealth.severity == .critical {
                status.state = .error
                if status.threadTitle.isEmpty { status.threadTitle = L10n.codexHeadline(codexHealth, lang: settings.language) }
            } else if codexHealth.severity == .warning, status.state == .idle {
                status.state = .waiting
                if status.threadTitle.isEmpty { status.threadTitle = L10n.codexHeadline(codexHealth, lang: settings.language) }
            }
        }
        return status
    }

    nonisolated static func canonicalProvider(_ raw: String) -> String {
        let s = raw.lowercased()
        if s == "seoul-claude" || s.contains("seoul") {
            return "seoul-claude"
        }
        if s.contains("factory") || s.contains("sonnet") || s.contains("opus") || s.contains("haiku") {
            return "factory"
        }
        if s.contains("codex") || s.contains("openai") || s.contains("gpt-") || s.contains("luna") || s.contains("sol") || s.contains("astra") {
            return "codex"
        }
        if s.contains("agy") || s.contains("antigravity") || s.contains("gemini") || s.contains("argon") {
            return "agy-cli"
        }
        return s
    }

    private func currentSeoulAmbient(now: Date = Date()) -> ProviderAmbientStatus {
        let effective = SeoulClaudeParser.effectiveAmbientState(for: cachedSeoulSnapshot, now: now, ttl: 90)
        let state = AgentLightState(rawValue: effective.state) ?? .idle
        var threads: [ActiveThreadItem] = []
        if let snap = cachedSeoulSnapshot, now.timeIntervalSince(snap.fetchedAt) <= 90 {
            threads = snap.activeThreads.enumerated().map { idx, item in
                ActiveThreadItem(
                    id: "seoul|\(idx)|\(item.title)",
                    title: SeoulClaudeParser.redactEmails(in: item.title),
                    state: AgentLightState(rawValue: item.state) ?? .working,
                    model: SeoulClaudeParser.redactEmails(in: item.model),
                    source: "seoul",
                    threadId: ""
                )
            }
            if threads.isEmpty, state != .idle, !effective.threadTitle.isEmpty {
                threads = [ActiveThreadItem(
                    id: "seoul|0|\(effective.threadTitle)",
                    title: SeoulClaudeParser.redactEmails(in: effective.threadTitle),
                    state: state,
                    model: SeoulClaudeParser.redactEmails(in: effective.model),
                    source: "seoul",
                    threadId: ""
                )]
            }
        }
        let activeWorkingCount = threads.filter { $0.state == .working || $0.state == .waiting }.count
        let count: Int = (state == .working || state == .waiting)
            ? (activeWorkingCount > 0 ? activeWorkingCount : 1)
            : 0
        return ProviderAmbientStatus(
            state: state,
            model: effective.model,
            threadTitle: effective.threadTitle,
            activeCount: count,
            activeThreads: threads
        )
    }

    private func applySeoulAmbient(from snap: SeoulClaudeSnapshot) {
        cachedSeoulSnapshot = snap
        let status = currentSeoulAmbient(now: Date())
        if agentAmbient["seoul-claude"] != status {
            agentAmbient["seoul-claude"] = status
        }
        rebuildModels()
    }

    func activateApp(for thread: ActiveThreadItem) {
        guard thread.source != "seoul" else { return }
        MenuBarController.shared.closePopover()
        if thread.source == "agy" {
            if let agyApp = NSWorkspace.shared.runningApplications.first(where: { app in
                guard app.activationPolicy == .regular else { return false }
                let name = (app.localizedName ?? "").lowercased()
                let bid = (app.bundleIdentifier ?? "").lowercased()
                return name.contains("antigravity") || bid.contains("antigravity")
            }) {
                NSApp.yieldActivation(to: agyApp)
                agyApp.activate()
                return
            }
        }
        if let t3 = NSRunningApplication.runningApplications(withBundleIdentifier: "com.t3tools.t3code").first {
            NSApp.yieldActivation(to: t3)
            t3.activate()
            return
        }
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") {
            NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func loadAgentAmbient() {
        if !isLoadingAmbient {
            isLoadingAmbient = true
            let isZh = L10n.isChinese(settings.language)
            queue.async {
                var map = Self.readLiveAgentAmbient(now: Date(), isChinese: isZh)
                DispatchQueue.main.async {
                    self.isLoadingAmbient = false
                    map["seoul-claude"] = self.currentSeoulAmbient(now: Date())
                    if self.agentAmbient != map {
                        self.agentAmbient = map
                    }
                }
            }
        }
        guard slotConfig(for: "seoul-claude").enabled else { return }
        let remoteHost = settings.remoteClaudeHost
        let remoteScript = settings.remoteClaudeScriptPath
        let expectedRemoteKey = "\(remoteHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(remoteScript.trimmingCharacters(in: .whitespacesAndNewlines))"
        let coreLang = coreLanguage
        Task { [weak self, monitor = seoulMonitor] in
            guard let snap = await monitor.fetch(host: remoteHost, scriptPath: remoteScript, force: false, language: coreLang) else { return }
            guard let self else { return }
            let currentKey = "\(self.settings.remoteClaudeHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(self.settings.remoteClaudeScriptPath.trimmingCharacters(in: .whitespacesAndNewlines))"
            guard currentKey == expectedRemoteKey else { return }
            self.applySeoulAmbient(from: snap)
        }
    }

    nonisolated static func readLiveAgentAmbient(now: Date, isChinese: Bool = true) -> [String: ProviderAmbientStatus] {
        var result: [String: ProviderAmbientStatus] = [
            "factory": ProviderAmbientStatus(),
            "codex": ProviderAmbientStatus(),
            "agy-cli": ProviderAmbientStatus()
        ]
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoFallback = ISO8601DateFormatter()
        isoFallback.formatOptions = [.withInternetDateTime]
        func parseDate(_ s: String) -> Date? {
            iso.date(from: s) ?? isoFallback.date(from: s)
        }

        // 1. Check recent Magpie gateway calls (last ~24 KB of ~/.config/magpie/usage.jsonl)
        var latestServedProvider: String?
        // Providers seen in the last 90 s of gateway calls, newest first. A single latest row can be a
        // stray call from another thread; the most frequent recent provider is a steadier guess.
        var recentProviderCounts: [String: Int] = [:]
        var recentProviderNewest: [String: Date] = [:]
        var latestServedModelByProvider: [String: (model: String, at: Date, status: Int)] = [:]
        let usageURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/magpie/usage.jsonl")
        if let h = try? FileHandle(forReadingFrom: usageURL) {
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            let window: UInt64 = 24 * 1024
            try? h.seek(toOffset: size > window ? size - window : 0)
            let data = (try? h.readToEnd()) ?? Data()
            var lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            if size > window, !lines.isEmpty { lines.removeFirst() }
            for line in lines.suffix(25) {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let rawProv = obj["provider"] as? String,
                      let tStr = obj["t"] as? String,
                      let dt = parseDate(tStr) else { continue }
                let prov = canonicalProvider(rawProv)
                let model = (obj["served"] as? String) ?? (obj["model"] as? String) ?? ""
                let status = (obj["status"] as? Int) ?? 200
                latestServedModelByProvider[prov] = (model, dt, status)
                if now.timeIntervalSince(dt) <= 180 {
                    latestServedProvider = prov
                }
                if now.timeIntervalSince(dt) <= 90 {
                    recentProviderCounts[prov, default: 0] += 1
                    recentProviderNewest[prov] = max(recentProviderNewest[prov] ?? dt, dt)
                }
            }
        }

        for (prov, info) in latestServedModelByProvider {
            if var cur = result[prov] {
                cur.model = info.model
                result[prov] = cur
            }
        }

        // 2. Read T3 SQLite statev2.sqlite in strict read-only mode
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3/userdata/statev2.sqlite").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let db else {
            // T3 database unavailable: Anti Gravity activity is still independent of it.
            if let state = antigravityState(now: now) {
                result["agy-cli"] = ProviderAmbientStatus(state: state, model: "Anti Gravity", threadTitle: "")
            }
            return result
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 150)

        func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, idx) else { return "" }
            return String(cString: c)
        }

        // Pending runtime requests (waiting for human confirmation / approval)
        var waitingThreads: Set<String> = []
        let reqSQL = """
        SELECT thread_id FROM orchestration_v2_projection_runtime_requests
        WHERE resolved_at IS NULL AND status NOT IN ('resolved', 'cancelled')
        LIMIT 10
        """
        var reqStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, reqSQL, -1, &reqStmt, nil) == SQLITE_OK {
            while sqlite3_step(reqStmt) == SQLITE_ROW {
                waitingThreads.insert(columnText(reqStmt, 0))
            }
            sqlite3_finalize(reqStmt)
        }

        // Prioritize all active/waiting runs so concurrent models aren't crowded out by recent completed rows.
        let runSQL = """
        SELECT r.thread_id, COALESCE(t.title, ''), r.provider, r.status,
               COALESCE(r.requested_at, ''), COALESCE(r.completed_at, ''), COALESCE(r.payload_json, '')
        FROM orchestration_v2_projection_runs r
        LEFT JOIN orchestration_v2_projection_threads t ON r.thread_id = t.thread_id
        ORDER BY CASE WHEN r.status IN ('running', 'starting', 'queued', 'waiting') THEN 0 ELSE 1 END,
                 r.requested_at DESC
        LIMIT 30
        """
        var activeThreadItemsByProvider: [String: [String: ActiveThreadItem]] = [:]
        var assignedProviderByThread: [String: String] = [:]
        var workingOrWaitingThreadsByProvider: [String: Set<String>] = [:]
        var runStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, runSQL, -1, &runStmt, nil) == SQLITE_OK {
            while sqlite3_step(runStmt) == SQLITE_ROW {
                let threadId = columnText(runStmt, 0)
                let rawTitle = columnText(runStmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
                let title = SeoulClaudeParser.redactEmails(in: rawTitle)
                let providerCol = columnText(runStmt, 2)
                let status = columnText(runStmt, 3)
                let reqAt = columnText(runStmt, 4)
                let compAt = columnText(runStmt, 5)
                let payload = columnText(runStmt, 6)

                var modelHint = ""
                if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
                   let sel = obj["modelSelection"] as? [String: Any],
                   let m = sel["model"] as? String {
                    modelHint = m
                }

                var targetProv = canonicalProvider(modelHint.isEmpty ? providerCol : modelHint)
                if targetProv != "factory" && targetProv != "codex" && targetProv != "agy-cli" {
                    // Route-group runs carry no concrete provider. Use the busiest provider of the last
                    // 90 s (newest wins ties), then the last 3 minutes, and only then give up.
                    let busiest = recentProviderCounts.max { a, b in
                        a.value != b.value ? a.value < b.value
                            : (recentProviderNewest[a.key] ?? .distantPast) < (recentProviderNewest[b.key] ?? .distantPast)
                    }?.key
                    targetProv = busiest ?? latestServedProvider ?? ""
                    if targetProv.isEmpty { continue }
                }

                // Dedupe threadId across providers: runSQL orders active first, then requested_at DESC.
                if let assigned = assignedProviderByThread[threadId], assigned != targetProv {
                    continue
                }

                let stateCandidate: AgentLightState? = {
                    if waitingThreads.contains(threadId) || status == "waiting" {
                        return .waiting
                    }
                    if status == "running" || status == "starting" || status == "queued" {
                        // Guard against orphaned running rows older than 20 minutes
                        if let dt = parseDate(reqAt), now.timeIntervalSince(dt) > 20 * 60 {
                            return nil
                        }
                        return .working
                    }
                    if status == "failed" {
                        if let dt = parseDate(compAt.isEmpty ? reqAt : compAt), now.timeIntervalSince(dt) <= 25 {
                            return .error
                        }
                    }
                    if status == "completed" {
                        if let dt = parseDate(compAt), now.timeIntervalSince(dt) <= 8 {
                            return .completed
                        }
                    }
                    return nil
                }()

                guard let sc = stateCandidate else { continue }
                assignedProviderByThread[threadId] = targetProv
                if sc == .working || sc == .waiting {
                    workingOrWaitingThreadsByProvider[targetProv, default: []].insert(threadId)
                }
                let cleanModel = SeoulClaudeParser.redactEmails(in: modelHint.isEmpty ? (latestServedModelByProvider[targetProv]?.model ?? "") : modelHint)
                let displayTitle = title.isEmpty ? (isChinese ? "未命名对话" : "Untitled thread") : title
                let item = ActiveThreadItem(
                    id: "t3|\(targetProv)|\(threadId)",
                    title: displayTitle,
                    state: sc,
                    model: cleanModel,
                    source: "t3",
                    threadId: threadId
                )
                if let existingItem = activeThreadItemsByProvider[targetProv]?[threadId] {
                    if Self.priority(sc) > Self.priority(existingItem.state) {
                        activeThreadItemsByProvider[targetProv, default: [:]][threadId] = item
                    }
                } else {
                    activeThreadItemsByProvider[targetProv, default: [:]][threadId] = item
                }
                let existing = result[targetProv]?.state ?? .idle
                if Self.priority(sc) > Self.priority(existing) {
                    let displayModel = latestServedModelByProvider[targetProv]?.model.isEmpty == false
                        ? SeoulClaudeParser.redactEmails(in: latestServedModelByProvider[targetProv]?.model ?? modelHint)
                        : cleanModel
                    result[targetProv] = ProviderAmbientStatus(
                        state: sc,
                        model: displayModel,
                        threadTitle: displayTitle,
                        activeCount: 0,
                        activeThreads: result[targetProv]?.activeThreads ?? []
                    )
                }
            }
            sqlite3_finalize(runStmt)
        }

        for (prov, byThread) in activeThreadItemsByProvider {
            let sorted = byThread.values.sorted { lhs, rhs in
                let lp = Self.priority(lhs.state)
                let rp = Self.priority(rhs.state)
                if lp != rp { return lp > rp }
                return lhs.title < rhs.title
            }
            var cur = result[prov] ?? ProviderAmbientStatus()
            cur.activeThreads = sorted
            cur.activeCount = workingOrWaitingThreadsByProvider[prov]?.count ?? 0
            if cur.threadTitle.isEmpty, let first = sorted.first {
                cur.threadTitle = first.title
            }
            result[prov] = cur
        }

        // Anti Gravity does not go through T3 or Magpie, so ask its own daemon.
        if let state = antigravityState(now: now) {
            var cur = result["agy-cli"] ?? ProviderAmbientStatus()
            let existing = cur.state
            let existingCount = cur.activeCount
            let nextCount = max(existingCount, (state == .working || state == .waiting) ? 1 : 0)
            let agyItem = ActiveThreadItem(
                id: "agy|daemon",
                title: isChinese ? "Anti Gravity 客户端对话" : "Anti Gravity Session",
                state: state,
                model: "Anti Gravity",
                source: "agy",
                threadId: ""
            )
            if !cur.activeThreads.contains(where: { $0.id == agyItem.id }) {
                cur.activeThreads.append(agyItem)
                cur.activeThreads.sort { lhs, rhs in
                    let lp = Self.priority(lhs.state)
                    let rp = Self.priority(rhs.state)
                    if lp != rp { return lp > rp }
                    return lhs.title < rhs.title
                }
            }
            if priority(state) > priority(existing) {
                cur.state = state
                cur.model = "Anti Gravity"
                if cur.threadTitle.isEmpty { cur.threadTitle = agyItem.title }
            }
            cur.activeCount = nextCount
            result["agy-cli"] = cur
        }
        return result
    }

    nonisolated private static func priority(_ s: AgentLightState) -> Int {
        switch s {
        case .idle: return 0
        case .completed: return 1
        case .working: return 2
        case .error: return 3
        case .waiting: return 4
        }
    }

    func evaluateQuotaAlerts() {
        // Codex alerts are owned exclusively by CodexHealthEvaluator to avoid duplicate popups.
        let enabled = Set(enabledModelSlots.map(\.provider))
        let filteredQuotas = quotas.filter { $0.provider != "codex" && enabled.contains($0.provider) }
        let activePlan = settings.showVpnPlan ? plan : nil
        let r = QuotaAlertTracker.evaluate(state: quotaAlertState, plan: activePlan, quotas: filteredQuotas,
                                           now: Date(), language: coreLanguage,
                                           resetFormatter: { L10n.reset($0, lang: self.settings.language) })
        if r.state != quotaAlertState {
            quotaAlertState = r.state
            Persist.save(quotaAlertState, Paths.quotaAlerts)
        }
        for a in r.alerts {
            record(title: a.title, detail: a.detail, at: Date().timeIntervalSince1970)
            triggerAlert(dedupeKey: a.key, title: a.title, detail: a.detail, priority: a.severe ? .severe : .warning,
                         sourceProvider: a.provider)
        }
    }

    private func pruneDisabledAlerts() {
        let enabled = Set(enabledModelSlots.map(\.provider))
        let codexDisabled = !settings.enableCodexAlerts || !enabled.contains("codex")
        let planDisabled = !settings.showVpnPlan
        let removed = alertQueue.filter { alert in
            guard let source = alert.sourceProvider else { return false }
            if source == "codex" { return codexDisabled }
            if source == "plan" { return planDisabled }
            return !enabled.contains(source)
        }
        if !removed.isEmpty {
            let removedKeys = Set(removed.map(\.dedupeKey))
            alertQueue.removeAll { removedKeys.contains($0.dedupeKey) }

            let quotaKeys = Set(removedKeys.filter { $0 == "plan" || $0.hasPrefix("quota|") })
            if !quotaKeys.isEmpty {
                let rearmed = QuotaAlertTracker.rearmKeys(quotaKeys, in: quotaAlertState)
                if rearmed != quotaAlertState {
                    quotaAlertState = rearmed
                    Persist.save(quotaAlertState, Paths.quotaAlerts)
                }
            }

            if codexDisabled && removed.contains(where: { $0.sourceProvider == "codex" }) {
                codexAlertState = CodexAlertState()
                Persist.save(codexAlertState, Paths.codexAlerts)
            }
        }
        if alertQueue.isEmpty {
            AlertPopupController.shared.dismiss()
        }
    }

    // MARK: Egress
    func localizedProxyText() -> String {
        let lang = settings.language
        if let proxy = systemProxy {
            return L10n.t("系统代理已开启 · \(proxy.displayAddress)", "System proxy on · \(proxy.displayAddress)", lang)
        }
        return L10n.t("系统代理未开启", "System proxy off", lang)
    }

    func refreshProxyStatus() {
        egressQueue.async {
            let out = Shell.run("/usr/sbin/scutil", ["--proxy"]).out
            let parsed = SystemProxyParser.parse(scutilOutput: out)
            DispatchQueue.main.async {
                self.systemProxy = parsed
                self.proxyText = self.localizedProxyText()
            }
        }
    }

    func checkEgressIfNeeded() {
        guard settings.autoEgressCheck else { return }
        if let last = lastEgressAttemptAt, Date().timeIntervalSince(last) < 60 { return }
        if chatgpt.status == .unchecked || claude.status == .unchecked || agy.status == .unchecked {
            checkEgress()
        }
    }

    func checkEgress() {
        guard agy.status != .checking, chatgpt.status != .checking else { return }
        lastEgressAttemptAt = Date()
        chatgpt.status = .checking
        claude.status = .checking
        agy.status = .checking
        let oixConnected = oix.isConnected
        let monitor = oixMonitor
        egressQueue.async { [weak self] in
            let out = Shell.run("/usr/sbin/scutil", ["--proxy"]).out
            let proxy = SystemProxyParser.parse(scutilOutput: out)
            DispatchQueue.main.async {
                guard let self else { return }
                self.systemProxy = proxy
                self.proxyText = self.localizedProxyText()
                if proxy != nil || oixConnected {
                    Task { @MainActor [weak self] in
                        let outcome = await monitor.checkAGY(proxy: proxy)
                        guard let self else { return }
                        switch outcome {
                        case .ok(let nodes):
                            self.agy = EgressResult(status: .ok, checkedAt: Date(), detail: nodes.joined(separator: L10n.isChinese(self.settings.language) ? "、" : ", "))
                        case .failed:
                            self.agy = EgressResult(status: .failed, checkedAt: Date())
                        case .unavailable:
                            self.agy = EgressResult(status: .notApplicable, checkedAt: Date())
                        }
                    }
                } else {
                    self.agy = EgressResult(status: .notApplicable, checkedAt: Date())
                }
            }
            let a = Self.probe("https://chatgpt.com/cdn-cgi/trace", proxy: proxy)
            let b = Self.probe("https://claude.ai/cdn-cgi/trace", proxy: proxy)
            DispatchQueue.main.async {
                self?.chatgpt = a
                self?.claude = b
            }
        }
    }

    func refreshNow() {
        refreshProxyStatus()
        loadPlan()
        loadModels()
        loadQuotas()
        loadCodexHealth(force: true)
        loadAgentAmbient()
        if settings.autoEgressCheck {
            checkEgress()
        }
        if settings.showVpnPlan {
            Task { [weak self, monitor = oixMonitor] in
                let reading = await monitor.sample()
                if Task.isCancelled { return }
                if let self, self.settings.showVpnPlan, self.oix != reading { self.oix = reading }
            }
        }
    }

    nonisolated static func probe(_ url: String, proxy: SystemProxyEndpoint?) -> EgressResult {
        var args: [String] = []
        if let proxy {
            args.append(contentsOf: ["--proxy", proxy.httpProxyURL, "--noproxy", ""])
        }
        args.append(contentsOf: ["--connect-timeout", "4", "--max-time", "10", "--max-filesize", "100000", "-sS", "-w", "\nHTTP=%{http_code}", url])
        let r = Shell.run("/usr/bin/curl", args, timeout: 13)
        let lines = r.out.split(separator: "\n").map(String.init)
        let loc = lines.first { $0.hasPrefix("loc=") }?.dropFirst(4)
        let http = lines.first { $0.hasPrefix("HTTP=") }.map { String($0.dropFirst(5)) } ?? ""
        if r.code == 0, let loc, http == "200" {
            return EgressResult(status: .ok, country: String(loc), checkedAt: Date(), detail: "HTTP 200")
        }
        return EgressResult(status: .failed, country: "", checkedAt: Date(), detail: r.code == 0 ? "HTTP \(http)" : "CONNECT_FAILED")
    }

    func configureEgressTimer() {
        egressTimer?.invalidate()
        egressTimer = nil
        guard settings.autoEgressCheck else { return }
        egressTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkEgress() }
        }
    }

    func saveSettings() {
        var copy = settings
        copy.modelSlots = ModelSlotConfig.normalized(copy.modelSlots)
        Persist.save(copy, Paths.settings)
        configureEgressTimer()
        configureOIXSampling()
        if settings.autoStart != lastAutoStart {
            LoginItem.apply(settings.autoStart)
            lastAutoStart = settings.autoStart
        }

        let renamed = quotas.map { card -> QuotaCard in
            var c = card
            c.title = displayTitle(for: c)
            return c
        }
        if renamed != quotas {
            quotas = renamed
        }

        let enabledNow = Set(enabledModelSlots.map(\.provider))
        let newlyEnabledProviders = enabledNow.subtracting(lastEnabledProviders)
        let vpnTurnedOn = settings.showVpnPlan && !lastShowVpnPlan
        let codexTurnedOn = (settings.enableCodexAlerts && enabledNow.contains("codex"))
            && !(lastEnableCodexAlerts && lastEnabledProviders.contains("codex"))
        let languageChanged = settings.language != lastLanguage

        lastShowVpnPlan = settings.showVpnPlan
        lastEnableCodexAlerts = settings.enableCodexAlerts
        lastEnabledProviders = enabledNow
        lastLanguage = settings.language

        let remoteKey = "\(settings.remoteClaudeHost.trimmingCharacters(in: .whitespacesAndNewlines))|\(settings.remoteClaudeScriptPath.trimmingCharacters(in: .whitespacesAndNewlines))"
        let remoteChanged = remoteKey != lastRemoteClaudeKey
        if remoteChanged {
            lastRemoteClaudeKey = remoteKey
            cachedSeoulSnapshot = nil
            rebuildModels()
            Task { [weak self, monitor = seoulMonitor] in
                await monitor.resetCache()
                await MainActor.run {
                    self?.loadQuotas()
                    self?.loadAgentAmbient()
                }
            }
        }
        if !settings.showVpnPlan {
            plan = nil
        } else if vpnTurnedOn {
            loadPlan()
        }
        if !settings.enableCodexAlerts || !slotConfig(for: "codex").enabled {
            codexHealth = nil
        } else if codexTurnedOn {
            loadCodexHealth(force: true)
        }
        if !remoteChanged && (!newlyEnabledProviders.isEmpty || languageChanged) {
            loadQuotas()
            loadAgentAmbient()
            rebuildModels()
        }
        pruneDisabledAlerts()
        proxyText = localizedProxyText()
        MenuBarController.shared.refreshAppearance()
    }

    func setShowFloatingWindow(_ on: Bool) {
        if settings.showFloatingWindow != on {
            settings.showFloatingWindow = on
            saveSettings()
        }
        FloatingController.shared.syncVisibility(store: self)
    }
}

enum Fmt {
    static func tokens(_ v: Int) -> String {
        v >= 1_000_000 ? String(format: "%.1fM", Double(v) / 1_000_000) : (v >= 1_000 ? String(format: "%.0fK", Double(v) / 1_000) : "\(v)")
    }
}

enum LoginItem {
    /// Native login item (System Settings → General → Login Items). Returns an error message on failure.
    @discardableResult
    static func apply(_ on: Bool) -> String? {
        guard Bundle.main.bundleIdentifier != nil else { return "Not running as an app bundle" }
        let service = SMAppService.mainApp
        do {
            if on, service.status != .enabled { try service.register() }
            if !on, service.status == .enabled { try service.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }
}
