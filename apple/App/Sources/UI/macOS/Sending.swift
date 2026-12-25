#if os(macOS)
import CueBridge
import CueStore
import CueText
import SwiftUI

/// 会话用 Pi 自己的会话 id 认：会话结束后它还是同一个，同一个会话重新打开也不变（桥上的连接 id 含进程号，每次打开都是新的）。
struct AgentTarget: Equatable {
    var session: String
    var host: String?
}

extension Workspace {
    @discardableResult
    func handOff(_ leaf: Card) -> Task<Void, Never>? {
        handOff(leaf.id, fresh: false)
    }

    @discardableResult
    func send(_ stored: String, to target: AgentTarget, card: UUID? = nil) -> Task<Void, Never> {
        let live = services.bridge.session(sessionID: target.session)
        let name = services.sessionFeed.items.first { $0.state.sessionID == target.session }?.name(at: services.speech).title
            ?? live?.displayName ?? services.sessionFeed.recentlyEnded.first { $0.sessionID == target.session }?.title ?? "Agent"
        let (listener, wakes): (Listener, Bool) = if let live {
            (.session(live.sendTarget, host: services.hostID, mode: .send, card: card), false)
        } else if let remote = services.sessionFeed.live.first(where: { $0.state.sessionID == target.session && $0.state.hostID != services.hostID }) {
            (.session(remote.state, mode: .send, card: card), false)
        } else {
            (.session(SendTarget(kind: .piSession, name: name, ref: target.session), host: target.host ?? services.hostID, mode: .send, card: card), true)
        }
        return speak(stored, to: listener, saying: Dotted(wakes ? String(localized: "已交给 Agent 会话「\(name)」，唤醒后送达") : String(localized: "已交给 Agent 会话「\(name)」")))
    }
}

extension Workspace {
    func followSessionPlacement() async {
        for await _ in Observations({ self.sessionPlacement }) {
            do { try await sessionProjects.refresh() } catch { fail(error) }
        }
    }

    private struct SessionPlacement: Equatable {
        var sessions: [String]
        var directories: [UUID: String]?
    }

    private var sessionPlacement: SessionPlacement {
        SessionPlacement(sessions: services.bridge.slots.map { "\($0.id) \($0.cwd.path)" }, directories: catalog?.directories)
    }
}
#endif
