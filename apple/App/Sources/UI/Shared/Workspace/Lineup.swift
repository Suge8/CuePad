import CueStore
import Observation
import SwiftUI

/// 会话条与看板此刻摆成什么样：两处、每一行每一张卡都只读这一份。共用的那次读取（`SessionFeed`）、这台 Mac 上活着的会话、项目的次序各有各的到来时刻，
/// 在这里合成一份，一次换上，同一个弹簧：两处同一刻起步，走到一半又变就从此刻的位置接着走。各处不再给摆位另挂动画。
@Observable final class Lineup {
    struct Frame: Equatable {
        var rail = SessionRailData(waiting: [], advancing: [])
        var board = TaskBoard.empty
        var children: [UUID: RailProjectData] = [:]
        var projects: [Project]?
        var pulses: [String: BoardPulse] = [:]
        var flight: CueFlight?
    }

    private(set) var rail = SessionRailData(waiting: [], advancing: [])
    private(set) var board = TaskBoard.empty
    /// 会话条里展开着的项目各自底下的行
    private(set) var children: [UUID: RailProjectData] = [:]
    /// nil 是还没读到
    private(set) var projects: [Project]?
    private(set) var pulses: [String: BoardPulse] = [:]
    /// Cue 刚派出去的：新开的那一行与它同一次换上，光起飞时落点已经排好
    private(set) var flight: CueFlight?
    /// 这一次换了位的那几件，走在让路的上面
    private(set) var movers: Set<TaskBoard.Flight> = []
    /// 这一次整组换了位的项目，走完就空
    private(set) var movedProjects: Set<UUID> = []
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// 在眼前的各处看板换上新的一份（`BoardShowing`）：同在这一次里换，走之前记得下每张卡此刻在哪
    @ObservationIgnored var boards: [ObjectIdentifier: (TaskBoard) -> Void] = [:]

    /// 一件事常分两三次写库，这台 Mac 上的又比库里早一点：攒这么久一起换，也就是一秒最多换十次
    fileprivate static let gather = Duration.milliseconds(100)

    private var now: Frame { Frame(rail: rail, board: board, children: children, projects: projects, pulses: pulses, flight: flight) }

    func show(_ next: Frame, _ animation: Animation? = nil) {
        let now = now
        guard next != now else { return }
        let old = now.projects?.map(\.id) ?? [], new = next.projects?.map(\.id) ?? []
        let jumped = animation == nil ? [] : Self.jumped(from: old, to: new)
        withAnimation(animation) {
            if next.board != now.board {
                for board in boards.values { board(next.board) }
                board = next.board
            }
            if next.rail != now.rail { rail = next.rail }
            if next.children != now.children { children = next.children }
            if next.projects != now.projects { projects = next.projects }
            if next.pulses != now.pulses { pulses = next.pulses }
            if next.flight != now.flight { flight = next.flight }
            let lifted = Self.jumped(from: now.advancing, to: next.advancing)
            if !lifted.isEmpty { movers = lifted }
            if !jumped.isEmpty { movedProjects = jumped }
        }
        guard !jumped.isEmpty else { return }
        // 不等动画系统说放完了：没画出来的动画它不说，让路的几组就一直淡着
        settling?.cancel()
        settling = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(Motion.Spring.travel.duration))) != nil else { return }
            withAnimation(Motion.fade) { self?.movedProjects = [] }
        }
    }

    /// 两边都在的那些里，除了次序没变的最长的一串，都是换了位的
    private static func jumped<ID: Hashable>(from old: [ID], to new: [ID]) -> Set<ID> {
        let places = Dictionary(uniqueKeysWithValues: old.enumerated().map { ($1, $0) })
        let kept = new.compactMap { id in places[id].map { (id: id, was: $0) } }
        var runs: [(length: Int, before: Int?)] = []
        for (index, item) in kept.enumerated() {
            let before = kept[..<index].indices.filter { kept[$0].was < item.was }.max { runs[$0].length < runs[$1].length }
            runs.append((1 + (before.map { runs[$0].length } ?? 0), before))
        }
        var still = Set<ID>(), at = runs.indices.max { runs[$0].length < runs[$1].length }
        while let index = at {
            still.insert(kept[index].id)
            at = runs[index].before
        }
        return Set(kept.map(\.id)).subtracting(still)
    }
}

extension Lineup.Frame {
    init(_ workspace: Workspace) {
        let feed = workspace.services.sessionFeed
        (rail, board, children, projects, flight) = (feed.rail, feed.board, feed.children, workspace.catalog?.projects, feed.flight)
        let lists = children.values.flatMap { $0.list.pinned + $0.list.now + $0.list.ended }
        let cards = (board.todo + board.done).compactMap(\.agent) + board.advancing.compactMap(\.agent) + board.held.flatMap { $0.asks.map(\.agent) + $0.running }
        for agent in rail.waiting.map(\.agent) + rail.advancing + lists + cards where pulses[agent.state.sessionID] == nil {
            pulses[agent.state.sessionID] = workspace.settledPulse(of: agent)
        }
    }

    fileprivate var advancing: [TaskBoard.Flight] {
        BoardPulse.byAttention(board.advancing) { $0.flatMap { pulses[$0.state.sessionID] } ?? BoardPulse() }.flatMap(\.work).map(\.id)
    }
}

extension Workspace {
    func followLineup() async {
        for await _ in Observations({ Lineup.Frame(self) }) {
            try? await Task.sleep(for: Lineup.gather)
            // 头一回读到项目是补上内容，不是谁换了位
            lineup.show(Lineup.Frame(self), lineup.projects == nil ? nil : Motion.travel)
        }
    }

    /// 他按的那一下（展开一个项目、多看几条）当场就要有：不等攒
    func rearrange(_ change: (SessionFeed) -> Void, _ animation: Animation? = nil) {
        change(services.sessionFeed)
        lineup.show(Lineup.Frame(self), animation)
    }

    /// 会话条与看板上这条会话的样子。不在眼前的看板停在旧的一份上，里面走掉的会话这一份里没有，照它自己算。
    func shownPulse(of agent: SessionListItem?) -> BoardPulse {
        agent.map { lineup.pulses[$0.state.sessionID] ?? settledPulse(of: $0) } ?? BoardPulse()
    }

    /// 停没停、在不在做只认库里那一份：它定在哪一列、哪一组，这台 Mac 上活着的只补这一步里的细节。活着的先说“在问你”的话，卡先跳到列顶、再飞去等你。
    fileprivate func settledPulse(of agent: SessionListItem) -> BoardPulse {
        #if os(macOS)
        var live = withHostedState(agent)
        if live.state.state.known?.phase != agent.state.state.known?.phase {
            let context = live.state.context
            live = agent
            live.state.context = context
        }
        return derivedPulse(live)
        #else
        return derivedPulse(agent)
        #endif
    }
}
