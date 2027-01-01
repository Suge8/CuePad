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
        var top: CGFloat
        let height: CGFloat
        /// 是 Agent 说完了的一段：从头看它时上面露出多高的一截（`ChatSaid`）
        var lead: CGFloat?
    }

    struct Tracked: Equatable {
        var shift: CGFloat = 0
        var layout = 0
        var onScreen: Set<UUID> = []
        /// 只为它变了时也报一次读数，箭头好再认一遍（`ContentLift.tells`）：离屏的空白换成真的，总高没变，滚动视图那边一点动静没有
        var edge = Edge.unlaid
        /// 他翻着看的那一轮撤掉了，在原处等它的回答：底下空着，不是他翻到了最底
        var waits = false
        /// 出着字时每一帧都报，长不到一点的也报：画面逐帧跟着它走
        var unveiled: CGFloat = 0
    }

    /// 上一条从哪往上找：`before`，还没从可见区顶上过去的头一条之前；`end`，各条都过去了
    enum Edge: Equatable { case unlaid, before(UUID), end }

    private let state = Mutex(State())

    func laid(runs: [Span], real: Set<UUID>, live: CGFloat, to end: CGFloat, speaking: Bool, width: CGFloat) {
        guard width > 0 else { return }
        state.withLock { state in
            for run in runs where real.contains(run.id) { state.segments[run.id, default: Segment()].height = run.height }
            (state.live, state.speaking) = (live, speaking)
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

    /// 对话末尾（新来的字接在那里）在不在眼前
    var showsEnd: Bool { state.withLock { $0.live <= $0.top + $0.height } }

    var laidRuns: Set<UUID> { state.withLock { Set($0.runs.lazy.map(\.id)) } }

    /// 那一条排没排过
    func laid(_ row: UUID) -> Bool { state.withLock { $0.extents[row] != nil } }

    /// 那一条从内容的哪看起，它的 `share` 成处对着 `height` 高的可见区的几成处
    func start(of row: UUID, share: CGFloat, in height: CGFloat) -> CGFloat? {
        state.withLock { state in state.row(row).map { $0.top - ($0.lead ?? 0) + share * ($0.height - height) } }
    }

    /// 内容这次变高变矮带不带动画：带着的（点开一块、细节晚到）系统一帧帧挪，不带的（新到的、收走的）一下挪完
    var eased: Bool { state.withLock(\.eased) }

    func eases(_ eased: Bool) { state.withLock { $0.eased = eased } }

    /// 正在出的字比上一帧多露了 `height`（`UnveiledRuns`）
    func unveils(_ height: CGFloat) {
        guard height > 0 else { return }
        state.withLock { ($0.unveiling, $0.unveiled) = ($0.unveiling + height, $0.unveiled + height) }
    }

    /// 钮在底边的折叠（`RisingFold`）要变高变矮一步：从这一步到最后一步（`ends`）留在原处的是钮底下的（`Hold`），不是正在读的那一处。`row`：它在哪一条里。
    /// 每走一步说一次，在量高时说：量在摆之前，记着的还是变之前的位置。几块一起开合按最低的那块，不在眼前的不算。
    /// `trips`：这一趟开合起步时他去过别处几趟，由它自己带着（起步那一下还没有，返回给它）；开合到一半他又去了别处，就不再听它的。
    /// 否决的方案：报这一步高了多少，加到正在读的挪了多少上。它在正在读的上面时那里已经算过一遍，途中改宽重新折行又分不清哪些是开合长的。
    /// 只管这一步：同一轮里别的先排了一次、它走到一半没了，都没人管。只按时间、不说走完：停稳之后别人来的也算成它的，正在读的被推走。
    func rises(in row: UUID?, since trips: Int?, ends: Bool) -> Int {
        state.withLock { state in
            let trips = trips ?? state.trips
            guard trips == state.trips else { return trips }
            state.settle()
            let other = state.hold.flatMap { $0.until > .now ? $0.foot : nil } ?? -.infinity
            if let foot = state.foot(of: row), foot >= other { state.hold = Hold(row: row, foot: foot, ends: ends ? state.layout : nil) }
            return trips
        }
    }

    /// 他去了别处（`ContentLift.travel`）
    func leaves() { state.withLock { ($0.trips, $0.hold, $0.mark) = ($0.trips + 1, nil, nil) } }

    /// 排在 `run` 那一段里的 `row` 从内容的哪起；正在说的那句两样都没有
    func top(of row: UUID?, in run: UUID?) -> CGFloat? { state.withLock { $0.top(of: row, in: run) } }

    /// `group` 那一组作品摆在 `row` 那一条里、从它的上沿往下 `top`（`WorkStand`）
    func shows(_ group: UUID, _ works: [UUID], in row: UUID?, top: CGFloat, height: CGFloat) { state.withLock { $0.works[group] = (works, row, top, height) } }

    func drops(_ group: UUID) { state.withLock { $0.works[group] = nil } }

    /// `row` 里的那份作品整个在眼前的上面
    func passed(_ work: UUID, in row: UUID?) -> Bool { state.withLock { state in state.spot(of: work, in: row).map { $0.top + $0.height <= state.top } ?? false } }

    /// 要去的那一处在内容里的位置；还没真排出来的没有。
    func spot(of target: ChatFollow.Target) -> (top: CGFloat, height: CGFloat)? {
        state.withLock { state in
            state.span(of: target.id).map { row in target.work.flatMap { state.spot(of: $0, in: target.id) } ?? row }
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
    /// 一条都没量过时没得估（`nil`），只能真排。正在读的那一条在里面的也是：别处来了、挪了一条，它可能刚划进这一段，换成空白就认不出它在哪，画面跟着它原来那一段走。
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
                if let row = state.mark?.row, run.rows.contains(row.id) { return nil }
                if let segment = state.segments[run.id], segment.ids == run.rows, let height = segment.height { return height }
                return sum.unknown == 0 ? sum.height : average.map { sum.height + $0 * CGFloat(sum.unknown) }
            }
        }
    }

    var place: CGFloat { state.withLock(\.place) }

    func edge(_ y: CGFloat) -> Edge { state.withLock { $0.edge(y) } }

    /// 没跟着最新，停在他翻到的地方
    var keeping: Bool { state.withLock(\.keeping) }

    /// 不跟了，这就算，不等下一次排版
    func keeps() { state.withLock { $0.keeping = true } }

    /// 他去了内容的 `y`，按最近一次排版算的：在这之前攒着的挪动不再算他的。`row`：冲着哪条去的
    func put(_ y: CGFloat, for row: UUID? = nil) {
        state.withLock { state in
            (state.place, state.newest, state.pending, state.seen, state.aim, state.held) = (y, y, 0, state.layout, row.map { ($0, 0) }, false)
            state.remark()
        }
    }

    /// 他自己滚到了 `y`，或在那里按住了。不是他滚的（`drifts`：改窗口大小时平台自己挪的），还看着留白就接着等回答
    func scrolled(to y: CGFloat, drifts: Bool = false) {
        state.withLock { state in
            state.settle()
            if !drifts || state.bares(y) { state.mark = nil }
            (state.place, state.aim, state.held) = (y, nil, true)
            state.remark()
        }
    }

    /// 停在 `read` 时离他该在的那一处还差多少，没取走的（`take`）不算。跟着最新、他没动手的没有；不到一点的是平台对齐到像素差的
    func owed(at read: CGFloat) -> CGFloat { state.withLock { $0.keeping || $0.held ? ($0.place - read).rounded() : 0 } }

    /// 他松手了
    func released() { state.withLock { $0.held = false } }

    func shift(from read: CGFloat) -> CGFloat { state.withLock { $0.shift(from: read) } }

    /// 正在读的那一处挪了多少（取走就清掉），他该在哪跟着挪。`keeps`：滚动区要跟过去；停在最新处时不跟，它就是上面长出、收走的那一截，不算末尾的。
    /// 按此刻攒下的取，不按某次读数报的——两次读数可能报着同一段挪动、各调一次 action，按读数取就跟了两遍。`gone`：正在读的那一处没了。
    /// `unveiled`：正在出的字匀着多露了多少。
    func take() -> (moved: CGFloat, keeps: Bool, gone: Bool, unveiled: CGFloat) {
        state.withLock { state in
            let moved = state.pending, gone = state.gone, unveiled = state.unveiling
            (state.pending, state.gone, state.unveiling) = (0, false, 0)
            // 上面不够滚的挪到头为止
            state.place = max(state.place + moved, state.highest)
            let pushed = state.last.flatMap { last in state.span(of: last.row).map { $0.top - last.top - moved } } ?? 0
            state.pushed = unveiled > 0 ? max(unveiled, pushed) : pushed
            state.last = state.runs.last.flatMap { state.segments[$0.id]?.rows.last }.flatMap { row in state.span(of: row.id).map { (row.id, $0.top) } }
            return (moved, state.keeping, gone, unveiled)
        }
    }

    /// 上次取走时对话最末那一块紧挨着的，当场往下挪了多少：排在最后的那一条被它上面长出来的推下去的（收走的是负的），或它自己正在出的字多露的
    var pushed: CGFloat { state.withLock(\.pushed) }

    /// 他最多在 `end`：内容收短了、可见区变高了，底下没有原处可留的停到底，从那里重新认
    func ends(at end: CGFloat) {
        state.withLock { state in
            guard state.place - end > 1 else { return state.place = min(state.place, end) }
            if state.bares(end) { state.mark = nil }
            state.place = end
            state.remark()
        }
    }

    /// 跟着最新的放回了 `y`。攒着的挪动还没取走，不动它
    func returned(to y: CGFloat) { state.withLock { ($0.place, $0.held) = (y, false) } }

    func track(read: CGFloat, height: CGFloat, bottom: CGFloat, newest: CGFloat, keeping: Bool) -> Tracked {
        state.withLock { state in
            state.keeping = keeping
            state.settle()
            if let ends = state.hold?.ends, ends != state.layout { state.hold = nil }
            (state.height, state.highest, state.newest) = (height, min(read, 0, bottom), newest)
            state.remark()
            let shift = state.shift(from: read)
            return Tracked(
                shift: shift, layout: shift == 0 ? 0 : state.layout, onScreen: state.onScreen, edge: state.edge(state.top), waits: keeping && state.waits,
                unveiled: state.unveiled)
        }
    }
}
