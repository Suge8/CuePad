import CueStore
import SwiftUI

/// 看板上拖一张卡：两端都是系统的拖放，卡由系统画着跟手，能拖出看板（并排的会话格、别的窗口）。触屏上它与长按菜单是系统的同一次长按：
/// 卡只抬起一次，按着不动出菜单，一挪就拖走。
/// 拖着时原处留一个空位；在待办上空位跟着指针走、别的卡当场让开，松手就落在空位里，写库在后面跟。
/// 放到别的列上的卡先停在松手的地方，等看板读到它换了列，从那里飞进去（`BoardMoves.read`）；要先问一句的（`asking`）问着时一直停在那儿；
/// 飞的那一路手里这张陪着、裁成那边的大小、一路淡掉：两列里卡的样子不一样，看起来是一张卡边走边变样，不是这张没了、那张冒出来。
/// 等不到（不接、问了没答应）就回到原处。Mac 上松手时系统画的那张当场没了，换一张自己画的停着（`BoardFloat`）；触屏上它自己在松手的地方收小淡掉，不另画。
/// 总览里那一列收成了一块（`BoardOverview`）：没有哪张卡的位置可飞，系统那张就在那一块上收掉。
/// 否决过：一条插入线——线只说"这里"，卡落下前后别的卡各跳一次。
extension BoardMoves {
    struct Held: Equatable {
        enum Phase { case dragging, settling, pending, landing, leaving }

        let card: DraggedCard
        let id: TaskBoard.Flight
        let size: CGSize
        var phase = Phase.dragging
        var lane: TaskBoard.Column?
        var home: CGRect?
    }

    struct Placed: Equatable {
        let task: UUID
        let slot: Int
    }

    struct Pull: Equatable {
        let column: TaskBoard.Column
        let edge: VerticalEdge
    }

    var making: Placed? {
        if let placed { return placed }
        guard over == .todo, let slot, let task = held?.card.task else { return nil }
        return Placed(task: task, slot: slot)
    }

    private static let grace = Duration.milliseconds(600)
    private static let relayout = Duration.milliseconds(50)
    private static let patience = 6
    private static let reach: CGFloat = 36

    private func laid(of id: TaskBoard.Flight) -> (lane: TaskBoard.Column, frame: CGRect)? {
        shown[id] == nil ? nil : frames[id]
    }

    func frame(of id: TaskBoard.Flight, seen: (CGRect, TaskBoard.Column) -> CGRect = { frame, _ in frame }) -> CGRect? {
        guard let card = laid(of: id), let lane = lanes[card.lane] else { return nil }
        return seen(card.frame, card.lane).offsetBy(dx: lane.minX, dy: lane.minY)
    }

    // MARK: 拖着

    /// 起止都由拖的那一头报（`CardDrags`）：拖到看板外放下或取消了，落点收不到。
    func began(_ card: DraggedCard, flight: TaskBoard.Flight) {
        clear()
        held = Held(card: card, id: flight, size: laid(of: flight)?.frame.size ?? .zero)
    }

    func ended() {
        if held?.phase == .dragging { clear() }
    }

    func hover(_ card: DraggedCard, at local: CGPoint, in column: TaskBoard.Column, on board: TaskBoard) {
        guard held?.card == card, held?.phase == .dragging, let area = areas[column] else { return }
        let point = CGPoint(x: area.minX + local.x, y: area.minY + local.y)
        aim(card, at: point, in: column, on: board)
        // 触屏上系统拖放到了滚动区的边自己会滚；Mac 不会
        #if os(macOS)
        aimed = (point, board)
        pull(card, at: point, on: board)
        #endif
    }

    func leave(_ column: TaskBoard.Column) {
        guard over == column else { return }
        over = nil
        slot = nil
        pull = nil
        aimed = nil
    }

    func drop(
        _ card: DraggedCard, at local: CGPoint, in column: TaskBoard.Column, on board: TaskBoard, face: (TaskBoard.Flight) -> AnyView?
    ) -> TaskBoard.Drop? {
        hover(card, at: local, in: column, on: board)
        guard let held, held.card == card, held.phase == .dragging, let area = areas[column] else { return nil }
        let drop = board.drop(card, into: column, at: slot)
        let spot = CGPoint(x: area.minX + local.x, y: area.minY + local.y)
        hand = CGRect(x: spot.x - held.size.width / 2, y: spot.y - held.size.height / 2, width: held.size.width, height: held.size.height)
        if Self.waits(drop), let face = face(held.id) {
            point = spot
            float = face
        }
        land(drop)
        return drop
    }

    private func pull(_ card: DraggedCard, at point: CGPoint, on board: TaskBoard) {
        var edge: VerticalEdge?
        if over == .todo, let slot, let id = card.task, let lane = lanes[.todo] {
            let allowed = board.slots(for: id)
            let ahead = allowed.contains { $0 > slot }, behind = allowed.contains { $0 < slot }
            let top = lane.minY + BoardColumnHeader.height + 2 * BoardCardMetrics.inset
            edge = point.y > lane.maxY - Self.reach && ahead ? .bottom : point.y < top + Self.reach && behind ? .top : nil
        }
        let pull = edge.map { Pull(column: .todo, edge: $0) }
        if self.pull != pull { self.pull = pull }
    }

