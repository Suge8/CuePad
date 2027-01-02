import CueStore
import Synchronization
import SwiftUI

extension EnvironmentValues {
    @Entry var boardMoves: BoardMoves?
    @Entry var boardLane: TaskBoard.Column?
}

/// 撤掉的那张用的是它上一次排版时的样子（转场在它身上），那时还不知道看板要变，所以这一份不走环境的值，
/// 是读看板那一处在换上新看板之前写好（`read`）、两头在转场开始时来读的同一份（`BoardDepartures`）：新看板一步换上，不先排一次标出谁要走（多等一帧）。
/// 原处 = 卡在所在列滚动区里的框（`frames`）+ 那个滚动区在看板坐标系里的框（`lanes`），都是排版、滚动后记下、不触发重绘。
/// 分两段记：卡直接记看板坐标系里的框的话，列里一让位每张卡每帧都要换算一遍跨过滚动区的坐标，大库里一次换列主线程多出近一半的指令。
/// 不用 `matchedGeometryEffect` 对两头：它取的是撤掉那张此刻的框，懒加载栈里撤掉的那张从第二帧起排在栈顶，飞的第一帧从列顶起跳。
@MainActor @Observable final class BoardMoves {
    nonisolated static let space = "boardStage"

    nonisolated struct Departure: Sendable {
        let frame: CGRect
        let at: ContinuousClock.Instant
    }

    let departures = BoardDepartures()
    @ObservationIgnored private var landing: Set<TaskBoard.Flight> = []
    @ObservationIgnored var frames: [TaskBoard.Flight: (lane: TaskBoard.Column, frame: CGRect)] = [:] { didSet { land() } }
    /// 此刻排出来的卡（值是那一份视图自己的记号）。懒加载撤掉的卡留着撤掉前的框：一下跳过几屏（拖滚动条）时那个框还在可视区里，
    /// 排序会把它算进去，所以取框只认排出来的（`laid`）。
    @ObservationIgnored var shown: [TaskBoard.Flight: UUID] = [:]
    /// 各列的滚动区（`boardLane`）、接卡的那一处（`boardArea`）
    @ObservationIgnored var lanes = BoardSpots()
    @ObservationIgnored var areas = BoardSpots()
    @ObservationIgnored var hand: CGRect?
    @ObservationIgnored var shifted: ContinuousClock.Instant?
    @ObservationIgnored var aimed: (finger: CGPoint, board: TaskBoard)?
    @ObservationIgnored var asking = false {
        didSet { if oldValue, !asking, held?.phase == .pending { pend() } }
    }
    @ObservationIgnored var waiting: Task<Void, Never>?
    var held: Held?
    /// 放下后停在松手的地方、等看板跟上的那张
    var float: AnyView?
    var point = CGPoint.zero
    var over: TaskBoard.Column?
    var slot: Int?
    var placed: Placed?
    var pull: Pull?

    fileprivate func read(_ board: TaskBoard, from before: TaskBoard, seen: (CGRect, TaskBoard.Column) -> CGRect) {
        let moved = board.moved(from: before)
        let now = ContinuousClock.now
        // 离开看板的，或者进了这里没排出来的一列（总览里收成一块）：没有地方可飞，空位跟着它淡掉
        if let hung = self.held, before.column(of: hung.id) != nil, board.column(of: hung.id).flatMap({ lanes[$0] }) == nil { leave() }
        var from: [TaskBoard.Flight: Departure] = moved.reduce(into: [:]) { departures, move in
            guard let frame = frame(of: move.key, seen: seen) else { return }
            departures[move.key] = Departure(frame: frame, at: now)
        }
        if let hand = takeoff(moved, lands: { board.column(of: $0) }), moved[hand.id] != nil { from[hand.id] = Departure(frame: hand.frame, at: now) }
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
    /// 飞行要越过所在列的边，所以列的滚动区不裁内容（`scrollClipDisabled`；超出窗口的照样被窗口裁掉）。
    /// `flies` 为假时只记位置（拖得起来、落得回去），换列不飞：总览里在跑的是一行字、等你的是一块大卡，一行字的地方冒出一张大卡再飞上去，比原地淡入更乱。
    func boardFlight(_ id: TaskBoard.Flight, flies: Bool = true) -> some View { modifier(BoardFlight(id: id, flies: flies)) }
}

extension ScrollView {
    /// 卡的框从滚动区的内边距里面算起（`.scrollView`），列的框也得量在 `safeAreaPadding` 里面，差多少卡就偏多少：只有 `ScrollView` 自己挂得上，挂不到外面去。
    func boardLane(_ column: TaskBoard.Column) -> some View { environment(\.boardLane, column).boardSpot(\.lanes, column) }
}

/// 各列的一处此刻在看板坐标系里的框，跟着视图来去：撤掉的不在里面（总览里空了的那段、横过来又竖回去的四列），不然手指底下认出的还是它。
/// 换一份视图时新的先来、旧的后走，所以按对象认，旧的走时不把新的也摘了。
@MainActor struct BoardSpots {
    final class Spot { var frame = CGRect.null }

