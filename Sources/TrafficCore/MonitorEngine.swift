import Foundation

public enum Direction: String, Codable, Sendable, CaseIterable {
    case upload, download
}

public struct Counters: Codable, Equatable, Sendable {
    public var upload: UInt64
    public var download: UInt64
    public init(upload: UInt64, download: UInt64) {
        self.upload = upload
        self.download = download
    }
}

public struct Sample: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var upload: UInt64
    public var download: UInt64
    public var duration: Double { max(0, end - start) }

    public init(start: Double, end: Double, upload: UInt64, download: UInt64) {
        self.start = start
        self.end = end
        self.upload = upload
        self.download = download
    }

    public func bytes(_ d: Direction) -> UInt64 { d == .upload ? upload : download }
}

public enum Protection: String, Codable, Sendable {
    case monitoring, warning, paused, allowed, failed, stale
}

public struct Thresholds: Codable, Equatable, Sendable {
    public var uploadRate: Double
    public var downloadRate: Double
    public var warnSeconds: Double
    public var pauseAfterSeconds: Double
    public var shortBytes: UInt64
    public var longBytes: UInt64
    public var shortWindow: Double
    public var longWindow: Double
    public var cooldown: Double
    public var gapSeconds: Double
    public var recoverSeconds: Double
    public var nightUploadRate: Double
    public var nightLongBytes: UInt64

    public static let `default` = Thresholds(
        uploadRate: 1024 * 1024, downloadRate: 40 * 1024 * 1024,
        warnSeconds: 120, pauseAfterSeconds: 600,
        shortBytes: 512 * 1024 * 1024, longBytes: 1024 * 1024 * 1024,
        shortWindow: 300, longWindow: 900, cooldown: 900, gapSeconds: 45,
        recoverSeconds: 120, nightUploadRate: 512 * 1024, nightLongBytes: 512 * 1024 * 1024)

    public init(uploadRate: Double, downloadRate: Double, warnSeconds: Double, pauseAfterSeconds: Double,
                shortBytes: UInt64, longBytes: UInt64, shortWindow: Double, longWindow: Double,
                cooldown: Double, gapSeconds: Double, recoverSeconds: Double,
                nightUploadRate: Double, nightLongBytes: UInt64) {
        self.uploadRate = uploadRate
        self.downloadRate = downloadRate
        self.warnSeconds = warnSeconds
        self.pauseAfterSeconds = pauseAfterSeconds
        self.shortBytes = shortBytes
        self.longBytes = longBytes
        self.shortWindow = shortWindow
        self.longWindow = longWindow
        self.cooldown = cooldown
        self.gapSeconds = gapSeconds
        self.recoverSeconds = recoverSeconds
        self.nightUploadRate = nightUploadRate
        self.nightLongBytes = nightLongBytes
    }
}

public struct AlertEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case warning, recovered, pause, allowed, cumulative, gap }
    public var at: Double
    public var kind: Kind
    public var direction: Direction?
    public var bytes: UInt64
    public var seconds: Double
    public var rate: Double
    public var notify: Bool
    public var note: String

    public init(at: Double, kind: Kind, direction: Direction?, bytes: UInt64,
                seconds: Double, rate: Double, notify: Bool, note: String) {
        self.at = at
        self.kind = kind
        self.direction = direction
        self.bytes = bytes
        self.seconds = seconds
        self.rate = rate
        self.notify = notify
        self.note = note
    }
}

public struct MonitorState: Codable, Equatable, Sendable {
    public var at: Double = 0
    public var boot: String = ""
    public var counters: [String: Counters] = [:]
    public var samples: [Sample] = []
    public var protection: Protection = .monitoring
    public var anomalySince: [Direction: Double] = [:]
    public var recoverySince: [Direction: Double] = [:]
    public var warningSince: Double?
    public var allowUntil: Double?
    public var lastNotified: [String: Double] = [:]
    public var todayDate: String = ""
    public var todayUpload: UInt64 = 0
    public var todayDownload: UInt64 = 0
    public var todaySince: Double = 0
    public var coverageGap = false
    public var lastDelta: Counters = Counters(upload: 0, download: 0)
    public var lastDuration: Double = 0
    public var baseline = true
    public var pausedBy: Direction?
    public var resetInterfaces: [String] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case at, boot, counters, samples, protection, anomalySince, recoverySince, warningSince, allowUntil
        case lastNotified, todayDate, todayUpload, todayDownload, todaySince, coverageGap, lastDelta
        case lastDuration, baseline, pausedBy, resetInterfaces
    }
}

public struct Evaluation: Sendable {
    public var state: MonitorState
    public var events: [AlertEvent]
}

