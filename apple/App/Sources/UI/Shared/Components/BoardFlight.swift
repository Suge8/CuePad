import CueStore
import Synchronization
import SwiftUI

extension EnvironmentValues {
    @Entry var boardMoves: BoardMoves?
    @Entry var boardLane: TaskBoard.Column?
}

/// 转场里写的环境键不带隔离（`BoardPresence`）。
nonisolated extension EnvironmentValues {
    @Entry var boardArrival: BoardArrival?
}

nonisolated struct BoardArrival: Equatable {
    let from: TaskBoard.Column
    let landed: Bool
}

/// 撤掉的那张用的是它上一次排版时的样子（转场在它身上），那时还不知道看板要变，所以这一份不走环境的值，
/// 是读看板那一处在换上新看板之前写好（`read`）、两头在转场开始时来读的同一份（`BoardDepartures`）：新看板一步换上，不先排一次标出谁要走（多等一帧）。
/// 原处 = 卡在所在列（行）滚动区里的框（`frames`）+ 那个滚动区在看板坐标系里的框（`lanes`），都是排版、滚动后记下、不触发重绘。
/// 分两段记：卡直接记看板坐标系里的框的话，列里一让位每张卡每帧都要换算一遍跨过滚动区的坐标，大库里一次换列主线程多出近一半的指令。
/// 不用 `matchedGeometryEffect` 对两头：它取的是撤掉那张此刻的框，懒加载栈里撤掉的那张从第二帧起排在栈顶，飞的第一帧从列顶起跳。
@MainActor @Observable final class BoardMoves {
    nonisolated static let space = "boardStage"

    nonisolated struct Departure: Sendable {
        let column: TaskBoard.Column
        let frame: CGRect
        let at: ContinuousClock.Instant
    }

    let departures = BoardDepartures()
    @ObservationIgnored private var landing: Set<TaskBoard.Flight> = []
    @ObservationIgnored var frames: [TaskBoard.Flight: (lane: TaskBoard.Column, frame: CGRect)] = [:] { didSet { land() } }
    /// 此刻排出来的卡（值是那一份视图自己的记号）。懒加载撤掉的卡留着撤掉前的框：一下跳过几屏（拖滚动条）时那个框还在可视区里，
    /// 按住会拎起早已不在那儿的卡、排序会把它算进去，所以取框只认排出来的（`laid`）。
    @ObservationIgnored var shown: [TaskBoard.Flight: UUID] = [:]
    @ObservationIgnored var stacks: [UUID: Stack] = [:] { didSet { land() } }
    @ObservationIgnored var lanes: [TaskBoard.Column: CGRect] = [:]

    @ObservationIgnored var areas: [TaskBoard.Column: CGRect] = [:]
    @ObservationIgnored var origin = CGPoint.zero
    @ObservationIgnored var reduceMotion = false
    @ObservationIgnored var hand: CGRect?
    @ObservationIgnored var shifted: ContinuousClock.Instant?
    @ObservationIgnored var aimed: (finger: CGPoint, board: TaskBoard, row: Bool)?
    @ObservationIgnored var asking = false {
        didSet { if oldValue, !asking, held?.phase == .pending { pend() } }
    }
    @ObservationIgnored var waiting: Task<Void, Never>?
    var held: Held?
    var float: Float?
    var point = CGPoint.zero
    var over: TaskBoard.Column?
    var slot: Int?
    var placed: Placed?
    var pull: Pull?

    fileprivate func read(_ board: TaskBoard, from before: TaskBoard) {
        var moved = board.moved(from: before)
        let now = ContinuousClock.now
        var shed: (id: TaskBoard.Flight, from: TaskBoard.Column, frame: CGRect)?
        if let held, held.phase == .pending, let new = board.renamed(held.id, from: before) {
            shed = frame(of: held.id).map { (held.id, new.from, $0) }
            self.held?.id = new.id
            if new.to != new.from { moved[new.id] = new.from }
        }
        if let hung = self.held, before.column(of: hung.id) != nil, board.column(of: hung.id) == nil { leave() }
        var from: [TaskBoard.Flight: Departure] = moved.reduce(into: [:]) { departures, move in
            guard let frame = frame(of: move.key) else { return }
            departures[move.key] = Departure(column: move.value, frame: frame, at: now)
        }
        if let hand = takeoff(moved, lands: { board.column(of: $0) }), let column = moved[hand.id] { from[hand.id] = Departure(column: column, frame: hand.frame, at: now) }
        if let shed { from[shed.id] = Departure(column: shed.from, frame: shed.frame, at: now) }
        if board.todo.map(\.id) != before.todo.map(\.id) {
            if placed != nil { placed = nil }
            if let slot, let id = held?.card.task, held?.phase == .dragging {
                let next = before.todo.indices.contains(slot) ? before.todo[slot].id : nil
                let wanted = next.flatMap { next in board.todo.firstIndex { $0.id == next } } ?? board.todo.count
                self.slot = board.slots(for: id).min { abs($0 - wanted) < abs($1 - wanted) }
            }
        }
        if aimed != nil { aimed?.board = board }
        departures.add(from, dropping: board.entered(from: before), at: now)
        if !moved.isEmpty { landing = Set(moved.keys) }
    }

