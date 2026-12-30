#if os(iOS)
import CueStore
import SwiftUI

/// 灵动岛、锁屏卡与桌面小组件说的是同一件：等你的 > 在忙几件 > 刚做完的 > 一句现状。
/// 一次只说一种：标题写着是哪一种、几件，底下列的都是这一种，所以行前不用记号分。
struct Poster {
    /// 等你的里最先的那一件，或刚做完的那一件。排法同进展页上等你的那张卡：小的一行是哪件事与等了多久，要你定的那句最大
    struct Lead: Hashable {
        /// 停下来留给你的没有问句，这里写它怎么了
        let about: String?
        let line: String
        var since: Date?
        var open: URL?
        /// 等你的那一件是哪件任务：能放到稍后
        var task: UUID?
    }

    let tone: CueNow.Tone
    /// 刚做完的与一句现状没有数
    let count: Int?
    let word: String
    let lead: Lead?
    /// Cue 此刻那一步。有等你的时不写：要你管的时候它在读哪个文件是噪音
    let step: String?
    let rows: [CueNow.Item]
    /// Cue 演的是标题说的那一种，不是它自己此刻在干什么：标题写着出错，它不能还举着等你的橙环。写着它那一步、或只有一句现状时才照它自己
    let beat: CueBeat

    init(_ now: CueNow, stale: Bool = false) {
        let waits = now.items.filter(\.kind.isWaiting), done = now.items.filter { $0.kind == .done }
        var tone: CueNow.Tone, step: String?
        if now.needsYou > 0 {
            (tone, count, word) = (now.keyTone, now.needsYou, String(localized: "等你"))
            let first = waits.first
            lead = now.first.map { Lead(about: $0.detail == nil ? nil : $0.title, line: $0.detail ?? $0.title, since: first?.since, open: $0.open, task: first?.waitingTask) }
                ?? first.map { Lead(about: $0.label, line: $0.name, since: $0.since, task: $0.waitingTask) }
            rows = Array(waits.dropFirst())
            beat = tone == .failed ? .failed : .waiting
        } else if now.tally.moving > 0 {
            (tone, count, word, lead) = (.moving, now.tally.moving, String(localized: "工作中"), nil)
            step = Self.step(now.cue)
            rows = now.items.filter(\.kind.isMoving)
            beat = step == nil ? .delegating : now.beat
        } else if !now.isBusy, let first = done.first {
            (tone, count, word) = (.done, nil, CueNow.Item.Kind.done.label)
            lead = Lead(about: nil, line: first.name)
            rows = Array(done.dropFirst())
            beat = .done
        } else {
            let reading = now.reading
            (tone, count, word, lead) = (now.keyTone, reading.kind == .unconfirmed ? reading.count : nil, Self.quietLine(now), nil)
            rows = []
            beat = now.beat
        }
        self.tone = stale ? .quiet : tone
        self.step = step
    }

    /// 有数，或刚做完：标题前有那一颗圆。只有 Cue 自己在忙、什么都没有时没有，不写一个 0
    var isMarked: Bool { count != nil || tone == .done }
    /// 只有一句现状（思考中、空闲）
    var isBare: Bool { !isMarked && lead == nil && step == nil && rows.isEmpty }

    var spoken: String { Dotted(count?.formatted(), word).spoken }

    private static func step(_ cue: CueNow.Brain) -> String? {
        switch cue {
        case .working(let woke, let doing, _): doing ?? woke ?? CueNow.thinking
        case .hearing: String(localized: "消息发送中")
        case .away(let reason, _): reason
        case .idle: nil
        }
    }

    private static func quietLine(_ now: CueNow) -> String {
        step(now.cue) ?? (now.unconfirmed || now.reading.kind == .unconfirmed ? String(localized: "状态未确认") : now.elsewhere ?? String(localized: "空闲"))
    }
}

/// 件数写在它状态的颜色上：岛上是一颗圆，锁屏是整张卡（`CueLockScreen`）。同侧栏里项目名后面垫圆底的那个数；刚做完的没有数，打勾。
struct CountDisc: View {
    let poster: Poster
    let side: CGFloat
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.palette) private var palette

    var body: some View {
        let signal = palette.signal(poster.tone)
        Group {
            if let count = poster.count {
                Text(count > 99 ? "99+" : count.formatted()).font(RoundedFace.fixed(side * 0.68, bold: true))
                    .contentTransition(dimmed ? .identity : Motion.reduced ? .opacity : .numericText())
                    .animation(dimmed ? nil : Motion.nudge ?? Motion.fade, value: count)
            } else {
                StateSymbol.done.image.resizable().scaledToFit().frame(width: side * 0.62, height: side * 0.62)
            }
        }
        .foregroundStyle(signal.ink)
        .padding(.horizontal, side * 0.2).frame(minWidth: side, minHeight: side)
        .background(signal.fill, in: .capsule)
    }
}

