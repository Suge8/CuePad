import Synchronization
import SwiftUI

/// 正在读的那一条：排版把读到的那一处挪了，就报出挪了多少，滚动区当场把可见区跟过去，正在读的不动。
/// 只按挪了多少补，不按记下时可见区在哪：读数常常把用户这一下滚动与排版的变化一起报上来，按位置补就把用户的滚动也退回去了。
/// 否决的方案：滚动位置按滚动目标认（`scrollPosition` 加 `scrollTargetLayout`）只保证那一段"还看得见"，段有几屏高，改宽时正在读的照样被推走；
/// 懒加载栈会保持最上面那条可见的视图，但它的总高与偏移按估计推，底部锚定会落在内容外（`ChatScroll` 头注释）；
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
        var above: UUID?
    }

    private struct Mark {
        let run: Span
        let row: Span?
        let point: CGFloat
        let width: CGFloat
    }

    /// 他刚点开、收起了一块钮在底边的（`rises`）：这一小会儿留在原处的不是正在读的那一处，是钮底下的
    private struct Hold {
        /// 它那一条；`nil`：在跑的那一轮，在对话最末
        let row: UUID?
        /// 那一条后面的各条
        let after: [UUID]
        var until = Self.soon
        /// 钮底下的在内容的哪，按先后认：它那一条的下沿；那一条没了（送达后换成落库的那条），后面头一条还在的；都没有，在跑的那一轮从哪起
        var edges: [CGFloat?] = []

        var foot: CGFloat { edges.lazy.compactMap(\.self).first ?? -.infinity }
        static var soon: ContinuousClock.Instant { .now + .seconds(Motion.Glide.duration) }
    }

    private struct Segment {
        var ids: [UUID] = []
        var rows: [Span] = []
        var height: CGFloat?
    }

    private struct State {
        var asked: CGFloat?
        var runs: [Span] = []
        /// 各段之后还有在跑的那一轮，连它一起到哪
        var end: CGFloat = 0
        var real: Set<UUID> = []
        var segments: [UUID: Segment] = [:]
        /// 各条在它那段里占的高（到下一条的上沿；段里最后一条是它自己的高），按最近一次真排记。
        var extents: [UUID: CGFloat] = [:]
        var width: CGFloat = 0
        var layout = 0
        var seen = 0
        var mark: Mark?
        var hold: Hold?
        /// 他去过别处几趟
        var trips = 0
        /// 上次读数时露着的多高，往上最多滚到哪
        var height: CGFloat = 0
        var highest: CGFloat = 0
        /// 读到的那一处在内容里挪了、还没取走的（`take`）：一次更新里接连排几次版（拖窗口边）时读数 action 只拿到最后一次读数，各次的挪动攒在这里。
        var pending: CGFloat = 0
        /// 折叠的下沿挪了、还没取走的。不取整：钮和它底下的该纹丝不动，一步差半点就看得出在抖
        var risen: CGFloat = 0
        /// 可见区跟着读到的那一处走，还是停在最新处。换了一种，攒着的作废。
        var keeping = false
        /// 已经取走挪了、读数里还没反映出来的：系统一次更新里常把几次几何变化按同一份快照先后报上来，挪完之后到的那次读数还是挪之前的偏移，
        /// 按它认的话正在读的那一处就认错了（之后每次都按错的补）、越线也按没挪的位置报（贴底被误触发）。偏移变了就是反映出来了。
        var inFlight: CGFloat = 0
        /// 平台把位置对齐到像素，没挪到的零头。记着，下一次从该在的地方算起：折叠一步步开合时每步丢一点的话，走完就差出大半点，刚离开最新处的又算贴着了
        var owing: CGFloat = 0
        var lastRead = CGFloat.nan
        /// 他该在哪：读数里的，连同还没反映出来的
        var place: CGFloat { lastRead + owing + inFlight }
        /// 跟过去之后露着的从哪起
        var top: CGFloat { keeping ? max(place + risen + pending, highest) : lastRead }
        var eased = false
    }

    /// 上沿只被盖住这么一点的那条还算看得见：往它跳只挪一小步，像没点着。
    private let begins: CGFloat = 44

    private let state = Mutex(State())

    func laid(runs: [Span], real: Set<UUID>, to end: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        state.withLock { state in
            for run in runs where real.contains(run.id) { state.segments[run.id, default: Segment()].height = run.height }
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

    var laidRuns: Set<UUID> { state.withLock { Set($0.runs.lazy.map(\.id)) } }

    /// 那一条排没排过
    func laid(_ row: UUID) -> Bool { state.withLock { $0.extents[row] != nil } }

    /// 等他定的那一句在内容里的哪（`AskMark`）
    func asks(at y: CGFloat?) { state.withLock { $0.asked = y } }

    /// 内容这次变高变矮带不带动画：带着的（点开一块、细节晚到）系统一帧帧挪，不带的（新到的、收走的）一下挪完
    var eased: Bool { state.withLock(\.eased) }

    func eases(_ eased: Bool) { state.withLock { $0.eased = eased } }

    /// 钮在底边的折叠（`RisingFold`）要变高变矮一步：一小会儿里留在原处的是钮底下的（`Hold`），不是正在读的那一处。`row`：它在哪一条里。
    /// 每走一步说一次，在量高时说：量在摆之前，记着的还是变之前的位置。几块一起开合按最低的那块，不在眼前的不算。
    /// 管一小会儿、到点自己过期，不等谁来报走完：走到一半它就没了（气泡送达后换了身份、改宽后不用折了）、同一轮里别的先排了一次，都还按它；也没有卡住不放的时候。
    /// `trips`：这一趟开合起步时他去过别处几趟，由它自己带着（起步那一下还没有，返回给它）；开合到一半他又去了别处，就不再听它的。
    /// 否决的方案：报这一步高了多少，加到正在读的挪了多少上。它在正在读的上面时那里已经算过一遍，途中改宽重新折行又分不清哪些是开合长的。
    func rises(in row: UUID?, since trips: Int?) -> Int {
        state.withLock { state in
            let trips = trips ?? state.trips
            guard trips == state.trips else { return trips }
            Self.settle(&state)
            guard let mine = Self.held(Hold(row: row, after: Self.rows(after: row, in: state)), in: state) else { return trips }
            let other = state.hold.flatMap { Self.held($0, in: state) } ?? mine
            state.hold = other.foot > mine.foot ? other : mine
            state.hold?.until = Hold.soon
            return trips
        }
    }

    /// 他去了别处（`ContentLift.travel`），或又点了一块朝下长的（`Fold`）
    func leaves() { state.withLock { ($0.trips, $0.hold) = ($0.trips + 1, nil) } }

    /// 要去的那一处在内容里的位置；还没真排出来的没有。
    func spot(of target: ChatFollow.Target) -> (top: CGFloat, height: CGFloat)? {
        state.withLock { state in target.landing == .ask ? state.asked.map { ($0, 0) } : Self.span(of: target.id, in: state) }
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

    /// 正在读的那一处挪了多少，连同折叠朝上长的（取走就清掉）。`follows`：滚动区要跟过去；停在最新处时不跟，它就是上面长出、收走的那一截，不算末尾的。
    /// 按此刻攒下的取，不按某次读数报的——两次读数可能报着同一段挪动、各调一次 action，按读数取就跟了两遍。
    /// 先取再挪，挪动当场带来的那次读数才按挪好的位置认。`from`：挪之前可见区的上沿在内容的哪。
    /// 按整点取、剩下的不超过半点留着（`whole`，半点取偶，取成 0）：半点按四舍五入取成 1，剩 -0.5 又取成 -1，可见区一个像素来回挪、每挪一次再报一次读数，iPad 上主线程卡死。
    func take() -> (moved: CGFloat, from: CGFloat, follows: Bool) {
        state.withLock { state in
            let whole = Self.whole(state.pending), moved = whole + state.risen, from = state.place
            state.pending -= whole
            state.risen = 0
            // 上面不够滚的挪到头为止：多记的那截读数里永远反映不出来，在不在屏上就一直按偏了的位置认，屏上露出离屏的空白
            if state.keeping { state.inFlight = max(state.inFlight + moved, state.highest - state.lastRead) }
            return (moved, from, state.keeping)
        }
    }

    func track(read: CGFloat, height: CGFloat, newest: CGFloat, keeping: Bool) -> Tracked {
        state.withLock { state in
            if keeping != state.keeping { (state.pending, state.risen, state.inFlight, state.owing) = (0, 0, 0, 0) }
            state.keeping = keeping
            Self.settle(&state)
            if read != state.lastRead {
                let was = state.place, landed = state.inFlight != 0 && abs(read - was) < 1
                // 内容变矮，他原来在的地方越过了新的底、跟上挪的那截又够得着，读数却停在新的底：平台抢先裁到底的（有辅助功能客户端连着时），不是他滚的
                let cut = was > newest && was + state.risen + state.pending <= newest + 1 && abs(read - newest) <= 1
                state.owing = landed ? was - read : 0
                state.inFlight = cut && !landed ? was - read : 0
                state.lastRead = read
            }
            (state.height, state.highest) = (height, min(read, 0, newest))
            Self.mark(&state)
            let top = state.top, shift = keeping ? max(state.inFlight + state.risen + Self.whole(state.pending), state.highest - read) : 0
            return Tracked(
                shift: shift, layout: shift == 0 ? 0 : state.layout, onScreen: Self.onScreen(top, height, state), above: Self.begun(above: top - begins, in: state))
        }
    }

    /// 留在原处的那一处到最近一次排版挪了多少，攒着等取走
    private static func settle(_ state: inout State) {
        guard state.layout != state.seen else { return }
        state.seen = state.layout
        let held = state.hold.flatMap { hold in
            hold.until > .now ? zip(hold.edges, edges(of: hold, in: state)).lazy.compactMap { was, now in was.flatMap { was in now.map { $0 - was } } }.first : nil
        }
        if let held {
            state.risen += held
        } else if let mark = state.mark, let now = locate(mark, in: state) {
            state.pending += now - mark.run.top - mark.point
        }
        mark(&state)
    }

    /// 记下留在原处的那一处此刻在哪
    private static func mark(_ state: inout State) {
        state.mark = mark(at: state.top, height: state.height, in: state)
        state.hold = state.hold.flatMap { held($0, in: state) }
    }

    /// 钮底下的此刻在哪；过期了、不在眼前了就不再算
    private static func held(_ hold: Hold, in state: State) -> Hold? {
        var hold = hold
        hold.edges = edges(of: hold, in: state)
        let from = span(of: hold.row, in: state)?.top ?? hold.foot
        return hold.until > .now && hold.foot > state.top && from < state.top + state.height ? hold : nil
    }

    private static func edges(of hold: Hold, in state: State) -> [CGFloat?] {
        [span(of: hold.row, in: state).map { $0.top + $0.height }] + hold.after.map { span(of: $0, in: state)?.top } + [state.runs.last.map { $0.top + $0.height }]
    }

    private static func rows(after row: UUID?, in state: State) -> [UUID] {
        guard let row else { return [] }
        let rows = state.runs.filter { state.real.contains($0.id) }.flatMap { state.segments[$0.id]?.rows ?? [] }
        return rows.drop { $0.id != row }.dropFirst().map(\.id)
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

    private static func whole(_ distance: CGFloat) -> CGFloat { distance.rounded(.toNearestOrEven) }

    private static func onScreen(_ top: CGFloat, _ height: CGFloat, _ state: State) -> Set<UUID> {
        Set(state.runs.lazy.filter { $0.top < top + height && $0.top + $0.height > top }.map(\.id))
    }

    private static func begun(above y: CGFloat, in state: State) -> UUID? {
        guard let run = state.runs.last(where: { $0.top < y }) else { return nil }
        guard state.real.contains(run.id), let rows = state.segments[run.id]?.rows else { return run.id }
        return rows.last { run.top + $0.top < y }?.id ?? run.id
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
            return run.top + row.top + scaled(mark.point - old.top, from: old.height, to: row.height)
        }
        return state.runs.first { $0.id == mark.run.id }.map { run in run.top + scaled(mark.point, from: mark.run.height, to: run.height) }
    }
}
