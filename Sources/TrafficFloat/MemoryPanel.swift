import Foundation
import SwiftUI
import TrafficCore

enum MemoryFeed {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/flow-memory")
    static func local() -> FlowMemory? {
        guard let file = try? FileHandle(forReadingFrom: root.appendingPathComponent("flow.json")) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 16385) else { return nil }
        return FlowMemory.decode(data)
    }
    static var peer: String? {
        guard let host = try? String(contentsOf: root.appendingPathComponent("peer"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), FlowPeer.arguments(host) != nil else { return nil }
        return host
    }
    static func remote(_ host: String) -> FlowMemory? {
        guard let args = FlowPeer.arguments(host), peer == host else { return nil }
        let r = Shell.run("/usr/bin/ssh", args, timeout: 8)
        return r.code == 0 ? FlowMemory.decode(Data(r.out.utf8)) : nil
    }
}

struct MemoryPanel: View {
    @ObservedObject var store: TrafficStore
    private var lang: AppLanguage { store.settings.language }
    private func t(_ zh: String, _ en: String) -> String { L10n.t(zh, en, lang) }
    private func size(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }

    var body: some View {
        if store.localMemory != nil || store.peerMemory != nil || store.memoryEnabled {
            TimelineView(.periodic(from: .now, by: 10)) { tick in
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        card(t("本机", "Local"), store.localMemory, tick.date).frame(minWidth: 265)
                        if store.peerEnabled { card(t("对端","Peer"), store.peerMemory, tick.date, remote: true).frame(minWidth: 265) }
                    }
                    VStack(spacing: 6) {
                        card(t("本机", "Local"), store.localMemory, tick.date)
                        if store.peerEnabled { card(t("对端","Peer"), store.peerMemory, tick.date, remote: true) }
                    }
                }
            }
        }
    }

    private func card(_ host: String, _ m: FlowMemory?, _ date: Date, remote: Bool = false) -> some View {
        let offline = remote && store.peerOffline
        let fresh = !offline && m?.fresh(Int(date.timeIntervalSince1970), remote: remote) == true
        let level = fresh ? m?.level : nil
        let color: Color = level == 4 ? .red : level == 2 ? .orange : level == 1 ? .green : .secondary
        let state = offline ? t("离线","Offline") : m == nil ? t("无数据","Unavailable") : !fresh ? t("已过期","Stale") :
            level == 1 ? t("正常","Normal") : level == 2 ? t("偏高","High") : level == 4 ? t("严重","Critical") : t("未知","Unknown")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "memorychip")
                Text(host + t(" 内存"," RAM")).bold()
                Text(state).foregroundStyle(color)
                Spacer()
                if fresh { Text(size(m?.ramGiB) + " GiB · Swap " + size(m?.swapGiB) + " GiB").foregroundStyle(.secondary) }
            }
            if let m {
                HStack {
                    Text(t("上次采样", "Last sample"))
                    Text(Date(timeIntervalSince1970: TimeInterval(m.at)), format: .dateTime.month().day().hour().minute().second())
                }.foregroundStyle(.secondary)
            }
            if fresh, let top = m?.top, !top.isEmpty {
                ForEach(top.indices, id: \.self) { i in
                    HStack(spacing: 5) {
                        Text(verbatim: top[i].name).lineLimit(1).truncationMode(.middle)
                        Text("#" + String(top[i].pid)).foregroundStyle(.secondary)
                        Spacer()
                        Text(size(top[i].gib) + " GiB").fontWeight(.medium)
                    }
                }
            } else {
                Text(fresh ? t("进程数据暂缺","Process data unavailable") : t("等待巡检更新","Waiting for a fresh sample")).foregroundStyle(.secondary)
            }
        }
        .font(.caption2.monospacedDigit()).padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9))
    }
}
