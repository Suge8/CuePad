#if os(iOS)
import CryptoKit
import Foundation
import Network
import Synchronization
import UIKit

/// 手机、iPad 开着的一个活预览去 Mac 的路，看得见的这一段一份（`run`，预览面板的 task，收起、进后台就结束）：向 Mac 要隧道的入口（`LiveRemote.watch(open:)`），
/// 拿到后同时连 Mac 报来的每个局域网地址、只验票（端口 0），最先通的交给代理（`LiveTunnel.Proxy`）：局域网地址的页面经它的 SOCKS 口，localhost 的经它照搬到手机回环上的同号口（`mirror`）。
/// 本地网络权限的弹窗出在这里第一次连局域网地址时：只有点开预览才走到这里，会话页本身只经中转问、不碰局域网。
/// 连不上时每 `retry` 再试一次，直到通了或预览收起：允许权限、回到 Wi-Fi、Mac 醒来都不用动手。
@Observable
final class LiveLink {
    enum State: Equatable {
        case asking, ready
        case trouble(LiveTrouble)
    }

    private(set) var state = State.asking
    var trouble: LiveTrouble? {
        switch state {
        case .asking: .asking
        case .ready: nil
        case .trouble(let trouble): trouble
        }
    }

    @ObservationIgnored let proxy: LiveTunnel.Proxy
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var entrance: LiveSignal.Entrance?
    @ObservationIgnored private var route: UUID?
    @ObservationIgnored private var answer: () -> LiveRemote.Pages? = { nil }
    private var mirrored = LiveTunnel.Proxy.Mirrored()

    private static func mirror(_ url: URL) -> UInt16? {
        guard let host = url.host(percentEncoded: false), LiveTunnel.Proxy.isMac(host, addresses: []) else { return nil }
        return UInt16(exactly: url.port ?? (url.scheme == "https" ? 443 : 80))
    }

    private var served: [URL] {
        let pages = answer()?.pages ?? []
        #if targetEnvironment(simulator)
        return pages  // 模拟器不照搬：它和 Mac 共用回环
        #else
        return pages.filter { Self.mirror($0).map(mirrored.open.contains) ?? true }
        #endif
    }

    func taken(_ address: URL?) -> LiveTrouble? {
        state == .ready && address.flatMap(Self.mirror).map(mirrored.taken.contains) == true ? .taken : nil
    }

    static let retry = Duration.seconds(3)
    /// 连一个地址最多等多久：同一网段里连不上多半是路由器不让设备互连（访客网络），不再等下去。
    static let reach = Duration.seconds(3)

    init() throws { proxy = try LiveTunnel.Proxy() }

    func run(_ preview: LivePreview, host: String, remote: LiveRemote, previews: LivePreviews, key: @escaping @MainActor () -> SymmetricKey?) async {
        let sessionID = preview.sessionID
        answer = { [weak remote] in remote?.answers[sessionID] }
        defer {
            connecting?.cancel()
            proxy.cancel()
            preview.serve(nil)
        }
        guard let port = try? await proxy.start() else { return state = .trouble(.isolated) }
        preview.dataStore.proxyConfigurations = [proxy.configuration(port: port)]
        let broken = proxy.broken
        await withDiscardingTaskGroup { group in
            group.addTask { await remote.watch(sessionID, on: host, open: true) }
            group.addTask { await self.mend(broken, preview, sessionID: sessionID, remote: remote, key: key) }
            group.addTask { await self.remirror(preview) }
            for await seen in Observations({
                Seen(answer: remote.answers[sessionID], offline: remote.offline.contains(sessionID), unreached: remote.unreached(sessionID))
            }) {
                follow(seen, preview, previews, key: key)
            }
        }
    }

    private func mend(_ broken: AsyncStream<LiveTunnel.Break>, _ preview: LivePreview, sessionID: String, remote: LiveRemote,
                      key: @escaping @MainActor () -> SymmetricKey?) async {
        for await report in broken where report.route == route {
            if report.answer == .ticket { remote.renew(sessionID) } else if let entrance { connect(entrance, preview, key: key) }
        }
    }

    private func remirror(_ preview: LivePreview) async {
        for await next in proxy.mirrored where next != mirrored {
            mirrored = next
            if state == .ready { preview.serve(served) }
        }
    }

    private struct Seen: Equatable, Sendable {
        let answer: LiveRemote.Pages?
        let offline: Bool
        let unreached: LiveTrouble?
    }

