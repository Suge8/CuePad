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
        /// 工作中的件数
        var moving = 0
        var pulses: [String: BoardPulse] = [:]
        var flight: CueFlight?
    }

    private(set) var rail = SessionRailData(waiting: [], advancing: [])
    private(set) var board = TaskBoard.empty
    /// 看板上等你的那一列：只看它的读这两份，进行中的每走一步不跟着重算
    private(set) var held: [TaskBoard.Held] = []
    private(set) var outages: [Outage] = []
    /// 会话条里展开着的项目各自底下的行
    private(set) var children: [UUID: RailProjectData] = [:]
    /// nil 是还没读到
    private(set) var projects: [Project]?
    private(set) var moving = 0
    let pulses = Cells<String, BoardPulse>()
    /// Cue 刚派出去的：新开的那一行与它同一次换上，光起飞时落点已经排好
    private(set) var flight: CueFlight?
    /// 这一次换了位的、从别的列来的那几件，走在让路的上面
    private(set) var movers: Set<TaskBoard.Flight> = []
    /// 项目换位：第几回、这一回整组换了位的是哪几个
    private(set) var projectMove: (turn: Int, projects: Set<UUID>) = (0, [])
    /// 在眼前的各处看板换上新的一份（`BoardShowing`）：同在这一次里换，走之前记得下每张卡此刻在哪
    @ObservationIgnored var boards: [ObjectIdentifier: (TaskBoard) -> Void] = [:]

    #if os(macOS)
    /// 换位由渲染端挪的那几片（`lineupStage`）
    @ObservationIgnored let stages = NSHashTable<LineupSlide.Stage>.weakObjects()
    /// 正在换上的这一次
    @ObservationIgnored private var slide: LineupSlide?
    #endif

    /// 一件事常分两三次写库，这台 Mac 上的又比库里早一点：攒这么久一起换，也就是一秒最多换十次
    fileprivate static let gather = Duration.milliseconds(100)

    private var now: Frame { Frame(rail: rail, board: board, children: children, projects: projects, moving: moving, pulses: pulses.all, flight: flight) }

    func show(_ next: Frame, _ animation: Animation? = nil) {
        let now = now
        guard next != now else { return }
        let old = now.projects?.map(\.id) ?? [], new = next.projects?.map(\.id) ?? []
        let jumped = animation == nil ? [] : Self.jumped(from: old, to: new)
        #if os(macOS)
        slide = animation == Motion.travel ? LineupSlide(stages) : nil
        defer {
            slide?.play()
            slide = nil
        }
        #endif
        var transaction = Transaction(animation: animation)
        #if os(macOS)
        if slide != nil { transaction.slides = animation }
        #endif
        withTransaction(transaction) {
            if next.board != now.board {
                for board in boards.values { board(next.board) }
                board = next.board
                if next.board.held != now.board.held { held = next.board.held }
                if next.board.outages != now.board.outages { outages = next.board.outages }
            }
            if next.rail != now.rail { rail = next.rail }
            if next.children != now.children { children = next.children }
            if next.projects != now.projects { projects = next.projects }
            if next.moving != now.moving { moving = next.moving }
            pulses.show(next.pulses)
            if next.flight != now.flight { flight = next.flight }
            let from = now.advancing, to = next.advancing, lifted = Self.jumped(from: from, to: to).union(Set(to).subtracting(from))
            if !lifted.isEmpty { movers = lifted }
            if !jumped.isEmpty { projectMove = (projectMove.turn + 1, jumped) }
        }
    }

    /// 排版上在 `frame` 的一张（看板那一列滚动区里的框；`lane` 是 nil 时是会话条内容里的框），换上这一次之前看着在哪：上一次换位还没滑完的，从看着的地方接着走
    func seen(_ frame: CGRect, in lane: TaskBoard.Column?) -> CGRect {
        #if os(macOS)
        slide?.seen(frame, in: lane) ?? frame
        #else
        frame
        #endif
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
        moving = workspace.cue.tally.moving
        let lists = children.values.flatMap { $0.list.pinned + $0.list.now + $0.list.ended }
        let cards = (board.todo + board.done).compactMap(\.agent) + board.advancing.compactMap(\.agent) + board.held.flatMap { $0.asks.map(\.agent) + $0.running }
        for agent in rail.waiting.map(\.agent) + rail.advancing + lists + cards where pulses[agent.state.sessionID] == nil {
            pulses[agent.state.sessionID] = workspace.settledPulse(of: agent)
        }
    }

    fileprivate var advancing: [TaskBoard.Flight] {
        BoardPulse.byAttention(board.advancing) { work in work.agent.flatMap { pulses[$0.state.sessionID] } ?? BoardPulse(opening: work.item.launch, at: .always()) }.flatMap(\.work).map(\.id)
    }
}

extension Workspace {
    func followLineup() async {
        let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // 不用 `Observations`：它每次变化先算一份交出来，攒完还得再算一份
        func read() -> Lineup.Frame { withObservationTracking { Lineup.Frame(self) } onChange: { change.yield() } }
        let reread = NotificationCenter.default.addObserver(forName: CueStore.reread, object: services.store, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.rearrange { _ in } }
        }
        defer { NotificationCenter.default.removeObserver(reread) }
        lineup.show(read())
        for await _ in changes {
            guard (try? await Task.sleep(for: Lineup.gather)) != nil else { return }
            // 头一回读到项目是补上内容，不是谁换了位
            lineup.show(read(), lineup.projects == nil ? nil : Motion.travel)
        }
    }

    /// 会话条上此刻的各行，换会话的快捷键、答完后的下一件都照它的次序
    var railRows: SessionRailRows { SessionRailRows(lineup.rail, pulse: shownPulse, at: services.speech) }

    /// 他按的那一下（展开一个项目、多看几条）当场就要有：不等攒
    func rearrange(_ change: (SessionFeed) -> Void, _ animation: Animation? = nil) {
        change(services.sessionFeed)
        lineup.show(Lineup.Frame(self), animation)
    }

    /// 看板上这件任务的样子：在做它的那条会话的；会话还没开出来的照开它的请求。
    func shownPulse(of item: TaskBoard.Item) -> BoardPulse {
        item.agent == nil && item.task.status == .inProgress ? BoardPulse(opening: item.launch, at: services.speech) : shownPulse(of: item.agent)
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
