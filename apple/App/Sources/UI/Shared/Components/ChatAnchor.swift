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

    /// 内容变了时留在原处的是哪：平时是正在读的那一处；钮在底边的折叠每走一步，是它那一条的下沿（`rises`）
    private enum Mark {
        case read(Read)
        case foot(of: UUID?, at: CGFloat)
    }

    private struct Read {
        let run: Span
        let row: Span?
        let point: CGFloat
        let width: CGFloat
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
        /// 他去过别处几趟
        var trips = 0
        /// 上次读数时露着的从哪起、多高，往上最多滚到哪
        var top: CGFloat = 0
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
        var lastRead = CGFloat.nan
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

    /// 等他定的那一句在内容里的哪（`AskMark`）
    func asks(at y: CGFloat?) { state.withLock { $0.asked = y } }

    /// 内容这次变高变矮带不带动画：带着的（点开一块、细节晚到）系统一帧帧挪，不带的（新到的、收走的）一下挪完
    var eased: Bool { state.withLock(\.eased) }

    func eases(_ eased: Bool) { state.withLock { $0.eased = eased } }

    /// 钮在底边的折叠（`RisingFold`）要变高变矮一步：这一步留在原处的换成它那一条（`row`；没有的在对话最末，是在跑的那一轮）的下沿，钮和底下的都不动。
    /// 量高时说，量在摆之前，记着的还是变之前的位置。只管这一步，下次读数起又是正在读的那一处；几块一起开合按最低的那块，不在眼前的不算。
    /// `trips`：这一趟开合起步时他去过别处几趟，由它自己带着（起步那一下还没有，返回给它）；开合到一半他又去了别处，就不再听它的。
    /// 否决的方案：报这一步高了多少，加到正在读的挪了多少上。它在正在读的上面时那里已经算过一遍，途中改宽重新折行又分不清哪些是开合长的。
    func rises(in row: UUID?, since trips: Int?) -> Int {
        state.withLock { state in
            let trips = trips ?? state.trips
            guard trips == state.trips, let span = Self.span(of: row, in: state) else { return trips }
            let foot = span.top + span.height
            var lowest = state.top
            if case .foot(_, let other) = state.mark { lowest = max(lowest, other) }
            if foot > lowest, span.top < state.top + state.height {
                Self.settle(&state)
                state.mark = .foot(of: row, at: foot)
            }
            return trips
        }
    }

    /// 他去了别处（`ContentLift.travel`）
    func leaves() { state.withLock { $0.trips += 1 } }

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
            let whole = Self.whole(state.pending), moved = whole + state.risen, from = state.lastRead + state.inFlight
            state.pending -= whole
            state.risen = 0
            // 上面不够滚的挪到头为止：多记的那截读数里永远反映不出来，在不在屏上就一直按偏了的位置认，屏上露出离屏的空白
            if state.keeping { state.inFlight = max(state.inFlight + moved, state.highest - state.lastRead) }
            return (moved, from, state.keeping)
        }
    }

    func track(read: CGFloat, height: CGFloat, newest: CGFloat, keeping: Bool) -> Tracked {
        state.withLock { state in
            if keeping != state.keeping { (state.pending, state.risen, state.inFlight) = (0, 0, 0) }
            state.keeping = keeping
            Self.settle(&state)
            if read != state.lastRead {
                // 内容变矮，他原来在的地方越过了新的底、跟上挪的那截又够得着，读数却停在新的底：平台抢先裁到底的（有辅助功能客户端连着时），不是他滚的
                let was = state.lastRead + state.inFlight, reaches = was + state.risen + state.pending <= newest + 1
                state.inFlight = was > newest && reaches && abs(read - newest) <= 1 ? was - read : 0
                state.lastRead = read
            }
            let highest = min(read, 0, newest), ahead = state.inFlight + state.risen
            let top = keeping ? max(read + ahead + state.pending, highest) : read
            let shift = keeping ? max(ahead + Self.whole(state.pending), highest - read) : 0
            (state.top, state.height, state.highest) = (top, height, highest)
            state.mark = Self.read(at: top, height: height, in: state).map(Mark.read)
            return Tracked(
                shift: shift, layout: shift == 0 ? 0 : state.layout, onScreen: Self.onScreen(top, height, state), above: Self.begun(above: top - begins, in: state))
        }
    }

    /// 留在原处的那一处到最近一次排版挪了多少，攒着等取走
    private static func settle(_ state: inout State) {
        guard state.layout != state.seen else { return }
        state.seen = state.layout
        switch state.mark {
        case .read(let mark): if let now = locate(mark, in: state) { state.pending += now - mark.run.top - mark.point }
        case .foot(let row, let foot): if let now = span(of: row, in: state) { state.risen += now.top + now.height - foot }
        case nil: break
        }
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

    private static func read(at top: CGFloat, height: CGFloat, in state: State) -> Read? {
        guard let index = state.runs.firstIndex(where: { $0.top + $0.height > top }) else { return nil }
        let run = state.real.contains(state.runs[index].id)
            ? state.runs[index] : state.runs[index...].first { state.real.contains($0.id) && $0.top < top + height } ?? state.runs[index]
        let inside = top - run.top
        let row = state.real.contains(run.id) ? state.segments[run.id]?.rows.first { $0.top + $0.height > inside } : nil
        return Read(run: run, row: row, point: inside, width: state.width)
    }

    private static func locate(_ mark: Read, in state: State) -> CGFloat? {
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

struct ChatStack<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.chatAnchor) private var anchor

    var body: some View {
        RecordingStack(spacing: spacing, laid: { [anchor] placed, width in
            var runs: [ChatAnchor.Span] = [], real: Set<UUID> = []
            for (subview, top, height) in placed {
                guard let tag = subview[ChatRun.self] else { continue }
                runs.append(ChatAnchor.Span(id: tag.id, top: top, height: height))
                if tag.real { real.insert(tag.id) }
            }
            anchor?.laid(runs: runs, real: real, to: placed.last.map { $0.top + $0.height } ?? 0, width: width)
        }) {
            content
        }
    }
}

