#if os(macOS)
import CueBridge
import CueStore
import Foundation

extension AppServices {

    static func launch(_ store: CueStore, on host: String, bridge: Bridge) throws {
        try store.launchMac(host: host) { $0.isRunning }
        bridge.recorded = { [weak store] sessionID in
            do {
                return try store?.snapshot { try $0.sessionState(sessionID) }.value.flatMap { session in
                    session.state.known.map { ($0, SessionTimes(stateSince: session.stateSince, busySince: session.busySince)) }
                }
            } catch {
                log.error("会话 \(sessionID, privacy: .public) 停在哪一刻没读出来，从接上时算：\(String(describing: error), privacy: .public)")
                return nil
            }
        }
        bridge.hold(try store.sessionsAwaitingConfig())
    }

    func consumeSessionChanges(_ changes: AsyncStream<SessionChange>) async throws {
        var mirror = SessionMirror(recorder: stateRecorder)
        let namer = SessionNamer(bridge: bridge, store: store), progress = ProgressWriter(bridge: bridge, store: store)
        for await change in bridge.aligningTitlesAtStop(changes, store: store, timing: timing) {
            if case .quota(let report) = change, !isConnected(report.reporter) { continue }
            try await mirror.apply(change)
            switch change {
            case .appeared(let session):
                namer.consider(session)
                progress.consider(session)
                Task { [bridge, store] in await bridge.alignTitle(of: session.id, store: store) }
            case .stateChanged(let session, _), .infoChanged(let session):
                namer.consider(session)
                progress.consider(session)
            default: break
            }
        }
    }


    func startDirectoryBindings() async throws {
        let host = hostID
        try await store.publishDirectoryBindings(host: host)
        let changes = store.observe { try $0.projectDirectories() }
        follow(stopping: { String(localized: "项目文件夹已停止同步到手机与 iPad") }) { [store] in
            for try await _ in changes { try await store.publishDirectoryBindings(host: host) }
        }
    }
}
#endif