    private var placed: [TaskBoard.Column: Spot] = [:]

    subscript(column: TaskBoard.Column) -> CGRect? { placed[column].flatMap { $0.frame.isNull ? nil : $0.frame } }

    func column(at point: CGPoint) -> TaskBoard.Column? { placed.first { $0.value.frame.contains(point) }?.key }

    fileprivate mutating func place(_ spot: Spot, at column: TaskBoard.Column) { placed[column] = spot }

    fileprivate mutating func remove(_ spot: Spot, from column: TaskBoard.Column) { if placed[column] === spot { placed[column] = nil } }
}

extension View {
    func boardSpot(_ spots: ReferenceWritableKeyPath<BoardMoves, BoardSpots>, _ column: TaskBoard.Column) -> some View {
        modifier(BoardSpotMark(spots: spots, column: column))
    }
}

private struct BoardSpotMark: ViewModifier {
    let spots: ReferenceWritableKeyPath<BoardMoves, BoardSpots>
    let column: TaskBoard.Column
    @Environment(\.boardMoves) private var moves
    @State private var spot = BoardSpots.Spot()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardMoves.space)) } action: { spot.frame = $0 }
            .onAppear { moves?[keyPath: spots].place(spot, at: column) }
            .onDisappear { moves?[keyPath: spots].remove(spot, from: column) }
    }
}

private struct BoardFlight: ViewModifier {
    let id: TaskBoard.Flight
    let flies: Bool
    @Environment(\.boardMoves) private var moves
    @Environment(\.boardLane) private var lane
    @State private var token = UUID()

    private var work: UUID? { if case .task(let id) = id { id } else { nil } }

    func body(content: Content) -> some View {
        if let moves, let lane {
            let held = moves.held.map { $0.id == id && $0.phase != .landing } ?? false
            content.slid()
                .changeLight(work, radius: Radius.card)
                .relaySpot(task: work, edge: .block(Radius.card))
                .opacity(held ? 0 : 1)
                .background { if held { BoardWell() } }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { moves.frames[id] = (lane, $0) }
                // 按记号认：卡换列时新的那份先出现、旧的那份后撤，旧的撤掉时不把新的也摘了
                .onAppear { moves.shown[id] = token }
                .onDisappear { if moves.shown[id] == token { moves.shown[id] = nil } }
                .transition(flies ? AnyTransition(.board(id, moves.departures)) : .opacity)
        } else {
            content
        }
    }
}

extension Transition where Self == BoardPresence {
    /// 三段的 `body` 都写明 `nonisolated`：协议把它标成主线程，SwiftUI 在 iOS 上却由渲染线程求值（`com.apple.SwiftUI.AsyncRenderer`）。
    /// 只在类型上写 `nonisolated` 不够，`body` 照样从协议继承主线程隔离，里面的闭包都带主线程检查，渲染线程一调就崩；
    /// 写在 `body` 上，里面用到的类型、环境键、常量都得不带隔离，编译器替它把关。
    static func board(_ id: TaskBoard.Flight, _ departures: BoardDepartures) -> some Transition {
        BoardPresence(id: id, departures: departures).unslid()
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
        content
            .visualEffect { [start = phase == .willAppear ? departures(id)?.frame : nil] effect, proxy in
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
    /// 看板画的是会话条与看板共用的那一份（`Lineup.board`），不另读。`shown` 是页上画着的那一份：在眼前时新的一份连同换列的飞行一起换上
    /// （换上之前 `BoardMoves.read` 记好谁从哪飞）；不在眼前时留着不动、页不跟着重画，回到眼前的那一下直接换成最新的，不重读、不飞：
    /// 离开期间的变化直接显示，同会话里离开期间到的字（`Reveal`）。
    func showingBoard(_ shown: Binding<TaskBoard?>) -> some View { modifier(BoardShowing(shown: shown)) }
}

private struct BoardShowing: ViewModifier {
    @Binding var shown: TaskBoard?
    @Environment(Workspace.self) private var workspace
    @PageActive private var active
    @State private var moves = BoardMoves()

    func body(content: Content) -> some View {
        content
            .environment(\.boardMoves, moves)
            .onAppear(perform: attend)
            .onChange(of: active, attend)
            .onDisappear { workspace.lineup.boards[ObjectIdentifier(moves)] = nil }
    }

    private func attend() {
        let lineup = workspace.lineup
        lineup.boards[ObjectIdentifier(moves)] = active ? { next in
            if let shown { moves.read(next, from: shown) { lineup.seen($0, in: $1) } }
            shown = next
        } : nil
        guard active || shown == nil else { return }
        withTransaction(\.disablesAnimations, true) { shown = lineup.board }
    }
}
