import QuartzCore
import SwiftUI

nonisolated struct RelayEnd: Equatable, Sendable {
    var session: String
    var task: UUID?
    var opens = false
}

/// Cue 住在哪：头像（入口、页头）与空着的 Cue 页云上那个小人。
enum CueSpot: Int {
    case entry
    case header
    case perch
}

enum EndSpot: Equatable {
    case session(String, Row)
    case task(UUID, session: String?)

    enum Row: Int {
        case rail = 0
        case own = 1
        case task
    }

    func rank(for end: RelayEnd) -> Int? {
        switch self {
        case .session(let session, let row): session == end.session ? row.rawValue : nil
        case .task(let task, let session): task == end.task || session == end.session ? Row.task.rawValue : nil
        }
    }
}

extension View {
    func relaySpot(session: String?, row: EndSpot.Row = .own) -> some View { modifier(SessionSpot(session: session, row: row)) }

    func relaySpot(task: UUID) -> some View { modifier(TaskSpot(task: task)) }

    /// 开门时小人正往这处落，这处先藏着（`CueOpening`）。
    func relaySpot(cue spot: CueSpot?) -> some View { modifier(CueSpotMark(spot: spot)) }

    func relayArrival(session: String) -> some View { modifier(Arrival(session: session)) }
}

extension EnvironmentValues {
    @Entry var relayStage: CueRelayStage.Stage?
}

private struct SessionSpot: ViewModifier {
    let session: String?
    let row: EndSpot.Row
    @Environment(Workspace.self) private var workspace
    @Environment(\.pageActive) private var active

    func body(content: Content) -> some View {
        let flying = session.flatMap { workspace.relays(session: $0) ? $0 : nil }
        content.modifier(Arrival(session: session)).background {
            if active, let flying { RelayAnchor(role: .end(.session(flying, row))).transition(.identity) }
        }
    }
}

private struct TaskSpot: ViewModifier {
    let task: UUID
    @Environment(Workspace.self) private var workspace
    private var agents: AgentLinks { workspace.agentLinks }

    func body(content: Content) -> some View {
        let session = agents.items[task]?.state.sessionID
        let flying = workspace.relays(session: session, task: task)
        content.background {
            if flying { RelayAnchor(role: .end(.task(task, session: session))).transition(.identity) }
        }
    }
}

/// 藏着时停在静止的那一刻（`pageActive` 为假，`LoopsPlay`）、落点停在落地那张图那一拍（`cueHeld`）：开门落下的是静止的那张（`CueOpening`），露出来从这一刻接着放才接得上。
private struct CueSpotMark: ViewModifier {
    let spot: CueSpot?
    @Environment(Workspace.self) private var workspace
    @Environment(\.pageActive) private var active

    func body(content: Content) -> some View {
        let phase = CueOpening.shared.phase, hidden = spot.map(phase.hides) == true
        content.opacity(hidden ? 0 : 1)
            .environment(\.pageActive, active && !hidden)
            .environment(\.cueHeld, spot.flatMap(phase.held))
            .background {
                if let spot { RelayAnchor(role: .cue(spot, workspace.cue.beat)) }
            }
    }
}

private struct Arrival: ViewModifier {
    let session: String?
    @Environment(\.relayStage) private var stage

    func body(content: Content) -> some View {
        let waits = session.map { stage?.arriving.contains($0) == true } == true
        content
            .opacity(waits ? 0 : 1)
            .animation(waits ? nil : Motion.fade, value: waits)
    }
}

extension Workspace {
    func relays(session: String?, task: UUID? = nil) -> Bool {
        let live = services.sessionFeed
        return session.map { cue.wake?.sessions.contains($0) == true || live.relays(session: $0) } == true
            || task.map { live.relays(task: $0) } == true
    }
}