    func lands(in flights: [TaskBoard.Flight]) -> Bool { !landing.isEmpty && flights.contains(where: landing.contains) }
}

/// iOS 上转场在渲染线程上求值，所以是加锁的一份，不是主线程上的状态。
/// 一趟飞行要飞完才撤下（`Motion.Spring.travel` 收住的时长）：飞着时又来一份没人换列的看板，正在飞的那张、刚撤的那张再求值转场时照样认得出自己在飞；
/// 过了这么久就不算数；还没飞完就离开看板或又回来的，读看板那一处当场撤掉它的记录（`BoardMoves.read`），照常淡出淡入。
nonisolated final class BoardDepartures: Sendable {
    private let state = Mutex<[TaskBoard.Flight: BoardMoves.Departure]>([:])
    private static let lasts = Duration.seconds(Motion.Spring.travel.settlingDuration)

    func callAsFunction(_ id: TaskBoard.Flight) -> BoardMoves.Departure? {
        state.withLock { $0[id] }.flatMap { ContinuousClock.now - $0.at < Self.lasts ? $0 : nil }
    }

    fileprivate func add(_ departures: [TaskBoard.Flight: BoardMoves.Departure], dropping gone: Set<TaskBoard.Flight>, at now: ContinuousClock.Instant) {
        state.withLock { current in
            current = current.filter { now - $0.value.at < Self.lasts && !gone.contains($0.key) }.merging(departures) { _, new in new }
        }
    }
}

extension View {
    /// 卡换列是这一列删一张、那一列添一张，两张同一个身份（`TaskBoard.Flight`，换列不换），在同一个动画事务里（`showingBoard`）：旧的当场撤掉，新的在原处接上、平移到新处，只留一张在飞。
    /// 它按这一列的终态排好，一路不重排、不缩放，只是渲染时的位移：插值整个框的话每帧按插值的宽高重排一遍字，字逐帧挪动，主线程也跟不上；从旧的大小缩放过来的话，两列宽高比不同，字被横着拉宽。
    /// 不让旧的那张淡出、与新的交叉淡：懒加载栈里撤掉的那张从第二帧起排在栈顶，淡着的旧样子在列顶闪一下。
    /// 飞行要越过所在列、行的边，所以列与行的滚动区不裁内容（`scrollClipDisabled`；超出窗口的照样被窗口裁掉）。
    func boardFlight(_ id: TaskBoard.Flight) -> some View { modifier(BoardFlight(id: id)) }

    func boardLane(_ column: TaskBoard.Column) -> some View { modifier(BoardLaneFrame(column: column)) }
}

private struct BoardLaneFrame: ViewModifier {
    let column: TaskBoard.Column
    @Environment(\.boardMoves) private var moves

    func body(content: Content) -> some View {
        content
            .environment(\.boardLane, column)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardMoves.space)) } action: { moves?.lanes[column] = $0 }
    }
}

private struct BoardFlight: ViewModifier {
    let id: TaskBoard.Flight
    @Environment(\.boardMoves) private var moves
    @Environment(\.boardLane) private var lane
    @Environment(\.boardRow) private var row
    @State private var token = UUID()

    func body(content: Content) -> some View {
        if let moves, let lane {
            let held = moves.held.map { $0.id == id && $0.phase != .landing } ?? false
            content
                .opacity(held ? 0 : 1)
                .background { if held { BoardWell() } }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { if !row { moves.frames[id] = (lane, $0) } }
                // 按记号认：卡换列时新的那份先出现、旧的那份后撤，旧的撤掉时不把新的也摘了
                .onAppear { if !row { moves.shown[id] = token } }
                .onDisappear { if moves.shown[id] == token { moves.shown[id] = nil } }
                .containerValue(\.boardFlight, id)
                .transition(.board(id, moves.departures))
        } else {
            content
        }
    }
}

extension ContainerValues {
    @Entry var boardFlight: TaskBoard.Flight?
}

extension BoardMoves {
    struct Stack {
        let lane: TaskBoard.Column
        var frame = CGRect.null
        var ids: [TaskBoard.Flight?] = []
        var height: CGFloat = 0
        var pitch: CGFloat = 0
    }
}

