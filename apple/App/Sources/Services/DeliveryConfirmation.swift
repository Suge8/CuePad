#if os(macOS)
import CueBridge
import CueStore
import Foundation

/// 对会话说的一句到了没有，各家都在这里判，凭的是会话记录里有没有它的编号（`CueStore.trace`、`AgentKind.deliveryProof`）：有就是读到了。
/// 没有、接它的那个进程又走了，就是没读到，以同一个编号再交一次。进程还在的不再交，除非它认得编号（`Session.takesAgain`）。
/// 见过它开跑、记录里却没有的，可能已经动手了：不再交，也不说没送到，由他决定（`missing`）。
/// 其余的断线、重新载入、Agent 或 CuePad 重开之后都自己接着办，不用他判断，也不会做两遍。
struct DeliveryConfirmation {
    enum Handed {
        /// 在这条连接手上，读到了会话记录里才有
        case holding(CueBridge.Session.ID)
        /// 已写进它自己的库，不会丢了（`DeliveryProof.receipt`）
        case kept
    }

    let store: CueStore
    let bridge: Bridge
    /// 会话不在线时，等它以前的进程走干净
    let released: @MainActor (_ session: String, AgentKind) async throws -> Void
    /// 以原来的编号再交一次，会话睡着就叫醒
    let hand: @MainActor (DeliveryRequest, _ session: String) async throws -> Handed

    /// 连着断几次还没落进去，就不再交：多半是这句话一到它就退出
    private static let attempts = 4
    private static let pause: Duration = .seconds(1)

    /// 刚交给 `connection` 的（nil 是交的时候断了）：跟到有结论。
    func follow(_ session: String, _ agent: AgentKind, through connection: CueBridge.Session.ID?) -> DeliveryOutcome {
        .confirming { request in await settle(request, in: session, agent, through: connection) }
    }

    /// 没跟完的：CuePad 上次退出时在办，或交了一阵没回音。认不出到没到的交回 nil。
    /// 已经说过说不准的（旧版本留下的，或 Agent 一直不出声的）只对账，不再交：那是早先的话。
    func recover(_ request: DeliveryRequest) async -> DeliveryOutcome? {
        do {
            guard request.mode == .known(.send) || request.mode == .known(.start), let session = try await session(of: request),
                  let agent = try await agent(of: session), agent.deliveryProof != .unknowable else { return nil }
            guard request.status == .known(.unconfirmed) else { return follow(session, agent, through: nil) }
            return .confirming { request in await reconcile(request, in: session, agent) }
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

    private func reconcile(_ request: DeliveryRequest, in session: String, _ agent: AgentKind) async -> DeliveryOutcome {
        do {
            if let settled = try await verdict(request, in: session, agent) { return settled }
            // 没有会话文件的（OpenCode），库里这时可能还没读全，不凭它说没有
            let holds = bridge.session(sessionID: session).map(\.state.hasPendingWork) == true
            return holds || agent.facts.sessionFiles == nil ? .unconfirmed(request.reason ?? Speech.unconfirmedReason) : missing(request, DeliveryRequest.lostReason)
        } catch { return unreadable(error) }
    }

    private func settle(_ request: DeliveryRequest, in session: String, _ agent: AgentKind, through first: CueBridge.Session.ID?) async -> DeliveryOutcome {
        var connection = first ?? holder(of: session), drops = 0, trouble: ShownText?
        do {
            while true {
                // 先看连接、后读记录：读的时候断了，`hold` 当场知道，回来再读一遍，不拿断开之前读的当准
                let changes = bridge.changes(), held = connection.flatMap { bridge.session(id: $0)?.id }
                if let settled = try await verdict(request, in: session, agent) { return settled }
                try Task.checkCancellation()
                if let held {
                    switch try await hold(request, on: held, changes) {
                    case .landed: return .succeeded
                    case .dropped: connection = nil; continue
                    case .silent: if store.timing.now() >= request.deadlineAt ?? .distantPast, bridge.session(id: held)?.state.hasPendingWork != true { return missing(request, DeliveryRequest.lostReason) }
                    }
                } else {
                    drops += 1
                    if started(request) || drops > Self.attempts { return trouble.map(DeliveryOutcome.unconfirmed) ?? missing(request, DeliveryRequest.lostReason) }
                    if drops > 1 { try await store.timing.sleep(Self.pause) }
                }
                // 之后他点名让它休眠了、或撤回了这句：不为它再叫醒会话
                if try await store.isDeliveryAbandoned(request.id) { return .failed(DeliveryPreparation.abandoned) }
                do {
                    switch try await hand(request, session) {
                    case .holding(let id): connection = id
                    case .kept: return .succeeded
                    }
                } catch {
                    try Task.checkCancellation()
                    if DeliveryRefusal.definitelyNotHanded(request.mode, error) { return .failed(ShownText(error)) }
                    AppServices.log.notice("再交 \(request.id, privacy: .public) 没成：\(String(describing: error), privacy: .public)")
                    // 只凭回执的没有记录可对：一直没回音，就说出原因
                    if agent.deliveryProof == .receipt { trouble = ShownText(error) }
                    connection = agent.deliveryProof == .receipt ? nil : bridge.session(sessionID: session)?.id
                }
            }
        } catch is CancellationError {
            return .unconfirmed(Speech.unconfirmedReason)
        } catch { return unreadable(error) }
    }

    /// 此刻在线、这句可能还在它手上、又认不得编号的：只等，不再交
    private func holder(of session: String) -> CueBridge.Session.ID? {
        bridge.session(sessionID: session).flatMap { $0.takesAgain ? nil : $0.id }
    }

    private func started(_ request: DeliveryRequest) -> Bool { bridge.started.contains(request.id) || request.reason == DeliveryRequest.startedReason }

    /// 会话记录里没有这句，也不会再有了。
    private func missing(_ request: DeliveryRequest, _ reason: ShownText) -> DeliveryOutcome {
        started(request) ? .unconfirmed(DeliveryRequest.startedReason) : .failed(reason)
    }

    private func unreadable(_ error: any Error) -> DeliveryOutcome {
        AppServices.log.error("核对投送历史失败：\(String(describing: error), privacy: .public)")
        return .unconfirmed(ShownText(error))
    }

    /// 会话记录已经说清了的；还没落进去、也还可能落进去的是 nil。
    private func verdict(_ request: DeliveryRequest, in session: String, _ agent: AgentKind) async throws -> DeliveryOutcome? {
        if bridge.session(sessionID: session) == nil { try await released(session, agent) }
        try await look(session, agent)
        switch try await store.trace(of: request, in: session) {
        case .landed: return .succeeded
        case .absent: return nil
        case .passed: return missing(request, DeliveryRequest.passedReason)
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
    private func look(_ session: String, _ agent: AgentKind) async throws {
        guard agent.facts.sessionFiles != nil else { return }
        let live = bridge.session(sessionID: session)?.sessionFile
        let indexed = try await store.indexedSession(session).map { URL(filePath: $0.path) }
        guard let file = live ?? indexed else { return }
        try await read(session, file, agent)
    }

    @concurrent private func read(_ session: String, _ file: URL, _ agent: AgentKind) async throws {
        let checkpoint = try await store.checkpoint(of: session).flatMap { try? JSONDecoder().decode(HistoryCheckpoint.self, from: $0) }
        do {
            let update = try History.index(file: file, agent: agent, from: checkpoint, files: store.files)
            try await store.writeDeliveryReceipts(update.transcript)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }
}
#endif