/// 标题底下的那一块，展开的岛与锁屏同一个：最要紧的那一件，或 Cue 此刻那一步，再往下是同一种的其余几件，放得下几行写几行。
struct PosterBody: View {
    let poster: Poster
    let ink: Color
    /// 哪件事、多久了
    let soft: Color
    /// 要你定的那句底下，排在后面的
    let faint: Color

    private static let rowHeight: CGFloat = 24.5

    var body: some View {
        if poster.isBare {
            big(poster.word).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            ViewThatFits(in: .vertical) {
                ForEach((0...min(poster.rows.count, 3)).reversed(), id: \.self) { rows in
                    VStack(alignment: .leading, spacing: 0) {
                        if let lead = poster.lead { leading(lead).invalidatableContent().padding(.bottom, 4).id(lead).transition(.blurReplace) }
                        if let step = poster.step { Text(step).font(IslandType.row).foregroundStyle(soft).lineLimit(1).frame(height: Self.rowHeight).contentTransition(.opacity) }
                        ForEach(poster.rows.prefix(rows)) { row($0).frame(height: Self.rowHeight).transition(.blurReplace) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func leading(_ lead: Poster.Lead) -> some View {
        let words = VStack(alignment: .leading, spacing: 2) {
            if lead.about != nil || lead.since != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let about = lead.about { Text(verbatim: about).font(IslandType.row).lineLimit(1) }
                    if let since = lead.since { time(since, .leading) }
                }
                .foregroundStyle(soft)
            }
            big(lead.line)
        }
        if let open = lead.open { Link(destination: open) { words } } else { words }
    }

    /// 最大的那一句：有多长就写多大
    private func big(_ line: String) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach(IslandType.lines, id: \.self) { Text(verbatim: line).font(RoundedFace.fixed($0)).lineLimit(1).fixedSize() }
            Text(wholeWords: line).font(IslandType.lineTwo).lineSpacing(IslandType.lineSpacing).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ink).multilineTextAlignment(.leading)
    }

    /// 名字与多久了；出错、中断的写它怎么了。底下全是同一种的一列时，时间另成一列；跟在要你定的那句底下时挨着名字
    private func row(_ item: CueNow.Item) -> some View {
        let trails = poster.lead != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: item.name).foregroundStyle(trails ? faint : ink).lineLimit(1).frame(maxWidth: trails ? nil : .infinity, alignment: .leading)
            Group {
                if item.stop != nil, let label = item.label { Text(verbatim: label).fixedSize() } else if item.kind != .done { time(item.since, trails ? .leading : .trailing) }
            }
            .foregroundStyle(trails ? faint : soft)
        }
        .font(IslandType.row)
        .accessibilityElement(children: .ignore).accessibilityLabel(Dotted(item.name, item.label).spoken)
    }

    private func time(_ since: Date, _ side: HorizontalAlignment) -> some View {
        ActivityElapsed.text(since: since).font(IslandType.time).lineLimit(1).multilineTextAlignment(side == .leading ? .leading : .trailing)
            .frame(width: IslandType.timeWidth, alignment: Alignment(horizontal: side, vertical: .center))
    }
}

/// 站着的那只 Cue，静止的一张。等你时的回波动起来是一圈圈荡开，停住只剩环两头两根细线，不画，望着左边那句话；
/// 出错时的「> <」在这么大的脸上太短，像两颗心，写长一点。
struct PosterFigure: View {
    let poster: Poster
    let side: CGFloat
    /// 站在状态色的实底上（锁屏那张卡）
    var onFill = false
    @Environment(\.palette) private var palette

    var body: some View { CueLineFace(poster.beat, pose: pose, ring: ring).frame(width: side, height: side).readerHidden(true) }

    /// 只剩回复等你时，标题前那颗圆是绿的，环跟着它，不用等你的橙
    private var ring: Color? {
        let signal = palette.signal(poster.tone)
        return onFill ? signal.ring : poster.tone == .reply ? signal.fill : nil
    }

    private var pose: CueLine.Params {
        var pose = poster.beat == .waiting ? CueLine.pose(.waiting) : CueLine.still(of: poster.beat)
        switch poster.beat {
        case .waiting: (pose[.echo], pose[.earLift], pose[.gazeX]) = (0, -0.45, -3)
        case .failed: (pose[.eyeLength], pose[.eyeBend]) = (14, 5.4)
        default: break
        }
        return pose
    }
}
#endif