public enum MonitorEngine {
    public static func evaluate(_ old: MonitorState, counters: [String: Counters], boot: String,
                                now: Double, thresholds t: Thresholds, calendar: Calendar = .current,
                                idleSeconds: Double = 0) -> Evaluation {
        var state = old
        var events: [AlertEvent] = []
        let elapsed = now - old.at
        let first = old.counters.isEmpty || old.boot != boot || elapsed <= 0
        state.baseline = first
        state.at = now
        state.boot = boot
        state.counters = counters
        state.resetInterfaces = []
        state.coverageGap = false
        state.lastDelta = Counters(upload: 0, download: 0)
        state.lastDuration = max(0, elapsed)

        let date = Date(timeIntervalSince1970: now)
        let day = dayKey(date, calendar)
        let midnight = calendar.startOfDay(for: date).timeIntervalSince1970
        if state.todayDate != day {
            state.todayDate = day
            state.todayUpload = 0
            state.todayDownload = 0
            state.todaySince = max(midnight, first ? now : old.at)
        }

        if first {
            state.samples = []
            state.anomalySince = [:]
            state.recoverySince = [:]
            state.warningSince = nil
            if state.protection == .allowed, let until = state.allowUntil, now >= until {
                state.protection = .monitoring
                state.allowUntil = nil
                events.append(AlertEvent(at: now, kind: .allowed, direction: nil, bytes: 0, seconds: 0, rate: 0,
                                         notify: false, note: "临时放行已结束"))
            } else if state.protection != .paused && state.protection != .allowed {
                state.protection = .monitoring
            }
            return Evaluation(state: state, events: events)
        }

        var up: UInt64 = 0
        var down: UInt64 = 0
        var resets = Set<String>()
        for (name, c) in counters {
            guard let p = old.counters[name] else { resets.insert(name); continue }
            if c.upload >= p.upload { up += c.upload - p.upload } else { resets.insert(name) }
            if c.download >= p.download { down += c.download - p.download } else { resets.insert(name) }
        }
        state.resetInterfaces = resets.sorted()
        state.lastDelta = Counters(upload: up, download: down)

        if state.protection == .allowed, let until = state.allowUntil, now >= until {
            state.protection = .monitoring
            state.allowUntil = nil
            events.append(AlertEvent(at: now, kind: .allowed, direction: nil, bytes: 0, seconds: 0, rate: 0,
                                     notify: false, note: "临时放行已结束"))
        }

        let isGap = elapsed > t.gapSeconds
        state.coverageGap = isGap || !resets.isEmpty
        if isGap {
            state.samples = []
            state.anomalySince = [:]
            state.recoverySince = [:]
            state.warningSince = nil
            if max(up, down) >= t.longBytes {
                let dir: Direction = up >= down ? .upload : .download
                let bytes = max(up, down)
                events.append(AlertEvent(at: now, kind: .gap, direction: dir, bytes: bytes, seconds: elapsed,
                                         rate: Double(bytes) / max(1, elapsed), notify: state.protection != .allowed,
                                         note: "监测中断期间增量较大，可能包含休眠，时间范围不能精确定位"))
            }
        } else {
            let sample = Sample(start: old.at, end: now, upload: up, download: down)
            state.samples.append(sample)
            state.samples.removeAll { $0.end <= now - t.longWindow }
            let overlap = overlapFraction(from: old.at, to: now, midnight: midnight)
            state.todayUpload += UInt64(Double(up) * overlap)
            state.todayDownload += UInt64(Double(down) * overlap)
        }

        if state.protection == .allowed {
            state.anomalySince = [:]
            state.recoverySince = [:]
            state.warningSince = nil
            return Evaluation(state: state, events: events)
        }

        let hour = calendar.component(.hour, from: date)
        let night = idleSeconds >= 600 && (hour >= 23 || hour < 7)
        for direction in Direction.allCases where !isGap {
            let rate = rateOver(state.samples, direction: direction, window: min(60, t.shortWindow), now: now)
            var limit = direction == .upload ? t.uploadRate : t.downloadRate
            if night && direction == .upload { limit = min(limit, t.nightUploadRate) }
            if rate >= limit {
                state.recoverySince[direction] = nil
                if state.anomalySince[direction] == nil { state.anomalySince[direction] = now }
            } else if state.anomalySince[direction] != nil {
                if state.recoverySince[direction] == nil { state.recoverySince[direction] = now }
                if now - (state.recoverySince[direction] ?? now) >= t.recoverSeconds {
                    state.anomalySince[direction] = nil
                    state.recoverySince[direction] = nil
                    if state.anomalySince.isEmpty && state.protection == .warning {
                        state.protection = .monitoring
                        state.warningSince = nil
                        events.append(AlertEvent(at: now, kind: .recovered, direction: direction, bytes: 0, seconds: 0,
                                                 rate: rate, notify: false, note: "流量已恢复，取消倒计时"))
                    }
                }
            }
            if let since = state.anomalySince[direction], now - since >= t.warnSeconds,
               state.protection == .monitoring || state.protection == .warning {
                if state.protection == .monitoring {
                    state.protection = .warning
                    state.warningSince = since
                }
                if canNotify("warn-\(direction.rawValue)", state: state, now: now, cooldown: t.cooldown) {
                    state.lastNotified["warn-\(direction.rawValue)"] = now
                    events.append(AlertEvent(at: now, kind: .warning, direction: direction,
                                             bytes: windowBytes(state.samples, direction, t.shortWindow, now), seconds: now - since,
                                             rate: rate, notify: true, note: "持续高速传输，已开始倒计时"))
                }
            }
            if let since = state.anomalySince[direction], now - since >= t.pauseAfterSeconds,
               state.protection != .paused {
                state.protection = .paused
                state.pausedBy = direction
                events.append(AlertEvent(at: now, kind: .pause, direction: direction,
                                         bytes: windowBytes(state.samples, direction, t.longWindow, now),
                                         seconds: now - since, rate: rate, notify: true,
                                         note: "达到持续时长，等待执行暂停并报告结果"))
            }
            var cumulativeLimit = t.longBytes
            if night && direction == .upload { cumulativeLimit = min(cumulativeLimit, t.nightLongBytes) }
            let short = windowBytes(state.samples, direction, t.shortWindow, now)
            let long = windowBytes(state.samples, direction, t.longWindow, now)
            if short >= t.shortBytes || long >= cumulativeLimit,
               canNotify("cum-\(direction.rawValue)", state: state, now: now, cooldown: t.cooldown) {
                state.lastNotified["cum-\(direction.rawValue)"] = now
                events.append(AlertEvent(at: now, kind: .cumulative, direction: direction, bytes: max(short, long),
                                         seconds: short >= t.shortBytes ? t.shortWindow : t.longWindow,
                                         rate: rate, notify: true, note: "窗口累计量较高"))
            }
        }
        return Evaluation(state: state, events: events)
    }

