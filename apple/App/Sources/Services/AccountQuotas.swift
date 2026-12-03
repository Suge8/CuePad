import CueStore
import Foundation
import Observation
#if os(macOS)
import CueBridge
#endif

/// 账号额度的唯一界面订阅，与额度刷新唯一的一份状态（`phase`）。
/// 同一批来源正在查就并进那一次；来源换了，等这一次查完再取最新来源快照，标识与查询使用同一批来源。自动触发在同一批来源没查到后 `cooldown` 内不再问，手动不受限。
/// 界面离开不取消已启动的共享查询，由查询自己记下终态；尚未启动的自动查询随页面取消。
/// 结果来自所等那一次的终态（Mac 直接问会话里的扩展；手机等投送请求写回，只有写回成功算查到），这里不另设时限。
/// 手机上传未获确认时重读请求：已有结果照用，有服务器锚点照原期限等；仍无锚点就结束本次刷新，原请求留给同步重试、下次查询复用。
/// 不设周期刷新；已有观测的新鲜程度不能证明清单没变化，所以每次触发都问。`items` 是库里的先后，摆出来的先后看在用与此刻剩多少，由显示处经 `QuotaMeter.ordered` 排。
/// 网关原观测时间只由 readAt 决定，读取清单不会刷新 Claude 的 /usage。
@Observable
final class AccountQuotas {
    enum Trigger { case automatic, manual }

    typealias Query = @MainActor () async -> ShownText?

    struct Batch {
        let key: [String]
        let query: Query
    }

    enum Phase: Equatable {
        case idle
        case running(key: [String], task: Task<ShownText?, Never>, after: ShownText?)
        case failed(ShownText, key: [String], at: Date)
    }

    static let cooldown: TimeInterval = 60

    private(set) var items: [AccountQuota] = []
    private(set) var phase: Phase = .idle

    func follow(_ store: CueStore, changed: ([AccountQuota]) async -> Void) async throws {
        for try await items in store.observe({ try $0.accountQuotas() }) where items != self.items {
            self.items = items
            await changed(items)
        }
    }

    @discardableResult
    func refresh(_ trigger: Trigger, batch: () -> Batch) async -> ShownText? {
        while true {
            if trigger == .automatic && Task.isCancelled { return nil }
            let batch = batch()
            if trigger == .automatic && batch.key.isEmpty { return nil }
            if case .running(let key, let task, _) = phase {
                if key == batch.key { return await task.value }
                _ = await task.value
                continue
            }
            var previous: ShownText?
            if case .failed(let reason, let key, let at) = phase {
                if trigger == .automatic && key == batch.key && Date.now.timeIntervalSince(at) < Self.cooldown { return nil }
                previous = reason
            }
            let task = Task {
                let failure = await batch.query()
                phase = failure.map { .failed($0, key: batch.key, at: .now) } ?? .idle
                return failure
            }
            phase = .running(key: batch.key, task: task, after: previous)
            return await task.value
        }
    }
}

extension AppServices {
    func startAccountQuotas() {
        follow(reporting: { .syncUnavailable(String(localized: "读取额度失败，额度不再更新：\(String(describing: $0))")) }) {
            try await self.accountQuotas.follow(self.store) { await self.alerts?.remind($0) }
        }
    }

    @discardableResult
    func refreshQuota(_ trigger: AccountQuotas.Trigger) async -> ShownText? {
        await accountQuotas.refresh(trigger) { quotaBatch }
    }

    var quotaRefreshKey: [String] { quotaBatch.key }

    /// 有没结束的会话正用着的号：会话自己报的模型连着号（`quota(in:)`），会话列表本来就在跟，不另订阅
    var quotasInUse: Set<UUID> {
        let quotas = accountQuotas.items
        return Set(sessionFeed.live.compactMap { $0.state.model?.quota(in: quotas)?.id })
    }

    #if os(macOS)
    private var quotaSessions: [Bridge.Slot] { bridge.slots.filter { $0.session.capabilities.contains(.quota) && !$0.session.upgrading } }

    /// 已接入、自己查得到额度的家（`AgentKind.reportsQuota`）
    private var quotaAgents: [AgentKind] { runtimes.keys.filter { $0.reportsQuota && isConnected($0) }.sorted { $0.rawValue < $1.rawValue } }

    private var quotaBatch: AccountQuotas.Batch {
        let sessions = quotaSessions, agents = quotaAgents
        let key = sessions.map { slot in
            let models = slot.session.availableModels + [slot.session.model].compactMap { $0 }
            return "\(slot.id)/\(models.map { "\($0.key.provider)/\($0.account?.source ?? $0.account?.scope ?? "")" }.sorted().joined(separator: "/"))"
        }.sorted() + agents.map(\.rawValue)
        return AccountQuotas.Batch(key: key) { await self.queryQuota(in: sessions, agents: agents) }
    }

    private func queryQuota(in sessions: [Bridge.Slot], agents: [AgentKind]) async -> ShownText? {
        guard !sessions.isEmpty || !agents.isEmpty else { return ShownText("这台 Mac 上没有在线的 Pi 会话") }
        async let fromSessions = queryQuota(in: sessions)
        var failure: ShownText?
        for agent in agents {
            do { try await runtimes[agent]?.refreshQuota() } catch { failure = failure ?? ShownText(error) }
        }
        return await fromSessions ?? failure
    }

    private func queryQuota(in sessions: [Bridge.Slot]) async -> ShownText? {
        await withTaskGroup(of: ShownText?.self) { group in
            for session in sessions {
                group.addTask { [bridge, id = session.id] in
                    do { try await bridge.refreshQuota(in: id); return nil }
                    catch { return ShownText(error) }
                }
            }
            var failure: ShownText?
            for await result in group { failure = failure ?? result }
            return failure
        }
    }
    #else
    /// 两类 Mac：有能报额度的会话在线的；库里记着自己查额度的家（`AgentKind.reportsQuota`）的额度的，这类没有会话可看，问之前先看它在不在线
    private var quotaBatch: AccountQuotas.Batch {
        let live = Set(sessionFeed.live.filter { $0.state.capabilities.contains(.quota) }.map(\.state.hostID))
        let own = Set(accountQuotas.items.filter { AgentKind.reportingQuota($0.provider) != nil }.map(\.hostID))
        let hosts = live.union(own).sorted()
        return AccountQuotas.Batch(key: hosts) { await self.queryQuota(on: hosts, live: live) }
    }

    private func queryQuota(on hosts: [String], live: Set<String>) async -> ShownText? {
        guard !hosts.isEmpty else { return ShownText("没有能查额度的 Mac") }
        return await withTaskGroup(of: ShownText?.self) { group in
            for host in hosts {
                group.addTask { [self] in
                    do {
                        if !live.contains(host) { guard try await store.macOnline(host) else { return nil } }
                        var request = try await store.requestQuotaRefresh(on: host)
                        if await sync?.send(recordNames: [request.id.uuidString.lowercased()]) != true {
                            guard let latest = try await store.latest(of: request) else { throw CueStoreError.notFound }
                            request = latest
                            if request.isOpen && request.serverAt == nil { return ShownText("请求尚未确认上传，联网后可重试") }
                        }
                        let done = if request.isOpen { try await store.outcome(of: request) } else { request }
                        guard done.status != .known(.succeeded) else { return nil }
                        return done.failure.map(ShownText.verbatim) ?? done.reason ?? ShownText("那台 Mac 没有写回结果")
                    } catch { return ShownText(error) }
                }
            }
            var failure: ShownText?
            for await result in group { failure = failure ?? result }
            return failure
        }
    }
    #endif
}
