#if os(macOS)
import CueBridge
import CueStore
import Foundation
import OSLog

@MainActor
final class SessionNamer {
    static let log = Logger(subsystem: AppIdentity.id, category: "session-name")
    private let bridge: Bridge
    private let store: CueStore
    private let lines: LineWriter
    private var tried: Set<String> = []

    init(bridge: Bridge, store: CueStore, lines: LineWriter) {
        self.bridge = bridge
        self.store = store
        self.lines = lines
    }

    func consider(_ session: CueBridge.Session) {
        guard session.name == nil, !session.agent.titlesSessions, session.firstMessage != nil, !session.upgrading,
              tried.insert(session.sessionID).inserted else { return }
        Task { await name(session) }
    }

    private func name(_ session: CueBridge.Session) async {
        let id = session.id, sessionID = session.sessionID
        do {
            guard let first = session.firstMessage, try await store.titling(of: sessionID) == .suggested else { return }
            let name = try await lines.write(.name, from: SessionName.display(name: nil, firstMessage: first), for: session)
            guard bridge.session(id: id)?.name == nil, try await store.titling(of: sessionID) == .suggested else { return }
            try await bridge.configure(SessionConfig(name: name), in: id)
        } catch {
            Self.log.notice("没给会话起名：\(String(describing: error))")
        }
    }
}

extension Bridge {
    /// 把会话的标题对齐到它那件事的名字（`CueStore.titling`）：接上或恢复它的进程时、一轮停下时（记下停下与发通知之前，
    /// `aligningTitlesAtStop`）、把一句话交给它之前（`MacExecutor`）。没改成也照常往下走，下一次再对。
    func alignTitle(of id: Session.ID, store: CueStore) async {
        guard let session = session(id: id) else { return }
        do {
            guard case .task(let name)? = try await store.titling(of: session.sessionID), name != session.name else { return }
            try await configure(SessionConfig(name: name), in: id)
        } catch {
            SessionNamer.log.notice("没把会话标题对齐到任务名：\(String(describing: error))")
        }
    }

    /// 一轮停下（从在干活到停下）的那次变化压到标题对齐之后（至多两秒）再交出去，带着对齐后的名字：手机与 iPad 收到的推送通知是它们自己
    /// 按会话记录里的标题拼的（`AlertText.content(for:)`，Mac 上与 App 里的通知用任务名，不靠这个），停下与新名字要在同一次记下里。
    /// 只压后这一条会话：它之后的变化排在这次停下后面，别的会话照常往下走。Agent 不回改名时等满两秒，照旧名字记下。
    func aligningTitlesAtStop(_ changes: AsyncStream<SessionChange>, store: CueStore, timing: Timing) -> AsyncStream<SessionChange> {
        let (output, sink) = AsyncStream.makeStream(of: SessionChange.self)
        let holds = StopHolds(bridge: self, sink: sink)
        let feed = Task {
            for await change in changes {
                if holds.queue(change) { continue }
                guard case .stateChanged(let session, let previous) = change, previous.isWorking, session.state.isStopped else {
                    sink.yield(change)
                    continue
                }
                let token = holds.hold(change, of: session.id)
                Task { await self.alignTitle(of: session.id, store: store); holds.release(session.id, token) }
                Task { try? await timing.sleep(.seconds(2)); holds.release(session.id, token) }
            }
            holds.releaseAll()
            sink.finish()
        }
        sink.onTermination = { _ in feed.cancel() }
        return output
    }
}

/// 压着等标题对齐的停下（`Bridge.aligningTitlesAtStop`）：每条会话至多一次，它之后的变化排在后面。
@MainActor
private final class StopHolds {
    private struct Hold {
        let token = UUID()
        var changes: [SessionChange]
    }

    private let bridge: Bridge
    private let sink: AsyncStream<SessionChange>.Continuation
    private var holds: [Session.ID: Hold] = [:]

    init(bridge: Bridge, sink: AsyncStream<SessionChange>.Continuation) {
        self.bridge = bridge
        self.sink = sink
    }

    /// 这条会话有一次停下压着：排到它后面。
    func queue(_ change: SessionChange) -> Bool {
        guard let id = change.sessionKey, holds[id] != nil else { return false }
        holds[id]?.changes.append(change)
        return true
    }

    func hold(_ stop: SessionChange, of id: Session.ID) -> UUID {
        let hold = Hold(changes: [stop])
        holds[id] = hold
        return hold.token
    }

    /// 对齐回来了，或等满了：先交出那次停下（名字取桥上此刻的），再交它后面排着的。先到的那个交，后到的什么也不做。
    func release(_ id: Session.ID, _ token: UUID) {
        guard let hold = holds[id], hold.token == token else { return }
        holds[id] = nil
        flush(hold.changes, of: id)
    }

    func releaseAll() {
        for (id, hold) in holds { flush(hold.changes, of: id) }
        holds = [:]
    }

    private func flush(_ changes: [SessionChange], of id: Session.ID) {
        guard case .stateChanged(let stop, let previous)? = changes.first else { return }
        sink.yield(.stateChanged(stop.renamed(bridge.session(id: id).map(\.name) ?? stop.name), from: previous))
        for change in changes.dropFirst() { sink.yield(change) }
    }
}

private extension SessionChange {
    var sessionKey: Session.ID? {
        switch self {
        case .appeared(let session), .stateChanged(let session, _), .infoChanged(let session), .ended(let session, _): session.id
        case .quota: nil
        }
    }
}
#endif
