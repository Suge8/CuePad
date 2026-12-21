#if os(macOS)
import CueBridge
import CueStore
import Foundation

extension AppServices {

    static func launch(_ store: CueStore, on host: String, bridge: Bridge) throws {
        bridge.carryOver(try store.launchMac(host: host) { $0.isRunning })
    }

    func consumeSessionChanges(_ changes: AsyncStream<SessionChange>) async throws {
        var mirror = SessionMirror(recorder: stateRecorder)
        let namer = SessionNamer(bridge: bridge, store: store)
        for await var change in changes {
            if case .quota(let report) = change, !isConnected(report.reporter) { continue }
            if case .stateChanged(let session, let previous) = change, previous.isWorking, session.state.isStopped {
                await bridge.alignTitle(of: session.id, store: store)
                if let current = bridge.session(id: session.id) { change = .stateChanged(current, from: previous) }
            }
            if let turn = try await mirror.apply(change) { sessionWaiting?(turn.sessionID, turn.waiting) }
            switch change {
            case .appeared(let session):
                namer.consider(session)
                Task { [bridge, store] in await bridge.alignTitle(of: session.id, store: store) }
            case .stateChanged(let session, _), .infoChanged(let session): namer.consider(session)
            default: break
            }
        }
    }


    func startDirectoryBindings() async throws {
        let host = hostID
        try await store.publishDirectoryBindings(host: host)
        let changes = store.observe { try $0.projectDirectories() }
        follow(stopping: { String(localized: "项目绑定的文件夹不再同步给手机与 iPad") }) { [store] in
            for try await _ in changes { try await store.publishDirectoryBindings(host: host) }
        }
    }
}
#endif
