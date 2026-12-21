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
    private var tried: Set<String> = []

    init(bridge: Bridge, store: CueStore) {
        self.bridge = bridge
        self.store = store
    }

    func consider(_ session: CueBridge.Session) {
        guard session.name == nil, session.firstMessage != nil, !session.upgrading, bridge.canNameItself(session.id),
              tried.insert(session.sessionID).inserted else { return }
        Task { await name(session.id, sessionID: session.sessionID) }
    }

    private func name(_ id: CueBridge.Session.ID, sessionID: String) async {
        do {
            guard try await store.titling(of: sessionID) == .suggested else { return }
            let name = try await bridge.suggestName(for: id)
            guard bridge.session(id: id)?.name == nil, try await store.titling(of: sessionID) == .suggested else { return }
            try await bridge.configure(SessionConfig(name: name), in: id)
        } catch {
            Self.log.notice("没给会话起名：\(String(describing: error))")
        }
    }
}

extension Bridge {
    /// 把会话的标题对齐到它那件事的名字（`CueStore.titling`）：接上或恢复它的进程时、一轮停下时（记下停下与发通知之前，
    /// `consumeSessionChanges`）、把一句话交给它之前（`MacExecutor`）。没改成也照常往下走，下一次再对。
    func alignTitle(of id: Session.ID, store: CueStore) async {
        guard let session = session(id: id) else { return }
        do {
            guard case .task(let name)? = try await store.titling(of: session.sessionID), name != session.name else { return }
            try await configure(SessionConfig(name: name), in: id)
        } catch {
            SessionNamer.log.notice("没把会话标题对齐到任务名：\(String(describing: error))")
        }
    }
}
#endif
