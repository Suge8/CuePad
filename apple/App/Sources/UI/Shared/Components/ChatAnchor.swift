import Synchronization
import SwiftUI

/// 正在读的那一条：排版把读到的那一处挪了，就报出挪了多少，滚动区当场把可见区跟过去，正在读的不动。
/// 只按挪了多少补，不按记下时可见区在哪：读数常常把用户这一下滚动与排版的变化一起报上来，按位置补就把用户的滚动也退回去了。
/// 否决的方案：滚动位置按滚动目标认（`scrollPosition` 加 `scrollTargetLayout`）只保证那一段"还看得见"，段有几屏高，改宽时正在读的照样被推走；
/// 懒加载栈会保持最上面那条可见的视图，但它的总高与偏移按估计推，贴底会落在内容外（`ChatScroll` 头注释）；
/// 排版给的 `bounds` 原点不可靠（同一列有时按父视图的坐标、有时从 0 起），所以各层只记相对自己上沿的位置。
/// 记录在排版里写、在读数闭包（主线程）里读；排版不保证在主线程（动画由 SwiftUI 的渲染线程推进时，排版就在那条线程上跑），
/// 所以带锁，排版的回调也只捕获能跨线程的值；它不是状态，写它不触发更新。
/// 宽为 0 的排版不记：系统排滚动区的边时会按 0 宽问最小尺寸，整段对话一字一行地排一遍、摆一遍（各段上万点高），那不是读者看到的，
/// 记下的话量过的段高、各条在段里的位置都按它算。现在由 `ChatFill` 拦在外面，这里不靠它。
nonisolated final class ChatAnchor: Sendable {
    struct Span: Equatable {
        let id: UUID
        let top: CGFloat
        let height: CGFloat
    }

    struct Tracked: Equatable {
        var shift: CGFloat = 0
        var layout = 0
        var onScreen: Set<UUID> = []
        /// 只为它变了时也报一次读数，箭头好再认一遍（`ContentLift.tells`）：离屏的空白换成真的，总高没变，滚动视图那边一点动静没有
        var edge = Edge.unlaid
    }

    /// 上一条从哪往上找：`before`，还没从可见区顶上过去的头一条之前；`end`，各条都过去了
    enum Edge: Equatable { case unlaid, before(UUID), end }

    private struct Mark {
        let run: Span
        let row: Span?
        let point: CGFloat
        let width: CGFloat
    }

    /// 钮在底边的折叠正开合着（`rises`）：留在原处的不是正在读的那一处，是钮底下的
    private struct Hold {
        /// 它那一条；`nil`：在跑的那一轮，在对话最末
        let row: UUID?
        /// 那一条的下沿在内容的哪
        var foot: CGFloat
        /// 最后一步是排到第几次时说的：再排过一次就交还
        let ends: Int?
        /// 走到一半不用折了（改宽后一行放得下），没人来说走完：过一小会儿作罢
        let until = ContinuousClock.now + .seconds(Motion.Glide.duration)
    }

    private struct Segment {
        var ids: [UUID] = []
        var rows: [Span] = []
        var height: CGFloat?
    }

    private struct State {
        var runs: [Span] = []
        /// 各段之后还有在跑的那一轮：从哪起，连它一起到哪
        var live: CGFloat = 0
        var end: CGFloat = 0
        /// 在跑的那一轮最新说的那段，从那一轮的上沿往下多远
        var spoken: (id: UUID, top: CGFloat)?
        /// 摆着的作品各在内容的哪
        var works: [UUID: Span] = [:]
        var real: Set<UUID> = []
        var segments: [UUID: Segment] = [:]
        /// 各条在它那段里占的高（到下一条的上沿；段里最后一条是它自己的高），按最近一次真排记。
        var extents: [UUID: CGFloat] = [:]
        /// 那一条从离它上沿多远看起：回答前面还摆着中途说的话时不是 0。按最近一次真排记
        var leads: [UUID: CGFloat] = [:]
        var width: CGFloat = 0
        var layout = 0
        var seen = 0
        var mark: Mark?
        /// 冲着哪条去的、它从内容的哪起：他没动之前，留在原处的是它。它停在屏中间，上面那条里晚到的图会把它推下去
        var aim: (row: UUID, top: CGFloat)?
        var hold: Hold?
        /// 他去过别处几趟
        var trips = 0
        /// 上次读数时露着的多高，往上最多滚到哪
        var height: CGFloat = 0
        var highest: CGFloat = 0
        /// 他该在哪：露着的那一片从内容的哪起，按最近一次排版算。改它的只有我们挪（`put`、`take`）和他自己滚（`scrolled`）；读数、平台对齐到像素、内容还没长上来先裁到底，都不改它
        var place: CGFloat = 0
        /// 读到的那一处在内容里挪了、还没取走的（`take`）：一次更新里接连排几次版（拖窗口边）时读数 action 只拿到最后一次读数，各次的挪动攒在这里。
        var pending: CGFloat = 0
        /// 正在读的那一处没了（那一条撤走了，或收得比那一处还短），没有原处可留
        var gone = false
        /// 可见区跟着读到的那一处走，还是停在最新处
        var keeping = false
        /// 停在最新处时露着的从哪起
        var newest: CGFloat = 0
        /// 跟过去之后露着的从哪起。跟着最新的按马上要停的那一处认，不按读数：放过去之前的那次读数里，那里还是别的几条
        var top: CGFloat { keeping ? max(place + pending, highest) : newest }
        var eased = false
    }

    /// 上沿只被盖住这么一点的那条还算看得见：往它跳只挪一小步，像没点着。
    private let begins: CGFloat = 44

    private let state = Mutex(State())

    func laid(runs: [Span], real: Set<UUID>, live: CGFloat, to end: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        state.withLock { state in
            for run in runs where real.contains(run.id) { state.segments[run.id, default: Segment()].height = run.height }
            state.live = live
            guard runs != state.runs || end != state.end || real != state.real || width != state.width else { return }
            state.runs = runs
            state.end = end
            state.real = real
            state.width = width
            state.layout += 1
        }
    }

    func laid(rows: [Span], of ids: [UUID], in run: UUID, width: CGFloat) {
        guard width > 0 else { return }
        state.withLock { state in
            guard state.segments[run]?.ids != ids || state.segments[run]?.rows != rows else { return }
            for (index, row) in rows.enumerated() { state.extents[row.id] = index + 1 < rows.count ? rows[index + 1].top - row.top : row.height }
            state.segments[run, default: Segment()].ids = ids
            state.segments[run, default: Segment()].rows = rows
            state.layout += 1
        }
    }

    /// 对话末尾（在跑的那一轮）在不在眼前
    var showsEnd: Bool { state.withLock { $0.live <= $0.top + $0.height } }

    var laidRuns: Set<UUID> { state.withLock { Set($0.runs.lazy.map(\.id)) } }

    /// 那一条排没排过
    func laid(_ row: UUID) -> Bool { state.withLock { $0.extents[row] != nil } }

    func leads(_ lead: CGFloat, of row: UUID) { state.withLock { $0.leads[row] = lead } }

    func speaks(_ spoken: UUID, at top: CGFloat) { state.withLock { $0.spoken = (spoken, top) } }

    /// 那一条从内容的哪看起；在跑的那一轮里最新说的那段也算，它落成回答以后就是单独的一条了
    func start(of row: UUID) -> CGFloat? {
        state.withLock { state in
            if let row = Self.span(of: row, in: state).map({ $0.top + (state.leads[row] ?? 0) }) { return row }
            return state.spoken.flatMap { $0.id == row ? state.live + $0.top : nil }
        }
    }

    /// 内容这次变高变矮带不带动画：带着的（点开一块、细节晚到）系统一帧帧挪，不带的（新到的、收走的）一下挪完
    var eased: Bool { state.withLock(\.eased) }

    func eases(_ eased: Bool) { state.withLock { $0.eased = eased } }

    /// 钮在底边的折叠（`RisingFold`）要变高变矮一步：从这一步到最后一步（`ends`）留在原处的是钮底下的（`Hold`），不是正在读的那一处。`row`：它在哪一条里。
    /// 每走一步说一次，在量高时说：量在摆之前，记着的还是变之前的位置。几块一起开合按最低的那块，不在眼前的不算。
    /// `trips`：这一趟开合起步时他去过别处几趟，由它自己带着（起步那一下还没有，返回给它）；开合到一半他又去了别处，就不再听它的。
    /// 否决的方案：报这一步高了多少，加到正在读的挪了多少上。它在正在读的上面时那里已经算过一遍，途中改宽重新折行又分不清哪些是开合长的。
    /// 只管这一步：同一轮里别的先排了一次、它走到一半没了，都没人管。只按时间、不说走完：停稳之后别人来的也算成它的，正在读的被推走。
    func rises(in row: UUID?, since trips: Int?, ends: Bool) -> Int {
        state.withLock { state in
            let trips = trips ?? state.trips
            guard trips == state.trips else { return trips }
            Self.settle(&state)
            let other = state.hold.flatMap { $0.until > .now ? $0.foot : nil } ?? -.infinity
            if let foot = Self.foot(of: row, in: state), foot >= other { state.hold = Hold(row: row, foot: foot, ends: ends ? state.layout : nil) }
            return trips
        }
    }

    /// 他去了别处（`ContentLift.travel`）
    func leaves() { state.withLock { ($0.trips, $0.hold) = ($0.trips + 1, nil) } }

    func shows(_ works: [UUID], at place: CGRect?) {
        state.withLock { state in for id in works { state.works[id] = place.map { Span(id: id, top: $0.minY, height: $0.height) } } }
    }

    /// 那份作品整个在眼前的上面
    func passed(_ work: UUID) -> Bool { state.withLock { state in state.works[work].map { $0.top + $0.height <= state.top } ?? false } }

    /// 要去的那一处在内容里的位置；还没真排出来的没有。
    func spot(of target: ChatFollow.Target) -> (top: CGFloat, height: CGFloat)? {
        state.withLock { state in
            Self.span(of: target.id, in: state).map { row in target.work.flatMap { state.works[$0] }.map { ($0.top, $0.height) } ?? row }
        }
    }

    /// 从 `y` 往下（或往上）连着多长都是真排着的，到离屏的空白为止。
    func real(from y: CGFloat, down: Bool) -> CGFloat {
        state.withLock { state in
            if down { return state.runs.first { !state.real.contains($0.id) && $0.top + $0.height > y }.map { max(0, $0.top - y) } ?? .infinity }
            return state.runs.last { !state.real.contains($0.id) && $0.top < y }.map { max(0, y - $0.top - $0.height) } ?? .infinity
        }
    }

    /// 各段换成空白时的高：这一段量过就是实测；没量过的按段里各条量过的高加起来，没量过的条按这几段里量过的条的平均补。
    /// 一条都没量过时没得估（`nil`），只能真排。
    func blanks(_ runs: [(id: UUID, rows: [UUID])]) -> [CGFloat?] {
        state.withLock { state in
            var known: CGFloat = 0, count = 0
            let sums = runs.map { _, ids in
                ids.reduce(into: (height: CGFloat(0), unknown: 0)) { sum, id in
                    if let extent = state.extents[id] {
                        sum.height += extent
                        known += extent
                        count += 1
                    } else {
                        sum.unknown += 1
                    }
                }
            }
            let average = count > 0 ? known / CGFloat(count) : nil
            return zip(runs, sums).map { run, sum in
                if let segment = state.segments[run.id], segment.ids == run.rows, let height = segment.height { return height }
                return sum.unknown == 0 ? sum.height : average.map { sum.height + $0 * CGFloat(sum.unknown) }
            }
        }
    }

    var place: CGFloat { state.withLock(\.place) }

    func edge(_ y: CGFloat) -> Edge { state.withLock { Self.edge(y - begins, in: $0) } }

    /// 没跟着最新，停在他翻到的地方
    var keeping: Bool { state.withLock(\.keeping) }

    /// 不跟了，这就算，不等下一次排版
    func keeps() { state.withLock { $0.keeping = true } }

    /// 他去了内容的 `y`，按最近一次排版算的：在这之前攒着的挪动不再算他的。`row`：冲着哪条去的
    func put(_ y: CGFloat, for row: UUID? = nil) {
        state.withLock { state in
            (state.place, state.pending, state.seen, state.aim) = (y, 0, state.layout, row.map { ($0, 0) })
            Self.mark(&state)
        }
    }

    /// 他自己滚到了 `y`
    func scrolled(to y: CGFloat) {
        state.withLock { state in
            Self.settle(&state)
            (state.place, state.aim) = (y, nil)
            Self.mark(&state)
        }
    }

    /// 正在读的那一处挪了多少（取走就清掉），他该在哪跟着挪。`keeps`：滚动区要跟过去；停在最新处时不跟，它就是上面长出、收走的那一截，不算末尾的。
    /// 按此刻攒下的取，不按某次读数报的——两次读数可能报着同一段挪动、各调一次 action，按读数取就跟了两遍。`gone`：正在读的那一处没了。
    func take() -> (moved: CGFloat, keeps: Bool, gone: Bool) {
        state.withLock { state in
            let moved = state.pending, gone = state.gone
            (state.pending, state.gone) = (0, false)
            // 上面不够滚的挪到头为止
            state.place = max(state.place + moved, state.highest)
            return (moved, state.keeping, gone)
        }
    }

    /// 他最多在 `end`：内容收短了，底下没有原处可留的停到底
    func ends(at end: CGFloat) { state.withLock { $0.place = min($0.place, end) } }

    func track(read: CGFloat, height: CGFloat, bottom: CGFloat, newest: CGFloat, keeping: Bool) -> Tracked {
        state.withLock { state in
            state.keeping = keeping
            Self.settle(&state)
            if let ends = state.hold?.ends, ends != state.layout { state.hold = nil }
            (state.height, state.highest, state.newest) = (height, min(read, 0, bottom), newest)
            Self.mark(&state)
            // 不到一点的是平台对齐到像素差的
            let top = state.top, shift = keeping ? (top - read).rounded(.toNearestOrEven) : 0
            return Tracked(
                shift: shift, layout: shift == 0 ? 0 : state.layout, onScreen: Self.onScreen(top, height, state), edge: Self.edge(top - begins, in: state))
        }
    }

    /// 留在原处的那一处到最近一次排版挪了多少，攒着等取走
    private static func settle(_ state: inout State) {
        guard state.layout != state.seen else { return }
        state.seen = state.layout
        if let hold = state.hold, hold.until > .now, let now = span(of: hold.row, in: state) {
            state.pending += now.top + now.height - hold.foot
        } else if let aim = state.aim, let now = span(of: aim.row, in: state) {
            state.pending += now.top - aim.top
        } else if let mark = state.mark {
            if let now = locate(mark, in: state) { state.pending += now - mark.run.top - mark.point }
            if let row = mark.row, let place = span(of: row.id, in: state) {
                // 一长串动静收成一行：读到第一千点的地方，那一条只剩三十五点。当成没挪过的话，矮掉的全算末尾收走的，底下垫出几屏空白，整段被顶出屏幕
                if state.width == mark.width, mark.point - row.top > place.height { state.gone = true }
            } else if mark.row != nil {
                state.gone = true
            }
        }
        mark(&state)
    }

    /// 记下留在原处的那一处此刻在哪
    private static func mark(_ state: inout State) {
        state.mark = mark(at: state.top, height: state.height, in: state)
        state.aim = state.aim.flatMap { aim in span(of: aim.row, in: state).map { (aim.row, $0.top) } }
        if let hold = state.hold, hold.until > .now, let foot = foot(of: hold.row, in: state) { state.hold?.foot = foot } else { state.hold = nil }
    }

    /// 那一条的下沿在内容的哪；不在眼前的没有
    private static func foot(of row: UUID?, in state: State) -> CGFloat? {
        guard let span = span(of: row, in: state), span.top + span.height > state.top, span.top < state.top + state.height else { return nil }
        return span.top + span.height
    }

    /// 那一条在内容里从哪起、多高，还没真排出来的没有；`nil`：各段之后的，在跑的那一轮
    private static func span(of row: UUID?, in state: State) -> (top: CGFloat, height: CGFloat)? {
        guard let row else {
            let top = state.runs.last.map { $0.top + $0.height } ?? 0
            return (top, state.end - top)
        }
        for run in state.runs where state.real.contains(run.id) {
            if let row = state.segments[run.id]?.rows.first(where: { $0.id == row }) { return (run.top + row.top, row.height) }
        }
        return nil
    }

    private static func onScreen(_ top: CGFloat, _ height: CGFloat, _ state: State) -> Set<UUID> {
        Set(state.runs.lazy.filter { $0.top < top + height && $0.top + $0.height > top }.map(\.id))
    }

    /// 认还没过去的头一条，不认过去了的最后一条：那条可能在离屏的空白里，只知道是哪一段，从段头往上找就跳过了好几条
    private static func edge(_ y: CGFloat, in state: State) -> Edge {
        for run in state.runs where run.top + run.height > y {
            guard state.real.contains(run.id), let rows = state.segments[run.id]?.rows else {
                if run.top >= y { return .before(run.id) } else { continue }
            }
            if let row = rows.first(where: { run.top + $0.top >= y }) { return .before(row.id) }
        }
        return state.runs.isEmpty ? .unlaid : .end
    }

    private static func mark(at top: CGFloat, height: CGFloat, in state: State) -> Mark? {
        guard let index = state.runs.firstIndex(where: { $0.top + $0.height > top }) else { return nil }
        let run = state.real.contains(state.runs[index].id)
            ? state.runs[index] : state.runs[index...].first { state.real.contains($0.id) && $0.top < top + height } ?? state.runs[index]
        let inside = top - run.top
        let row = state.real.contains(run.id) ? state.segments[run.id]?.rows.first { $0.top + $0.height > inside } : nil
        return Mark(run: run, row: row, point: inside, width: state.width)
    }

    private static func locate(_ mark: Mark, in state: State) -> CGFloat? {
        func scaled(_ offset: CGFloat, from old: CGFloat, to new: CGFloat) -> CGFloat {
            state.width != mark.width && offset > 0 && old > 0 ? offset * new / old : offset
        }
        if let old = mark.row, let run = state.runs.first(where: { state.segments[$0.id]?.ids.contains(old.id) == true }),
           let row = state.segments[run.id]?.rows.first(where: { $0.id == old.id }) {
            return run.top + row.top + min(scaled(mark.point - old.top, from: old.height, to: row.height), row.height)
        }
        return state.runs.first { $0.id == mark.run.id }.map { run in run.top + scaled(mark.point, from: mark.run.height, to: run.height) }
    }
}
