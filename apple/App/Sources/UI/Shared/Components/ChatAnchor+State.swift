import SwiftUI

nonisolated extension ChatAnchor {
    /// 记着的那一处：在内容的哪，在哪一段、哪一条里，离那一段的上沿多远
    struct Mark {
        let place: CGFloat
        let run: Span
        let row: Span?
        let point: CGFloat
        let width: CGFloat
        /// 过了最后一条的（看着正在说的那句、留白）：它是哪条，离它的上沿多远
        var last: (row: UUID, gap: CGFloat)?
        /// 看着的是正在说的那句
        var speaking = false
        /// 那句落进对话，是 `after` 那一条之后说完的头一段，从那句的上沿接着认。撤掉了、还没落下来的等着：那句原来从 `row` 的上沿往下 `depth` 起
        var lands: (after: UUID?, row: UUID?, depth: CGFloat)?
    }

    /// 钮在底边的折叠正开合着（`rises`）：留在原处的不是正在读的那一处，是钮底下的
    struct Hold {
        /// 它那一条；`nil`：对话最末那一块
        let row: UUID?
        /// 那一条的下沿在内容的哪
        var foot: CGFloat
        /// 最后一步是排到第几次时说的：再排过一次就交还
        let ends: Int?
        /// 走到一半不用折了（改宽后一行放得下），没人来说走完：过一小会儿作罢
        let until = ContinuousClock.now + .seconds(Motion.Glide.duration)
    }

    struct Segment {
        var ids: [UUID] = []
        var rows: [Span] = []
        var height: CGFloat?
    }

    /// 最近一次排版摆成什么样，他看着哪一处。只在 `ChatAnchor` 的锁里用
    struct State {
        var runs: [Span] = []
        /// 各段之后是对话最末那一块：从哪起，连它一起到哪，摆没摆着正在说的那句（`ChatSpeaking`；没有时那里只是留白）
        var live: CGFloat = 0
        var end: CGFloat = 0
        var speaking = false
        /// 摆着的各组作品（按画它的视图）在哪一条里、从那一条的上沿往下多远
        var works: [UUID: (works: [UUID], row: UUID?, top: CGFloat, height: CGFloat)] = [:]
        var real: Set<UUID> = []
        var segments: [UUID: Segment] = [:]
        /// 各条在它那段里占的高（到下一条的上沿；段里最后一条是它自己的高），按最近一次真排记。
        var extents: [UUID: CGFloat] = [:]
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
        /// 正在出的字一帧帧匀着多露的、还没取走的，与总共露过多少
        var unveiling: CGFloat = 0
        var unveiled: CGFloat = 0
        /// 正在读的那一处没了（那一条撤走了，或收得比那一处还短），没有原处可留
        var gone = false
        /// 可见区跟着读到的那一处走，还是停在最新处
        var keeping = false
        /// 他手搭着：跟着最新的也先停在他手底下，松开才过去
        var held = false
        /// 停在最新处时露着的从哪起
        var newest: CGFloat = 0
        /// 上次取走（`take`）时最后那一条从哪起，与它被推下去了多少
        var last: (row: UUID, top: CGFloat)?
        var pushed: CGFloat = 0
        /// 跟过去之后露着的从哪起。跟着最新的按马上要停的那一处认，不按读数：放过去之前的那次读数里，那里还是别的几条
        var top: CGFloat { keeping || held ? max(place + pending, highest) : newest }
        var eased = false

        /// 可见区在 `read`，离该在的那一处还差多少。不到一点的是平台对齐到像素差的
        func shift(from read: CGFloat) -> CGFloat { keeping || held ? (top - read).rounded(.toNearestOrEven) : 0 }

        /// 留在原处的那一处到最近一次排版挪了多少，攒着等取走
        mutating func settle() {
            guard layout != seen else { return }
            seen = layout
            if let hold, hold.until > .now, let now = span(of: hold.row) {
                pending += now.top + now.height - hold.foot
            } else if let aim, let now = span(of: aim.row) {
                pending += now.top - aim.top
            } else if let mark {
                if let now = locate(mark) { pending += now - mark.place }
                if let row = mark.row, let place = span(of: row.id) {
                    // 一长串动静收成一行：读到第一千点的地方，那一条只剩三十五点。当成没挪过的话，矮掉的全算末尾收走的，底下垫出几屏空白，整段被顶出屏幕
                    if width == mark.width, mark.point - row.top > place.height { gone = true }
                } else if mark.row != nil {
                    gone = true
                }
            }
            remark()
        }

        /// 他看着的正在说的那句撤掉了，还没落进对话：原处等着，到了接着认
        var waits: Bool { !speaking && mark?.lands.map { said(after: $0.after) == nil } == true }

        /// 停在 `y` 的话，等着的那句上面的又露出来了：照它们认，不等了。
        /// 只在他的位置真变了时问，不在每次重新记时问：撤掉的那一刻留白还没定，跟着最新的那一瞬算出来就停在上面那些条里
        func bares(_ y: CGFloat) -> Bool { mark?.lands?.row.flatMap { span(of: $0) }.map { $0.top + $0.height > y } == true }

        /// 记下留在原处的那一处此刻在哪
        mutating func remark() {
            let lands = waits ? mark?.lands : nil
            mark = lands.map { tailed(at: top, lands: $0) } ?? mark(at: top)
            aim = aim.flatMap { aim in span(of: aim.row).map { (aim.row, $0.top) } }
            if let hold, hold.until > .now, let foot = foot(of: hold.row) { self.hold?.foot = foot } else { hold = nil }
        }

        /// 那一条的下沿在内容的哪；不在眼前的没有
        func foot(of row: UUID?) -> CGFloat? {
            guard let span = span(of: row), span.top + span.height > top, span.top < top + height else { return nil }
            return span.top + span.height
        }

        /// 那一条在内容里从哪起、多高，还没真排出来的没有；`nil`：对话最末那一块
        func span(of row: UUID?) -> (top: CGFloat, height: CGFloat)? {
            guard let row else { return (live, end - live) }
            return self.row(row).map { ($0.top, $0.height) }
        }

        func row(_ id: UUID) -> Span? {
            for run in runs where real.contains(run.id) {
                if var row = segments[run.id]?.rows.first(where: { $0.id == id }) {
                    row.top += run.top
                    return row
                }
            }
            return nil
        }

        /// 只在它此刻排着的那一段里认：一段从中间拆成两段时，旧的那段可能还没重排，里面记着的是它先前的位置
        func top(of row: UUID?, in run: UUID?) -> CGFloat? {
            guard let row, let run else { return live }
            return runs.first { $0.id == run }.flatMap { run in segments[run.id]?.rows.first { $0.id == row }.map { run.top + $0.top } }
        }

        /// `row` 里的那份作品在内容的哪；一段话里写了两处的认头一处
        func spot(of work: UUID, in row: UUID?) -> (top: CGFloat, height: CGFloat)? {
            let shown = works.values.filter { $0.row == row && $0.works.contains(work) }.min { $0.top < $1.top }
            return shown.flatMap { shown in span(of: row).map { ($0.top + shown.top, shown.height) } }
        }

        var onScreen: Set<UUID> { Set(runs.lazy.filter { $0.top < top + height && $0.top + $0.height > top }.map(\.id)) }

        /// 上沿只被盖住这么一点的那条还算看得见：往它跳只挪一小步，像没点着。
        private static let begins: CGFloat = 44

        /// 认还没过去的头一条，不认过去了的最后一条：那条可能在离屏的空白里，只知道是哪一段，从段头往上找就跳过了好几条
        func edge(_ y: CGFloat) -> Edge {
            let line = y - Self.begins
            for run in runs where run.top + run.height > line {
                guard real.contains(run.id), let rows = segments[run.id]?.rows else {
                    if run.top >= line { return .before(run.id) } else { continue }
                }
                if let row = rows.first(where: { run.top + $0.top >= line }) { return .before(row.id) }
            }
            return runs.isEmpty ? .unlaid : .end
        }

        private static let tailID = UUID()
        /// 对话最末那一块，当一段来认
        private var tail: Span { Span(id: Self.tailID, top: live, height: end - live) }

        /// 看着对话最末那一块。没有正在说的可认时，认它上面的最后一条：再上面的会变高变矮（离屏的空白换成真的、图晚到），跟着走；新来的排在它底下，填进留白
        private func tailed(at top: CGFloat, lands: (after: UUID?, row: UUID?, depth: CGFloat)? = nil) -> Mark {
            let last = runs.last.flatMap { segments[$0.id]?.rows.last }.flatMap { row in span(of: row.id).map { (row: row.id, top: $0.top) } }, speaking = speaking && top < end
            let lands = lands ?? (speaking ? (said, last?.row, live - (last?.top ?? live)) : nil)
            let start = lands.flatMap { lands in lands.row.flatMap { span(of: $0) }.map { $0.top + lands.depth } } ?? live
            return Mark(place: top, run: tail, row: nil, point: top - start, width: width, last: last.map { ($0.row, top - $0.top) }, speaking: speaking, lands: lands)
        }

        private func mark(at top: CGFloat) -> Mark {
            guard let index = runs.firstIndex(where: { $0.top + $0.height > top }) else { return tailed(at: top) }
            let run = real.contains(runs[index].id) ? runs[index] : runs[index...].first { real.contains($0.id) && $0.top < top + height } ?? runs[index]
            let inside = top - run.top
            let row = real.contains(run.id) ? segments[run.id]?.rows.first { $0.top + $0.height > inside } : nil
            return Mark(place: top, run: run, row: row, point: inside, width: width)
        }

        private func locate(_ mark: Mark) -> CGFloat? {
            func scaled(_ offset: CGFloat, from old: CGFloat, to new: CGFloat) -> CGFloat {
                width != mark.width && offset > 0 && old > 0 ? offset * new / old : offset
            }
            if let old = mark.row, let run = runs.first(where: { segments[$0.id]?.ids.contains(old.id) == true }),
               let row = segments[run.id]?.rows.first(where: { $0.id == old.id }) {
                return run.top + row.top + min(scaled(mark.point - old.top, from: old.height, to: row.height), row.height)
            }
            if mark.run.id == Self.tailID {
                // 看着的是正在说的那句，它落进了对话：接着认那一段。它不一定排在最后：还没送达的、刚做完的在它下面
                if let lands = mark.lands, let said = said(after: lands.after) { return said + mark.point }
                guard mark.speaking, speaking else { return mark.last.flatMap { last in span(of: last.row).map { $0.top + last.gap } } }
            }
            return (runs + [tail]).first { $0.id == mark.run.id }.map { run in run.top + scaled(mark.point, from: mark.run.height, to: run.height) }
        }

        /// 末尾连着真排着的各条里说完的最后一段，一段都没有就是那里的头一条：正在说的那句落下来在它之后。
        /// 再上面没排过的段里有没有不知道，不能等它露出来才见着、当成刚说完的
        private var said: UUID? {
            var first: UUID?
            for run in runs.reversed() {
                guard real.contains(run.id), let rows = segments[run.id]?.rows else { break }
                if let said = rows.last(where: { $0.lead != nil }) { return said.id }
                first = rows.first?.id ?? first
            }
            return first
        }

        /// `row` 之后说完的头一段；它已经掉出窗口的，眼前的都在它之后。
        private func said(after row: UUID?) -> CGFloat? {
            let rows = runs.flatMap { run in segments[run.id]?.rows.map { (row: $0, top: run.top + $0.top) } ?? [] }
            return rows.dropFirst(rows.firstIndex { $0.row.id == row }.map { $0 + 1 } ?? 0).first { $0.row.lead != nil }?.top
        }
    }
}
