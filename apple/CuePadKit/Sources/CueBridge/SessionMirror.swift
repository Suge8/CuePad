#if os(macOS)
import CueStore
import Foundation

public struct SessionMirror {
    private let recorder: StateRecorder
    private var live: [Session.ID: Session] = [:]
    private var store: CueStore { recorder.store }

    public init(recorder: StateRecorder) {
        self.recorder = recorder
    }

    /// 记下这条变化；交回这条变化里亲眼看到的进出等你（`waitingTurn`）
    @discardableResult
    public mutating func apply(_ change: SessionChange) async throws -> (sessionID: String, waiting: Bool)? {
        let turn = waitingTurn(change)
        try await mirror(change)
        return turn
    }

    private mutating func mirror(_ change: SessionChange) async throws {
        switch change {
        case .appeared(let session), .stateChanged(let session, _), .infoChanged(let session):
            let previous = live.updateValue(session, forKey: session.id)
            if owner(of: session.sessionID)?.id == session.id { try await record(session) }
            if previous?.model != session.model || previous?.availableModels != session.availableModels || previous?.proofs != session.proofs {
                try await store.retainQuotaSources(on: recorder.hostID, live: live.values.map {
                    QuotaWitness(sessionID: $0.sessionID, models: $0.availableModels + [$0.model].compactMap { $0 }, proofs: $0.proofs)
                })
            }
        case .ended(let session, let reason):
            live[session.id] = nil
            if let other = owner(of: session.sessionID) { return try await record(other) }
            if reason != .reload { try await recorder.exited(sessionID: session.sessionID, spoke: session.spoke) }
        case .quota(let report):
            try await store.recordQuota(report, host: recorder.hostID, proofs: live.values.flatMap(\.proofs))
        }
    }

    /// 这条变化里亲眼看到的进出等你：之前在线、不在等你，这次在等你是 true；之前在等你、这次不在或结束了是 false。
    /// 出现时（启动后重连、头一次列出来）已经在等你的不算转过来；升级扩展时的占位（`upgrading`）状态是占的，不算"之前"。
    private func waitingTurn(_ change: SessionChange) -> (sessionID: String, waiting: Bool)? {
        switch change {
        case .appeared(let session), .stateChanged(let session, _), .infoChanged(let session):
            guard !session.upgrading, let previous = live[session.id], !previous.upgrading else { return nil }
            let was = previous.state == .waitingForUser, now = session.state == .waitingForUser
            return was == now ? nil : (session.sessionID, now)
        case .ended(let session, _):
            return live[session.id]?.state == .waitingForUser ? (session.sessionID, false) : nil
        case .quota:
            return nil
        }
    }

    private func owner(of sessionID: String) -> Session? {
        live.values.first { $0.sessionID == sessionID }
    }

    private func record(_ session: Session) async throws {
        guard !session.upgrading else { return }
        let title = session.name != nil || session.firstMessage != nil
            ? session.displayName : try await store.indexedSession(session.sessionID)?.title ?? session.displayName
        var snapshot = session.snapshot(title: title, projectID: try await store.project(containing: session.cwd)?.id)
        snapshot.process = SessionProcess.running(pid: session.pid)
        _ = try await recorder.update(snapshot)
    }
}
#endif
