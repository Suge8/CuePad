import CueStore
import SwiftUI

nonisolated struct RelayEnd: Equatable, Sendable {
    var session: String
    var task: UUID?
    /// 展开着的项目里没有它、看板上也没有时，光落到它的项目上
    var project: UUID?
    var opens = false
}

/// Cue 住在哪：头像（入口、页头）与空着的 Cue 页云上那个小人。
enum CueSpot: Int {
    case entry
    case header
    case perch
}

/// 光落得到的一处是谁
enum EndSpot: Equatable {
    case session(String), task(UUID, session: String?), project(UUID)

    func stands(_ end: RelayEnd) -> Bool {
        switch self {
        case .session(let session): session == end.session
        case .task(let task, let session): task == end.task || session == end.session
        case .project(let project): project == end.project
        }
    }
}

/// 光亮在哪一圈边上
enum EndEdge: Equatable {
    /// 整张卡、整行自己的边
    case block(CGFloat)
    /// 一个记号、一行标题外面贴身的一圈
    case mark

    fileprivate static let room: CGFloat = 6
}

extension View {
    func relaySpot(session: String?) -> some View { modifier(SessionSpot(session: session, edge: .mark, margins: EdgeInsets())) }

    /// `margins`：边在它四周往里多少（负的往外）
    func relaySpot(session: String?, radius: CGFloat, margins: EdgeInsets) -> some View { modifier(SessionSpot(session: session, edge: .block(radius), margins: margins)) }

    func relaySpot(task: UUID?, edge: EndEdge = .mark) -> some View { modifier(TaskSpot(task: task, edge: edge)) }

    func relaySpot(project: UUID) -> some View { modifier(EndMark(spot: .project(project), edge: .block(Radius.row))) }

    /// 开门时小人正往这处落，这处先藏着（`CueOpening`）。
    func relaySpot(cue spot: CueSpot?) -> some View { modifier(CueSpotMark(spot: spot)) }

    func relayArrival(session: String) -> some View { modifier(Arrival(session: session)) }
}

extension EnvironmentValues {
    @Entry var relayStage: CueRelayStage.Stage?
}

private struct EndMark: ViewModifier {
    let spot: EndSpot?
    let edge: EndEdge
    var margins = EdgeInsets()
    @PageActive private var active
    @Environment(\.relayStage) private var stage

    func body(content: Content) -> some View {
        content.overlay {
            if let spot, stage?.relays(spot) == true, active {
                RelayAnchor(role: .end(spot, edge)).padding(edge == .mark ? -EndEdge.room : 0).padding(margins)
                    .allowsHitTesting(false).readerHidden(true).transition(.identity)
            }
        }
    }
}

private struct SessionSpot: ViewModifier {
    let session: String?
    let edge: EndEdge
    let margins: EdgeInsets

    func body(content: Content) -> some View {
        content.modifier(Arrival(session: session)).modifier(EndMark(spot: session.map(EndSpot.session), edge: edge, margins: margins))
    }
}

private struct TaskSpot: ViewModifier {
    let task: UUID?
    let edge: EndEdge
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content.modifier(EndMark(spot: task.map { .task($0, session: workspace.services.sessionFeed.session(on: $0)?.state.sessionID) }, edge: edge))
    }
}

/// 门没开时藏着、不放（`pageActive`）；落点摆成落地那张图那一拍静止的样子（`cueHeld`）：开门落下的是静止的那张（`CueOpening`），露出来从这一刻接着放才接得上。
private struct CueSpotMark: ViewModifier {
    let spot: CueSpot?
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let phase = CueOpening.shared.phase, hidden = spot.map(phase.hides) == true
        content.opacity(hidden ? 0 : 1)
            .pageActive(!hidden)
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
