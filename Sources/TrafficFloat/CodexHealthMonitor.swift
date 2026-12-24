import Foundation
import TrafficCore

struct CodexHealthInputs: Sendable {
    var pool: CodexPoolStatus
    var quotasByUser: [String: CodexAccountQuota]
    var caps: CodexCapConfig
    var recent429: CodexRecent429
    var checkedAt: Date
    var isPreview: Bool = false
    var deferEvaluation: Bool = false
    var magpieAvailable: Bool = true
}

actor CodexHealthMonitor {
    private var inFlight: Task<CodexHealthInputs, Never>?
    private var inFlightID = 0
    private var lastFetchAt: Date?
    private var lastResult: CodexHealthInputs?
    private var lastGoodPool: CodexPoolStatus?
    private var consecutivePoolReadFailures = 0

    var lastCheckedAt: Date? { lastFetchAt }

    private struct RawFetchOutcome: Sendable {
        var inputs: CodexHealthInputs
        var poolSucceeded: Bool
        var rawPoolError: String?
    }

    func fetch(gatewayQuotasData: Data? = nil, force: Bool = false, isChinese: Bool = true) async -> CodexHealthInputs {
        if let existing = inFlight {
            let priorID = inFlightID
            let prior = await existing.value
            if !force {
                return prior
            }
            if let second = inFlight, inFlightID != priorID {
                return await second.value
            }
        }
        let now = Date()
        if !force, let lastFetchAt, let lastResult, now.timeIntervalSince(lastFetchAt) < 10 {
            return lastResult
        }

        let priorGoodPool = lastGoodPool
        inFlightID += 1
        let myID = inFlightID
        let task = Task<CodexHealthInputs, Never> {
            let checkedAt = Date()
            if let preview = ProcessInfo.processInfo.environment["TRAFFICFLOAT_PREVIEW_CODEX"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !preview.isEmpty {
                return Self.previewInputs(mode: preview, now: checkedAt)
            }

            let outcome = await Task.detached(priority: .utility) { () -> RawFetchOutcome in
                let home = FileManager.default.homeDirectoryForCurrentUser
                let magpieBin = home.appendingPathComponent(".local/bin/magpie").path
                let magpieDir = home.appendingPathComponent(".config/magpie", isDirectory: true)
                let providersURL = magpieDir.appendingPathComponent("providers.json")
                let quotasURL = magpieDir.appendingPathComponent("quotas.json")
                let routingDir = magpieDir.appendingPathComponent("routing", isDirectory: true)
                let usageURL = magpieDir.appendingPathComponent("usage.jsonl")

                // Skip silently when Magpie CLI isn't installed so new users don't get false red alerts.
                guard FileManager.default.isExecutableFile(atPath: magpieBin) else {
                    return RawFetchOutcome(
                        inputs: CodexHealthInputs(
                            pool: CodexPoolStatus(),
                            quotasByUser: [:],
                            caps: CodexCapConfig(),
                            recent429: CodexRecent429(),
                            checkedAt: checkedAt,
                            magpieAvailable: false
                        ),
                        poolSucceeded: false,
                        rawPoolError: nil
                    )
                }

                // 1. Read pool status via Magpie CLI (never reads credentials).
                let poolRes = Shell.run(magpieBin, ["provider", "pool", "codex"], timeout: 8)
                let pool: CodexPoolStatus
                let poolSucceeded: Bool
                let rawPoolError: String?
                if poolRes.code == 0 {
                    let parsed = CodexPoolStatus.parse(cliOutput: poolRes.out)
                    if parsed.onAccounts.isEmpty && parsed.offAccounts.isEmpty {
                        let msg = isChinese ? "账号池输出为空或格式无法识别" : "Pool output empty or unrecognized"
                        pool = CodexPoolStatus(readError: msg)
                        poolSucceeded = false
                        rawPoolError = msg
                    } else {
                        pool = parsed
                        poolSucceeded = true
                        rawPoolError = nil
                    }
                } else {
                    let msg: String
                    if poolRes.code == -1 {
                        msg = isChinese ? "magpie provider pool codex 超时" : "magpie provider pool codex timed out"
                    } else {
                        msg = isChinese ? "magpie provider pool codex 返回退出码 \(poolRes.code)" : "magpie provider pool codex exited with code \(poolRes.code)"
                    }
                    pool = CodexPoolStatus(readError: msg)
                    poolSucceeded = false
                    rawPoolError = msg
                }

                // 2. Read only cap settings from providers.json.
                let caps: CodexCapConfig
                if let pData = try? Data(contentsOf: providersURL) {
                    caps = CodexCapConfig.parse(providersJSON: pData)
                } else {
                    caps = CodexCapConfig()
                }

                // 3. Parse and merge quotas per account, falling back when any enabled account is missing or stale.
                let activePoolForFreshness = poolSucceeded ? pool : (priorGoodPool ?? pool)
                var quotasByUser: [String: CodexAccountQuota] = [:]
                if let gatewayQuotasData, !gatewayQuotasData.isEmpty {
                    quotasByUser = CodexHealthEvaluator.parseQuotas(data: gatewayQuotasData, now: checkedAt)
                }
                if quotasByUser.isEmpty || CodexHealthEvaluator.needsFresherQuotas(for: activePoolForFreshness.onAccounts, quotasByUser: quotasByUser) {
                    if let fileData = try? Data(contentsOf: quotasURL) {
                        let fromFile = CodexHealthEvaluator.parseQuotas(data: fileData, now: checkedAt)
                        quotasByUser = CodexHealthEvaluator.mergeQuotas(quotasByUser, with: fromFile)
                    }
                }
                if quotasByUser.isEmpty || CodexHealthEvaluator.needsFresherQuotas(for: activePoolForFreshness.onAccounts, quotasByUser: quotasByUser) {
                    let qRes = Shell.run(magpieBin, ["quota", "codex", "--json"], timeout: 10)
                    if qRes.code == 0, let qData = qRes.out.data(using: .utf8) {
                        let fromCLI = CodexHealthEvaluator.parseQuotas(data: qData, now: checkedAt)
                        quotasByUser = CodexHealthEvaluator.mergeQuotas(quotasByUser, with: fromCLI)
                    }
                }

                // 4. Scan routing logs and usage.jsonl for unrecovered Codex 429s in last 15 min.
                let recent429 = CodexHealthEvaluator.scanRecent429(
                    routingDir: routingDir,
                    usageFile: usageURL,
                    now: checkedAt
                )

                return RawFetchOutcome(
                    inputs: CodexHealthInputs(
                        pool: pool,
                        quotasByUser: quotasByUser,
                        caps: caps,
                        recent429: recent429,
                        checkedAt: checkedAt
                    ),
                    poolSucceeded: poolSucceeded,
                    rawPoolError: rawPoolError
                )
            }.value

            return self.reconcilePoolRead(outcome, isChinese: isChinese)
        }

        inFlight = task
        let result = await task.value
        if inFlightID == myID {
            inFlight = nil
        }
        if !result.deferEvaluation {
            lastFetchAt = result.checkedAt
            lastResult = result
        }
        return result
    }

    private func reconcilePoolRead(_ outcome: RawFetchOutcome, isChinese: Bool) -> CodexHealthInputs {
        if !outcome.inputs.magpieAvailable {
            consecutivePoolReadFailures = 0
            return outcome.inputs
        }
        if outcome.poolSucceeded {
            consecutivePoolReadFailures = 0
            lastGoodPool = outcome.inputs.pool
            return outcome.inputs
        }
        consecutivePoolReadFailures += 1
        var adjusted = outcome.inputs
        if consecutivePoolReadFailures < CodexHealthEvaluator.poolReadFailureThreshold {
            if let lastGoodPool {
                adjusted.pool = lastGoodPool
            } else {
                // First single read failed with no baseline yet: wait for a second consecutive failure.
                adjusted.deferEvaluation = true
            }
        } else {
            adjusted.pool = CodexPoolStatus(readError: outcome.rawPoolError ?? (isChinese ? "账号池读取失败" : "Failed to read pool status"))
        }
        return adjusted
    }

    private static func previewInputs(mode: String, now: Date) -> CodexHealthInputs {
        let acct1 = "preview-1@example.invalid"
        let acct2 = "preview-2@example.invalid"
        let capCfg = CodexCapConfig(
            accountCaps: [:],
            accountWindowCaps: [acct2: ["7 days": 70]],
            capCareful: true
        )
        switch mode {
        case "blocked":
            return CodexHealthInputs(
                pool: CodexPoolStatus(onAccounts: [acct2], offAccounts: [acct1]),
                quotasByUser: [
                    acct1: CodexAccountQuota(
                        user: acct1, plan: "pro", readAt: now.addingTimeInterval(-30), ageSeconds: 30,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: now.addingTimeInterval(86400 * 3))]
                    ),
                    acct2: CodexAccountQuota(
                        user: acct2, plan: "pro", readAt: now.addingTimeInterval(-20), ageSeconds: 20,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 85, resetsAt: now.addingTimeInterval(86400 * 2))]
                    ),
                ],
                caps: capCfg,
                recent429: CodexRecent429(
                    active: true, count: 3, codexAgentCount: 1, magpieToolCount: 2,
                    latest429: now.addingTimeInterval(-120), latest200: nil, lastError: "every account at its usage cap"
                ),
                checkedAt: now,
                isPreview: true
            )
        case "429":
            return CodexHealthInputs(
                pool: CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2]),
                quotasByUser: [
                    acct1: CodexAccountQuota(
                        user: acct1, plan: "pro", readAt: now.addingTimeInterval(-20), ageSeconds: 20,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: now.addingTimeInterval(86400 * 3))]
                    )
                ],
                caps: capCfg,
                recent429: CodexRecent429(
                    active: true, count: 2, codexAgentCount: 1, magpieToolCount: 1,
                    latest429: now.addingTimeInterval(-90), latest200: nil, lastError: "429 rate limit"
                ),
                checkedAt: now,
                isPreview: true
            )
        case "nearcap":
            return CodexHealthInputs(
                pool: CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2]),
                quotasByUser: [
                    acct1: CodexAccountQuota(
                        user: acct1, plan: "pro", readAt: now.addingTimeInterval(-20), ageSeconds: 20,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 82, resetsAt: now.addingTimeInterval(86400 * 3))]
                    )
                ],
                caps: capCfg,
                recent429: CodexRecent429(),
                checkedAt: now,
                isPreview: true
            )
        default:
            return CodexHealthInputs(
                pool: CodexPoolStatus(onAccounts: [acct1], offAccounts: [acct2]),
                quotasByUser: [
                    acct1: CodexAccountQuota(
                        user: acct1, plan: "pro", readAt: now.addingTimeInterval(-20), ageSeconds: 20,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 41, resetsAt: now.addingTimeInterval(86400 * 3))]
                    ),
                    acct2: CodexAccountQuota(
                        user: acct2, plan: "pro", readAt: now.addingTimeInterval(-20), ageSeconds: 20,
                        windows: [QuotaWindow(name: "7 days", usedPercent: 85, resetsAt: now.addingTimeInterval(86400 * 2))]
                    ),
                ],
                caps: capCfg,
                recent429: CodexRecent429(),
                checkedAt: now,
                isPreview: true
            )
        }
    }
}