struct ChatRows<Item, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, UUID>
    let spacing: CGFloat
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.chatAnchor) private var anchor
    @Environment(\.chatRun) private var run

    init(_ items: [Item], id: KeyPath<Item, UUID>, spacing: CGFloat, @ViewBuilder row: @escaping (Item) -> Row) {
        (self.items, self.id, self.spacing, self.row) = (items, id, spacing, row)
    }

    var body: some View {
        RecordingStack(spacing: spacing, laid: { [ids = items.map { $0[keyPath: id] }, anchor, run] placed, width in
            guard let run else { return }
            anchor?.laid(rows: zip(ids, placed).map { ChatAnchor.Span(id: $0, top: $1.top, height: $1.height) }, of: ids, in: run, width: width)
        }) {
            ForEach(items, id: id) { row($0).environment(\.chatRow, $0[keyPath: id]) }
        }
    }
}

private struct RecordingStack: Layout {
    let spacing: CGFloat
    let laid: @Sendable (_ placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)], _ width: CGFloat) -> Void

    typealias Measured = (width: CGFloat?, heights: [CGFloat])

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) -> CGSize {
        let heights = heights(proposal.width, subviews, &cache)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? subviews.map { $0.sizeThatFits(proposal).width }.max() ?? 0
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Measured) {
        var y: CGFloat = 0, placed: [(subview: LayoutSubview, top: CGFloat, height: CGFloat)] = []
        let proposal = ProposedViewSize(width: bounds.width, height: nil)
        for (subview, height) in zip(subviews, heights(bounds.width, subviews, &cache)) {
            // 摆时提的尺寸与量时（`heights`）同一个：换成量出的高再提，是一个没量过的提议，每一条（连长段文字）都要再排一遍
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading, proposal: proposal)
            placed.append((subview, y, height))
            y += height + spacing
        }
        laid(placed, bounds.width)
    }

    func makeCache(subviews: Subviews) -> Measured { (nil, []) }

    func updateCache(_ cache: inout Measured, subviews: Subviews) { cache = (nil, []) }

    private func heights(_ width: CGFloat?, _ subviews: Subviews, _ cache: inout Measured) -> [CGFloat] {
        if cache.heights.count != subviews.count || cache.width != width {
            cache = (width, subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height })
        }
        return cache.heights
    }
}

nonisolated struct ChatRun: LayoutValueKey, Equatable {
    let id: UUID
    let real: Bool

    static let defaultValue: ChatRun? = nil
}

extension EnvironmentValues {
    @Entry var chatAnchor: ChatAnchor?
    /// 排着的这几条是哪一段（`ChatSegments`）
    @Entry var chatRun: UUID?
    /// 排着的是哪一条（`ChatRows`）
    @Entry var chatRow: UUID?
    @Entry var chatOnScreen: Set<UUID> = []
}