    private func follow(_ seen: Seen, _ preview: LivePreview, _ previews: LivePreviews, key: () -> SymmetricKey?) {
        if seen.offline { return lose(.offline, preview) }
        guard let answer = seen.answer else {
            if let unreached = seen.unreached, unreached != .asking { return lose(unreached, preview) }
            if entrance != nil { lose(.gone, preview) } else if case .trouble(let trouble) = state, trouble.keepsFromAsking { state = .asking }
            return
        }
        proxy.mirror(Set((answer.door?.ports ?? []).compactMap { UInt16(exactly: $0) }.filter { $0 != 0 }))
        previews.follow(preview, answer, showing: true)
        if answer.doorFailed { return lose(.doorFailed, preview) }
        if state == .ready { preview.serve(served) }
        guard let next = answer.door?.entrance, next != entrance else { return }
        entrance = next
        connect(next, preview, key: key)
    }

    private func lose(_ trouble: LiveTrouble, _ preview: LivePreview) {
        connecting?.cancel()
        entrance = nil
        route = nil
        proxy.use(nil)
        preview.serve([])
        state = .trouble(trouble)
    }

    private func connect(_ entrance: LiveSignal.Entrance, _ preview: LivePreview, key: () -> SymmetricKey?) {
        connecting?.cancel()
        guard let key = key() else { return state = .trouble(.offline) }
        connecting = Task {
            while !Task.isCancelled {
                let reached = await Self.reach(entrance, key: key)
                guard !Task.isCancelled else { return }
                switch reached {
                case .mac(let mac):
                    let addresses = Set(entrance.addresses.map(\.host))
                    let next = LiveTunnel.Route(key: key, ticket: entrance.ticket, mac: mac, addresses: addresses)
                    route = next.id
                    proxy.use(next)
                    preview.tunneled = addresses
                    preview.linked(served)
                    state = .ready
                    return
                case .trouble(.denied) where UIApplication.shared.applicationState != .active:
                    // 权限框挂着（应用这时不在活动状态）系统就把连接报成没给权限：他还没答，不亮"没有本地网络权限"；答完回来马上再探。
                    // 实测等着重试的那一下，点了允许还要看十来秒"没有本地网络权限"
                    for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) { break }  // 晚订：上一行刚看过还没回到活动状态，中间没让出主线程
                    continue
                case .trouble(let trouble):
                    preview.serve([])
                    state = .trouble(trouble)
                }
                try? await Task.sleep(for: Self.retry)
            }
        }
    }

    private enum Reached: Sendable {
        case mac(NWEndpoint)
        case trouble(LiveTrouble)
    }

    private enum Probe: Sendable {
        case open(NWEndpoint)
        case denied, failed
    }

    private nonisolated static func reach(_ entrance: LiveSignal.Entrance, key: SymmetricKey) async -> Reached {
        let mine = LiveTunnel.localAddresses()
        guard !mine.isEmpty else { return .trouble(.noWiFi) }
        var denied = false
        let found: NWEndpoint? = await withTaskGroup(of: Probe.self) { group in
            for address in entrance.addresses {
                group.addTask { await probe(.hostPort(host: .init(address.host), port: .init(rawValue: entrance.port)!), key: key, ticket: entrance.ticket) }
            }
            for await result in group {
                switch result {
                case .open(let mac):
                    group.cancelAll()
                    return mac
                case .denied: denied = true
                case .failed: break
                }
            }
            return nil
        }
        if let found { return .mac(found) }
        if denied { return .trouble(.denied) }
        let together = mine.contains { mine in entrance.addresses.contains(where: mine.shares) }
        return .trouble(together ? .isolated : .apart)
    }

    private nonisolated static func probe(_ mac: NWEndpoint, key: SymmetricKey, ticket: Data) async -> Probe {
        let connection = NWConnection(to: mac, using: LiveTunnel.parameters(key: key))
        defer { connection.cancel() }
        let denied = Mutex(false)
        do {
            try await connection.established(within: reach) { if $0 == .localNetworkDenied { denied.withLock { $0 = true } } }
            try await connection.write(LiveTunnel.Request(ticket: ticket, host: "", port: 0).encoded)
            let answer = try await connection.bounded(reach) { try await connection.read(1) }
            return answer.first == LiveTunnel.Answer.open.rawValue ? .open(mac) : .failed
        } catch {
            return denied.withLock { $0 } ? .denied : .failed
        }
    }
}
#endif