extension View {
    /// 手机的行里一小列（`BoardRowLane`）记它排在哪、里面是哪几张：行里各格一样高，卡的框按第几格算（`BoardMoves.laid`）。
    /// 不挂在卡上记：行把卡一格一格重新摆（`Group(subviews:)`），卡换小列时它身上那一份不报新位置（实测：卡的状态跟着卡走、位置却是另一格的），
    /// 留着的旧框正好盖在挪进它原处的那张卡上，按住那张拎起来的是它。也不挂在格上记：格上多套一层，卡换行时的飞行就丢了，旧的那张在原处露两帧（实测）。
    func boardStack(_ ids: [TaskBoard.Flight?], in lane: TaskBoard.Column, height: CGFloat, pitch: CGFloat) -> some View {
        modifier(BoardStackSpot(ids: ids, lane: lane, height: height, pitch: pitch))
    }
}

private struct BoardStackSpot: ViewModifier {
    let ids: [TaskBoard.Flight?]
    let lane: TaskBoard.Column
    let height: CGFloat
    let pitch: CGFloat
    @Environment(\.boardMoves) private var moves
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { moves?.stacks[token, default: BoardMoves.Stack(lane: lane)].frame = $0 }
            .onChange(of: [AnyHashable(ids), AnyHashable(height), AnyHashable(pitch)], initial: true) {
                var stack = moves?.stacks[token] ?? BoardMoves.Stack(lane: lane)
                (stack.ids, stack.height, stack.pitch) = (ids, height, pitch)
                moves?.stacks[token] = stack
            }
            .onDisappear { moves?.stacks[token] = nil }
    }
}

extension Transition where Self == BoardPresence {
    /// 三段的 `body` 都写明 `nonisolated`：协议把它标成主线程，SwiftUI 在 iOS 上却由渲染线程求值（`com.apple.SwiftUI.AsyncRenderer`）。
    /// 只在类型上写 `nonisolated` 不够，`body` 照样从协议继承主线程隔离，里面的闭包都带主线程检查，渲染线程一调就崩；
    /// 写在 `body` 上，里面用到的类型、环境键、常量都得不带隔离，编译器替它把关。
    static func board(_ id: TaskBoard.Flight, _ departures: BoardDepartures) -> some Transition {
        BoardPresence(id: id, departures: departures)
            .combined(with: BoardFade(id: id, departures: departures).animation(Motion.fade))
            .combined(with: BoardDrop(id: id, departures: departures).animation(nil))
    }
}

/// 平移是渲染时插值的效果，起点与终点各算一次，途中每帧不重算卡的内容。撤掉的那张（`didDisappear`）什么都不加：
/// 给它换环境、挂效果，它所在的那一列会整列跳一下。
nonisolated struct BoardPresence: Transition {
    let id: TaskBoard.Flight
    let departures: BoardDepartures

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        let arrival = phase == .didDisappear ? nil : departures(id)
        content
            .environment(\.boardArrival, arrival.map { BoardArrival(from: $0.column, landed: phase.isIdentity) })
            .visualEffect { [start = phase == .willAppear ? arrival?.frame : nil] effect, proxy in
                let own = proxy.frame(in: .named(BoardMoves.space))
                let start = start ?? own
                return effect.offset(x: start.midX - own.midX, y: start.midY - own.midY)
            }
    }
}

nonisolated private struct BoardFade: Transition {
    let id: TaskBoard.Flight
    let departures: BoardDepartures

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase.isIdentity || departures(id) != nil ? 1 : 0)
    }
}

nonisolated private struct BoardDrop: Transition {
    let id: TaskBoard.Flight
    let departures: BoardDepartures

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.opacity(phase == .didDisappear && departures(id) != nil ? 0 : 1)
    }
}

extension View {
    /// 看板画的是共用的那次读取（`SessionFeed.board`），不另读。`shown` 是页上画着的那一份：在眼前时新的一份连同换列的飞行一起换上
    /// （换上之前 `BoardMoves.read` 记好谁从哪飞）；不在眼前时留着不动、页不跟着重画，回到眼前的那一下直接换成最新的，不重读、不飞：
    /// 离开期间的变化直接显示，同会话里离开期间到的字（`Reveal`）。
    func showingBoard(_ shown: Binding<TaskBoard?>) -> some View { modifier(BoardShowing(shown: shown)) }
}

private struct BoardShowing: ViewModifier {
    @Binding var shown: TaskBoard?
    @Environment(AppServices.self) private var services
    @PageActive private var active
    @State private var moves = BoardMoves()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.boardMoves, moves)
            .onChange(of: active, initial: true) {
                guard active || shown == nil else { return }
                withTransaction(\.disablesAnimations, true) { shown = services.sessionFeed.board }
            }
            .onChange(of: services.sessionFeed.board) { _, next in
                guard active, let shown else { return }
                moves.read(next, from: shown)
                withAnimation(Motion.spatial(Motion.travel, reduceMotion: reduceMotion)) { self.shown = next }
            }
    }
}