    public static func allow(_ old: MonitorState, now: Double, minutes: Double) -> MonitorState {
        allowUntil(old, until: now + minutes * 60)
    }

    public static func allowIndefinitely(_ old: MonitorState) -> MonitorState {
        allowUntil(old, until: nil)
    }

    public static func allowUntil(_ old: MonitorState, until: Double?) -> MonitorState {
        var s = old
        s.protection = .allowed
        s.allowUntil = until
        s.anomalySince = [:]
        s.recoverySince = [:]
        s.warningSince = nil
        s.pausedBy = nil
        return s
    }

    public static func nextMidnight(after now: Double, calendar: Calendar = .current) -> Double {
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
        return calendar.date(byAdding: .day, value: 1, to: start)?.timeIntervalSince1970 ?? (now + 86400)
    }

    public static func resumeAfterManualRelease(_ old: MonitorState) -> MonitorState {
        var s = old
        s.protection = .monitoring
        s.allowUntil = nil
        s.pausedBy = nil
        s.anomalySince = [:]
        s.recoverySince = [:]
        s.warningSince = nil
        return s
    }

    public static func rateOver(_ samples: [Sample], direction: Direction, window: Double, now: Double) -> Double {
        let bytes = windowBytes(samples, direction, window, now)
        let covered = samples.reduce(0.0) { $0 + max(0, min($1.end, now) - max($1.start, now - window)) }
        return covered > 0 ? Double(bytes) / covered : 0
    }

    public static func windowBytes(_ samples: [Sample], _ d: Direction, _ window: Double, _ now: Double) -> UInt64 {
        var total = 0.0
        for s in samples where s.duration > 0 {
            let overlap = max(0, min(s.end, now) - max(s.start, now - window))
            total += Double(s.bytes(d)) * overlap / s.duration
        }
        return UInt64(max(0, total.rounded()))
    }

    static func canNotify(_ key: String, state: MonitorState, now: Double, cooldown: Double) -> Bool {
        guard let last = state.lastNotified[key] else { return true }
        return now - last >= cooldown
    }

    static func overlapFraction(from start: Double, to end: Double, midnight: Double) -> Double {
        guard end > start else { return 0 }
        return min(1, max(0, (end - max(start, midnight)) / (end - start)))
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
