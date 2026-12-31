import SwiftUI

nonisolated extension ChatAnchor {
    /// 记着的那一处：在哪一段、哪一条里，离那一段的上沿多远
    struct Mark {
        let run: Span
        let row: Span?
        let point: CGFloat
        let width: CGFloat
        /// 在跑的那一轮里的：是哪一轮（撤掉了、在等它的回答的没有），此前说完的最后一条回答是哪条
        var round: String?
        var answered: UUID?
    }

    /// 钮在底边的折叠正开合着（`rises`）：留在原处的不是正在读的那一处，是钮底下的
    struct Hold {
        /// 它那一条；`nil`：在跑的那一轮，在对话最末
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
        /// 各段之后是对话最末那一块：从哪起，连它一起到哪，是在跑的哪一轮（`ChatRound`；歇着时没有，那里只是留白）
        var live: CGFloat = 0
        var end: CGFloat = 0
        var round: String?
        /// 在跑的那一轮最新说的那段，从那一轮的上沿往下多远
        var spoken: (id: UUID, top: CGFloat)?
        /// 摆着的各组作品（按画它的视图）在哪一条里、从那一条的上沿往下多远
        var works: [UUID: (works: [UUID], row: UUID?, top: CGFloat, height: CGFloat)] = [:]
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
        /// 他手搭着：跟着最新的也先停在他手底下，松开才过去
        var held = false
        /// 停在最新处时露着的从哪起
        var newest: CGFloat = 0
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
                if let now = locate(mark) { pending += now - mark.run.top - mark.point }
                if let row = mark.row, let place = span(of: row.id) {
                    // 一长串动静收成一行：读到第一千点的地方，那一条只剩三十五点。当成没挪过的话，矮掉的全算末尾收走的，底下垫出几屏空白，整段被顶出屏幕
                    if width == mark.width, mark.point - row.top > place.height { gone = true }
                } else if mark.row != nil {
                    gone = true
                }
            }
            remark()
        }

        /// 他看着的那一轮撤掉了，回答还没到（手机上两样分头同步，先后不定）：原处等着，到了接着认
        var waits: Bool { round == nil && mark.map { $0.run.id == Self.tailID && answer(after: $0.answered) == nil } == true }

        /// 记下留在原处的那一处此刻在哪
        mutating func remark() {
            if waits { mark?.round = nil } else { mark = mark(at: top) }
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
            for run in runs where real.contains(run.id) {
                if let row = segments[run.id]?.rows.first(where: { $0.id == row }) { return (run.top + row.top, row.height) }
            }
            return nil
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

        private func mark(at top: CGFloat) -> Mark? {
            guard let index = runs.firstIndex(where: { $0.top + $0.height > top }) else {
                // 歇着的不记：它上面再来的就是新到的，填进留白
                return round != nil && top < end ? Mark(run: tail, row: nil, point: top - live, width: width, round: round, answered: answers.last?.id) : nil
            }
            let run = real.contains(runs[index].id) ? runs[index] : runs[index...].first { real.contains($0.id) && $0.top < top + height } ?? runs[index]
            let inside = top - run.top
            let row = real.contains(run.id) ? segments[run.id]?.rows.first { $0.top + $0.height > inside } : nil
            return Mark(run: run, row: row, point: inside, width: width)
        }

        private func locate(_ mark: Mark) -> CGFloat? {
            func scaled(_ offset: CGFloat, from old: CGFloat, to new: CGFloat) -> CGFloat {
                width != mark.width && offset > 0 && old > 0 ? offset * new / old : offset
            }
            if let old = mark.row, let run = runs.first(where: { segments[$0.id]?.ids.contains(old.id) == true }),
               let row = segments[run.id]?.rows.first(where: { $0.id == old.id }) {
                return run.top + row.top + min(scaled(mark.point - old.top, from: old.height, to: row.height), row.height)
            }
            // 看着的是在跑的那一轮，它落成了回答：接着认那一条。撤掉了还没落成的，这期间来的不是它的，原处不动；其余的只是头一样换了（头一步刚到）
            if mark.run.id == Self.tailID, mark.round == nil || mark.round != round {
                if let answer = answer(after: mark.answered) { return answer + mark.point }
                guard mark.round != nil, round != nil else { return nil }
            }
            return (runs + [tail]).first { $0.id == mark.run.id }.map { run in run.top + scaled(mark.point, from: mark.run.height, to: run.height) }
        }

        /// 说完了的各条回答从哪起
        private var answers: [(id: UUID, top: CGFloat)] {
            runs.flatMap { run in segments[run.id]?.rows.filter(\.answers).map { ($0.id, run.top + $0.top) } ?? [] }
        }

        /// `answered` 之后又说完的头一条；它本来就没有、已经掉出窗口的，眼前的都在它之后。
        /// 不拿那一轮的步骤、话去对回答的：只说了一句的没有步骤，被打断的落成时又去掉一样，都对不上
        private func answer(after answered: UUID?) -> CGFloat? {
            let answers = answers
            return answers.dropFirst(answers.firstIndex { $0.id == answered }.map { $0 + 1 } ?? 0).first?.top
        }
    }
}
