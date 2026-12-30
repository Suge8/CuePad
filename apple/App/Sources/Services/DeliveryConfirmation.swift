#if os(macOS)
import CueBridge
import CueStore
import Foundation

/// 对 Pi 会话说的一句送到了没有，只由会话记录说了算（`CueStore.trace`）：里面有它的编号就是送到了。没有、接它的连接又断了，就以同一个编号再交一次：
/// 扩展认得编号（`Session.takesAgain`），落进去过的、还在手上的都不会再开一轮。所以断线、重新载入、Agent 或 CuePad 重开之后都自己接着办，不用他判断。
struct DeliveryConfirmation {
    let store: CueStore
    let bridge: Bridge
    /// 以原来的编号再交一次，会话睡着就叫醒；交回接它的那条连接
    let hand: @MainActor (DeliveryRequest, _ session: String) async throws -> CueBridge.Session.ID

    /// 连着断几次还没落进去，就不再交：多半是这句话一到它就退出
    private static let attempts = 4
    private static let pause: Duration = .seconds(1)

    /// 刚交给 `connection` 的（nil 是交的时候断了）：跟到有结论。
    func follow(_ session: String, through connection: CueBridge.Session.ID?) -> DeliveryOutcome {
        .confirming { request in await settle(request, in: session, through: connection) }
    }

    /// CuePad 上次没跟完的。已经说过说不准的（旧版本留下的，或 Agent 一直不出声的）只对账，不再交：那是早先的话。
    func recover(_ request: DeliveryRequest) async -> DeliveryOutcome {
        do {
            guard request.mode == .known(.send) || request.mode == .known(.start), let session = try await session(of: request),
                  try await agent(of: session)?.confirmsFromHistory == true else { return .unconfirmed(DeliveryRequest.interruptedReason) }
            guard request.status == .known(.unconfirmed) else { return follow(session, through: nil) }
            return .confirming { request in await reconcile(request, in: session) }
        } catch { return unreadable(error) }
    }

    private func session(of request: DeliveryRequest) async throws -> String? {
        if let ref = request.target.ref { return ref }
        guard let token = request.launch?.token else { return nil }
        return try await store.sessionPage(.init(launchToken: token, limit: 1)).items.first?.state.sessionID
    }

    private func agent(of session: String) async throws -> AgentKind? {
        if let live = bridge.session(sessionID: session) { return live.agent }
        return try await store.indexedSession(session)?.agent
    }

    private func reconcile(_ request: DeliveryRequest, in session: String) async -> DeliveryOutcome {
        do {
            if let settled = try await verdict(request, in: session) { return settled }
            return bridge.session(sessionID: session).map(\.state.hasPendingWork) == true ? .unconfirmed(request.reason ?? Speech.unconfirmedReason) : .failed(DeliveryRequest.lostReason)
        } catch { return unreadable(error) }
    }

    private func settle(_ request: DeliveryRequest, in session: String, through first: CueBridge.Session.ID?) async -> DeliveryOutcome {
        var connection = first, drops = 0
        do {
            while true {
                // 先看连接、后读记录：读的时候断了，`hold` 当场知道，回来再读一遍，不拿断开之前读的当准
                let changes = bridge.changes(), held = connection.flatMap { bridge.session(id: $0)?.id }
                if let settled = try await verdict(request, in: session) { return settled }
                try Task.checkCancellation()
                if let held {
                    switch try await hold(request, on: held, changes) {
                    case .landed: return .succeeded
                    case .dropped: connection = nil; continue
                    case .silent: if store.timing.now() >= request.deadlineAt ?? .distantPast, bridge.session(id: held)?.state.hasPendingWork != true { return .failed(DeliveryRequest.lostReason) }
                    }
                } else {
                    drops += 1
                    if drops > Self.attempts { return .failed(DeliveryRequest.lostReason) }
                    if drops > 1 { try await store.timing.sleep(Self.pause) }
                }
                // 之后他点名让它休眠了、或撤回了这句：不为它再叫醒会话
                if try await store.isDeliveryAbandoned(request.id) { return .failed(DeliveryPreparation.abandoned) }
                do { connection = try await hand(request, session) } catch {
                    try Task.checkCancellation()
                    if DeliveryRefusal.definitelyNotHanded(request.mode, error) { return .failed(ShownText(error)) }
                    AppServices.log.notice("再交 \(request.id, privacy: .public) 没成：\(String(describing: error), privacy: .public)")
                    connection = bridge.session(sessionID: session)?.id
                }
            }
        } catch is CancellationError {
            return .unconfirmed(Speech.unconfirmedReason)
        } catch { return unreadable(error) }
    }

    private func unreadable(_ error: any Error) -> DeliveryOutcome {
        AppServices.log.error("核对投送历史失败：\(String(describing: error), privacy: .public)")
        return .unconfirmed(ShownText(error))
    }

    /// 会话记录已经说清了的；还没落进去、也还可能落进去的是 nil。
    private func verdict(_ request: DeliveryRequest, in session: String) async throws -> DeliveryOutcome? {
        try await look(session)
        switch try await store.trace(of: request, in: session) {
        case .landed: return .succeeded
        case .absent: return nil
        case .passed: return .failed(DeliveryRequest.passedReason)
        case .saidAgain:
            try await store.deleteDelivery(request.id)
            return .succeeded
        }
    }

    private enum Held { case landed, dropped, silent }

    private func hold(_ request: DeliveryRequest, on connection: CueBridge.Session.ID, _ changes: AsyncStream<SessionChange>) async throws -> Held {
        try await withThrowingTaskGroup(of: Held.self) { group in
            group.addTask {
                for try await current in store.observe({ try $0.deliveryRequest(request.id) }) {
                    guard let current else { break }
                    if current.status == .known(.succeeded) { return .landed }
                }
                throw CancellationError()
            }
            group.addTask {
                for await change in changes { if case .ended(let session, _) = change, session.id == connection { return .dropped } }
                throw CancellationError()
            }
            group.addTask {
                try await store.timing.sleep(.seconds(Speech.receiptLimit))
                return .silent
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    /// 把会话文件里新写的读完：读到带编号的那句，它就记成送到（`CueStore.confirmDeliveries`）。
    private func look(_ session: String) async throws {
        let live = bridge.session(sessionID: session)?.sessionFile
        let indexed = try await store.indexedSession(session).map { URL(filePath: $0.path) }
        guard let file = live ?? indexed else { return }
        try await read(session, file)
    }

    @concurrent private func read(_ session: String, _ file: URL) async throws {
        let checkpoint = try await store.checkpoint(of: session).flatMap { try? JSONDecoder().decode(HistoryCheckpoint.self, from: $0) }
        do {
            let update = try History.index(file: file, agent: .pi, from: checkpoint, files: store.files)
            try await store.writeDeliveryReceipts(update.messages)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }
}
#endif
