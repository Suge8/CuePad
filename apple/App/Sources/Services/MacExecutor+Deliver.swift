#if os(macOS)
import CueBridge
import CueStore
import Foundation

/// 对会话说的一句：交出去，跟到读到为止（`DeliveryConfirmation`）。
extension MacExecutor {
    func deliver(_ request: DeliveryRequest, access: DeliveryAdmission.Access) async throws -> DeliveryOutcome {
        let (_, id) = try await connect(request.target, access: access)
        await bridge.alignTitle(of: id, store: store)
        guard let session = bridge.session(id: id) else { throw BridgeError.unknownSession(id) }
        return try await send(request.content, of: request, to: session)
    }

    func confirmation(changed: [UUID] = []) -> DeliveryConfirmation {
        DeliveryConfirmation(store: store, bridge: bridge, released: released) { [self] request, sessionID in
            let target = SendTarget(kind: .piSession, name: request.target.name, ref: sessionID)
            let id = try await connect(target, access: .resumable).id
            guard let session = bridge.session(id: id) else { throw BridgeError.sessionEnded }
            // Pi 的会话不随 CuePad 退，更新前起的扩展还不认编号：再交会落两遍，等它歇下换上新的。别家接上的是新进程，手上没有这句
            guard session.takesAgain || session.agent != .pi else { return .holding(id) }
            let content = request.launch?.prompt ?? request.content
            try await bridge.send(message(content, of: request, to: session, changed: changed), to: id)
            guard session.agent.deliveryProof == .receipt else { return .holding(id) }
            await record(content, of: request, to: session.sendTarget)
            return .kept
        }
    }

    /// 这个会话不在线，等它以前的进程走干净：没走完的还会接着写会话记录，也可能还办着手上的
    func released(_ sessionID: String, _ agent: AgentKind) async throws {
        let last = try await store.process(of: sessionID)
        guard bridge.session(sessionID: sessionID) == nil else { return }
        await runtimes[agent]?.released(sessionID, last: last)
    }

    private func message(_ content: String, of request: DeliveryRequest, to session: CueBridge.Session, changed: [UUID]) async throws -> SessionMessage {
        try DeliveryMessage.make(
            content, request: request, session: session, files: store.files, from: try await sender(of: request, to: session.sessionID), changed: changed, brief: brief)
    }

    func send(_ content: String, of request: DeliveryRequest, to session: CueBridge.Session) async throws -> DeliveryOutcome {
        guard try await store.mayBeginDelivery(request.id) else { return .failed(DeliveryPreparation.abandoned) }
        try Task.checkCancellation()
        let changed = try await store.claimTaskChange(of: session.sessionID, saying: request)
        try await seed(session)
        do {
            try await bridge.send(message(content, of: request, to: session, changed: changed.cards), to: session.id)
        } catch {
            let refused = DeliveryRefusal.definitelyNotHanded(request.mode, error)
            if refused { try await store.returnTaskChange(changed) }
            guard session.agent.deliveryProof != .unknowable, !refused else { throw error }
            AppServices.log.notice("交 \(request.id, privacy: .public) 时断了，接着对账：\(String(describing: error), privacy: .public)")
            return confirmation(changed: changed.cards).follow(session.sessionID, session.agent, through: nil)
        }
        do {
            try await store.linkDeliveredCard(request, toSession: session.sessionID)
        } catch {
            reportIssue(AppServices.StartupIssue(String(localized: "已发出的消息与灵感关联失败"), error))
        }
        guard session.agent.deliveryProof != .record else {
            return confirmation(changed: changed.cards).follow(session.sessionID, session.agent, through: session.id)
        }
        await record(content, of: request, to: session.sendTarget)
        return .succeeded
    }

    /// 刚开的会话还没读进索引：先记下，CuePad 这时退了，重开也接得上它
    private func seed(_ session: CueBridge.Session) async throws {
        guard let file = session.sessionFile else { return }
        try await store.seedSession(IndexedSession(
            id: session.sessionID, path: file.path, cwd: session.cwd.path, title: session.displayName,
            lastActivityAt: session.snapshot(title: session.displayName, projectID: nil).times.stateSince, agent: session.agent), host: hostID)
    }

    private func sender(of request: DeliveryRequest, to session: String) async throws -> DeliveryMessage.Sender {
        guard let caller = request.caller else { return .user(calls: try await store.sessionState(session)?.calledBy == nil) }
        return .caller(try await store.sessionNames([caller])[caller] ?? caller)
    }

    private func record(_ content: String, of request: DeliveryRequest, to target: SendTarget) async {
        guard request.mode.known?.landsAsMessage == true else { return }
        do {
            try await store.recordDelivery(request, content: content, to: target)
        } catch {
            reportIssue(AppServices.StartupIssue(String(localized: "消息已发给 Agent，但发送记录保存失败"), error))
        }
    }
}
#endif