    func reaim() {
        guard let held, held.phase == .dragging, let aimed else { return }
        shifted = nil
        aim(held.card, at: aimed.finger, in: areas.column(at: aimed.finger), on: aimed.board)
        pull(held.card, at: aimed.finger, on: aimed.board)
    }

    // MARK: 落下

    private func aim(_ card: DraggedCard, at point: CGPoint, in column: TaskBoard.Column?, on board: TaskBoard) {
        let column = column.flatMap { board.drop(card, into: $0, at: nil) == nil ? nil : $0 }
        let slot = column == .todo ? slot(for: card, at: point, on: board) : nil
        if over != column { over = column }
        if self.slot != slot { self.slot = slot }
    }

    private func slot(for card: DraggedCard, at point: CGPoint, on board: TaskBoard) -> Int? {
        guard let id = card.task, let lane = lanes[.todo] else { return nil }
        let allowed = board.slots(for: id)
        guard !allowed.isEmpty else { return nil }
        if let slot, let shifted, ContinuousClock.now - shifted < Self.relayout { return slot }
        let pointer = point.y - lane.minY
        let others = board.todo.enumerated().compactMap { index, item in item.id == id ? nil : laid(of: item.flight).map { (index: index, frame: $0.frame) } }
        let wanted = others.last { $0.frame.midY < pointer }.map { $0.index + 1 } ?? others.first?.index ?? 0
        let next = allowed.min { abs($0 - wanted) < abs($1 - wanted) }
        if next != slot { shifted = .now }
        return next
    }

    private func land(_ drop: TaskBoard.Drop?) {
        let slot = slot
        switch drop {
        case .place(let id, _?), .backToTodo(let id, _?): place(slot.map { Placed(task: id, slot: $0) })
        default: break
        }
        over = nil
        self.slot = nil
        pull = nil
        aimed = nil
        if Self.waits(drop) { pend() } else { settle() }
    }

    private static func waits(_ drop: TaskBoard.Drop?) -> Bool {
        switch drop {
        case nil, .place: false
        default: true
        }
    }

    private func place(_ placed: Placed?) {
        self.placed = placed
        guard let placed else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            if self.placed == placed { withAnimation(Motion.nudge) { self.placed = nil } }
        }
    }

    private func settle() {
        guard let held else { return }
        guard float != nil, !Motion.reduced, let home = frame(of: held.id) else { return clear() }
        self.held?.phase = .settling
        withAnimation(Motion.release) { point = CGPoint(x: home.midX, y: home.midY) } completion: {
            if self.held?.id == held.id, self.held?.phase == .settling { self.clear() }
        }
    }

    func pend() {
        guard held != nil else { return }
        held?.phase = .pending
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: Self.grace)
            guard !Task.isCancelled, !asking else { return }
            giveUp()
        }
    }

    func decline() {
        guard held?.phase == .pending else { return }
        waiting?.cancel()
        giveUp()
    }

    func leave() {
        guard held?.phase == .pending else { return }
        withAnimation(Motion.fade) { held?.phase = .leaving }
        waiting?.cancel()
        waiting = Task {
            // 撤掉的那张还在原处淡：这会儿就放开的话它又露一下
            try? await Task.sleep(for: .seconds(Motion.Spring.travel.settlingDuration))
            if !Task.isCancelled { clear() }
        }
    }

    private func giveUp() {
        if placed != nil { withAnimation(Motion.nudge) { placed = nil } }
        settle()
    }

    func takeoff(_ moved: [TaskBoard.Flight: TaskBoard.Column], lands: (TaskBoard.Flight) -> TaskBoard.Column?) -> (id: TaskBoard.Flight, frame: CGRect)? {
        guard let held, held.phase == .pending, moved[held.id] != nil else { return nil }
        guard float != nil, !Motion.reduced, let column = lands(held.id) else {
            let frame = hand
            clear()
            return frame.map { (held.id, $0) }
        }
        waiting?.cancel()
        self.held?.phase = .landing
        self.held?.lane = column
        waiting = Task {
            for _ in 0..<Self.patience where self.held?.home == nil {
                await NextFrame.wait()
                if Task.isCancelled { return }
                land()
            }
            if self.held?.home == nil { clear() }
        }
        return (held.id, CGRect(x: point.x - held.size.width / 2, y: point.y - held.size.height / 2, width: held.size.width, height: held.size.height))
    }

    func land() {
        guard let held, held.phase == .landing, let home = home(of: held), home != held.home else { return }
        withAnimation(Motion.travel) {
            self.held?.home = home
            point = CGPoint(x: home.midX, y: home.midY)
        } completion: {
            if self.held?.id == held.id, self.held?.phase == .landing, self.held?.home == home { self.clear() }
        }
    }

    private func home(of held: Held) -> CGRect? { laid(of: held.id)?.lane == held.lane ? frame(of: held.id) : nil }

    /// 不带动画：带着动画露出、看板又正好换上新的一份时，SwiftUI 漏画这一张，原处一直空着（iOS 27 实测）。
    private func clear() {
        waiting?.cancel()
        held = nil
        float = nil
        hand = nil
        aimed = nil
        if over != nil { over = nil }
        if slot != nil { slot = nil }
        if pull != nil { pull = nil }
    }
}
