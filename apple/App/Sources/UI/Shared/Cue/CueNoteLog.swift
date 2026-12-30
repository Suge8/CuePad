import CueStore
import CueText
import SwiftUI

/// Cue 自己醒来的那几轮（动静）：一行一条，挂在一根轨上写在天上（`onSky`）；这一段前面有时间的，时间是轨的头一个节点。
struct CueNoteLog: View {
    let rounds: [CueNoteRound]
    let settled: Bool
    var stamp: Date?
    @State private var unfolded = DebugHooks.toolsOpen

    var body: some View {
        let folds = CueNoteFold.folds(rounds)
        let newest = Self.newest(folds)
        VStack(alignment: .leading, spacing: 0) {
            if let stamp { SkyStamp(date: stamp, rail: .below) }
            if settled, folds.count > 1 {
                Fold(open: $unfolded, press: .row) {
                    CueNoteRow(time: folds.last?.last.date, rail: Rail(above: stamp != nil, below: unfolded)) {
                        Text(verbatim: "\(folds.count)").emphasis(.bold).fixedSize().accessibilityLabel(Text("\(folds.count) 条更新"))
                    } title: {
                        HStack(spacing: Spacing.tight) {
                            Text(Self.names(folds).formatted(.list(type: .and)))
                            DisclosureChevron(open: unfolded)
                        }
                    }
                } content: {
                    if unfolded { lines(folds, newest: newest, above: true).transition(.opacity) }
                }
                .transition(Self.swap)
            } else {
                VStack(alignment: .leading, spacing: 0) { lines(folds, newest: newest, above: stamp != nil) }
                    .transition(Self.swap)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipsFold()
        .onSky()
        .animation(Motion.fade, value: folds)
        .animation(Motion.glide, value: settled)
        .transition(.entry)
    }

    private func lines(_ folds: [CueNoteFold], newest: Set<CueNoteFold.ID>, above: Bool) -> some View {
        ForEach(folds) { fold in
            CueNoteLine(fold: fold, newest: newest.contains(fold.id), rail: Rail(above: above || fold.id != folds.first?.id, below: fold.id != folds.last?.id))
        }
    }

    /// 最新的一批后面来了别的，摊着的几行收成一行：几行淡着被变矮的底收掉，那一行等它们淡了才出来（它就排在第一行的位置上，同时在的话字叠着字）。
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.yield)), removal: .opacity.animation(Motion.fade))

    /// 收起时那一行的名字：几处按最近的在前排开，放不下由排版截尾。Cue 自己醒的（没有会话）写为什么醒。
    private static func names(_ folds: [CueNoteFold]) -> [String] {
        var names: [String] = []
        for fold in folds.reversed() {
            let places = fold.last.header?.places ?? []
            for name in places.isEmpty ? [fold.last.header?.wake.reason].compactMap({ $0 }) : places.map(\.title) where !names.contains(name) { names.append(name) }
        }
        return names
    }

    private static func newest(_ folds: [CueNoteFold]) -> Set<CueNoteFold.ID> {
        var seen = Set<CueWakeHeader.Target>(), out = Set<CueNoteFold.ID>()
        for fold in folds.reversed() {
            guard let places = fold.last.header?.places, places.count == 1 else { continue }
            if seen.insert(places[0].target).inserted { out.insert(fold.id) }
        }
        return out
    }
}

private struct CueNoteLine: View {
    let fold: CueNoteFold
    let newest: Bool
    let rail: Rail
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private var round: CueNoteRound { fold.last }

    var body: some View {
        let places = round.header?.places ?? []
        let (cause, detail) = words(places)
        link(places, row: CueNoteRow(time: round.date, tint: tint(places), rail: rail, cause: cause) { glyph(places) } title: { title(places) } detail: { detail })
    }

    /// Cue 动的那一处，在这几处里的话。
    private func touched(_ places: [CueWakeHeader.Place]) -> CueWakeHeader.Place? {
        round.outcome.flatMap { outcome in places.first { $0.isTouched(by: outcome) } }
    }

    /// 第一行是找它的锚：哪个会话（几处时是 Cue 动的那一处，"+几处"跟在处置后面；动的不在里面是最近那一处加"+几处"），
    /// Cue 自己醒的（没有会话）写为什么醒。后缀不截。
    @ViewBuilder private func title(_ places: [CueWakeHeader.Place]) -> some View {
        if let anchor = touched(places) ?? places.first {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                NoteName(text: anchor.title)
                if places.count > 1, touched(places) == nil { Text(Self.more(places)).foregroundStyle(palette.ink2).fixedSize() }
            }
        } else {
            Text(round.header?.wake.reason ?? "")
        }
    }

    private static func more(_ places: [CueWakeHeader.Place]) -> String { String(localized: "+\(places.count - 1) 处") }

    /// 名字后面的两句：发生了什么、Cue 怎么处置（加粗、带它那一种的色）。处置已经说明了起因的只写处置（`saysIt`），没处置的只有发生了什么；几次跟在后一句。
    /// 动的不是名字那一处时写明是 Cue 动了哪一处：两个名字挨着，像是前一个会话去动了后一个。
    private func words(_ places: [CueWakeHeader.Place]) -> (cause: Text?, detail: Text?) {
        let place = places.count == 1 ? places[0] : nil
        let stop = touched(places)?.kind, here = touched(places) == nil ? nil : round.outcome
        let event = round.said.map { CueFormat.plainText($0).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            ?? place?.missed.map(ScheduleText.missed) ?? place?.kind.flatMap { Self.saysIt(here, $0) ? nil : Self.event($0) }
        let did = round.outcome.map { outcome in
            let words = here.map { Self.outcome($0, of: stop) } ?? String(localized: "\(workspace.cue.name)：\(CueActivity.line(outcome))")
            let line = Text(verbatim: fold.rounds.count > 1 ? "\(words) ×\(fold.rounds.count)" : words).emphasis(.bold).foregroundStyle(Self.ink(outcome.kind, palette))
            return here != nil && places.count > 1 ? Text("\(line)  \(Text(verbatim: Self.more(places)))") : line
        }
        guard let did else { return (nil, event.map { Text(verbatim: fold.rounds.count > 1 ? "\($0) ×\(fold.rounds.count)" : $0) }) }
        return (event.map { Text(verbatim: $0) }, did)
    }

    /// 「停下了」是最常见的起因，有处置就不写；「在等回答」留给你，两句是一回事。
    private static func saysIt(_ outcome: CueActivity.Touch?, _ kind: CueChange.Kind) -> Bool {
        guard let outcome else { return false }
        return kind == .settled || kind == .waitingForUser && outcome.kind == .leave
    }

    /// 处置各是一种色：让它继续是签名色，做完是绿，留给你是等你的橙；其余同字一样淡。
    private static func ink(_ kind: ChatMessage.Tools.Kind, _ palette: Palette) -> Color {
        switch kind {
        case .talk, .start: palette.signature
        case .done: palette.replied
        case .leave: palette.waiting
        default: palette.ink2
        }
    }

    @ViewBuilder private func link(_ places: [CueWakeHeader.Place], row: some View) -> some View {
        switch places.count {
        case 0: row
        case 1: Button { workspace.open(places[0].target) } label: { row }.buttonStyle(.row)
        default:
            Menu {
                ForEach(places, id: \.title) { place in Button(place.title) { workspace.open(place.target) } }
            } label: { row }
            .menuStyle(.button).buttonStyle(.row).menuIndicator(.hidden)
        }
    }

    private func tint(_ places: [CueWakeHeader.Place]) -> Color? {
        guard newest, places.count == 1, let kind = places[0].kind, case .session(_, let id?) = places[0].target,
              let item = workspace.services.sessionFeed.live.first(where: { $0.state.sessionID == id }),
              kind.isUnresolved(workspace.shown(item).status, session: item.state, since: round.date) else { return nil }
        return kind.openTint(palette)
    }

    private func glyph(_ places: [CueWakeHeader.Place]) -> Image {
        if let outcome = round.outcome { return Image(outcome.icon) }
        if places.count == 1, let kind = places[0].kind { return Image(kind.icon) }
        return Image(round.header?.wake.icon ?? .wakeActivity)
    }

    /// `stop`：它是停在这一处叫醒 Cue 的，对它说话就是让它继续；不是的只是给它捎了句话
    private static func outcome(_ touch: CueActivity.Touch, of stop: CueChange.Kind?) -> String {
        switch touch.kind {
        case .done: String(localized: "已完成")
        case .talk where stop != nil: String(localized: "已让它继续")
        default: touch.verb ?? touch.name
        }
    }

    private static func event(_ kind: CueChange.Kind) -> String? {
        switch kind {
        case .settled: String(localized: "已停止")
        case .waitingForUser: String(localized: "等待回答")
        case .failed: String(localized: "出错")
        case .undelivered: String(localized: "消息未送达")
        case .done: String(localized: "已完成")
        case .stalled: String(localized: "子代理无响应")
        case .asked, .told: nil
        }
    }
}

/// 轨上一行里找它的锚（会话、任务的名字）：放不下截中间，后面的处置再长也留住五六个字，不被挤没。
struct NoteName: View {
    let text: String

    var body: some View { FlooredWidth { Text(verbatim: text).truncationMode(.middle) } }
}

/// 轨上的一行（动静、Cue 经手的那几处）：图形是轨上的节点，后面一行字，名字（找它的锚）在前、发生了什么在后；行本身在触屏上够一指高。
/// 后面有两句（起因 `cause`、处置 `detail`）而一行放不下时只写处置（读屏照念两句），还放不下截句尾：动词在句首，截中间会剩"发…文"。
/// 时间靠在这一段的右沿；Mac 上悬停才看得见，位子一直留着，出来时名字与处置不挪。
struct CueNoteRow<Glyph: View, Title: View>: View {
    var time: Date?
    var tint: Color?
    var rail = Rail()
    var cause: Text?
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let title: Title
    var detail: Text?
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(macOS)
    @State private var hovered = false
    #endif

    init(
        time: Date? = nil, tint: Color? = nil, rail: Rail = Rail(), cause: Text? = nil,
        @ViewBuilder glyph: () -> Glyph, @ViewBuilder title: () -> Title, detail: () -> Text? = { nil }
    ) {
        self.time = time
        self.tint = tint
        self.rail = rail
        self.cause = cause
        self.glyph = glyph()
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        // 辅助字号下一行放不下名字、处置与时间三样：各占一行，不截成几个点
        let stacks = typeSize.isAccessibilitySize
        let columns = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: Spacing.item))
        let words = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))
        HStack(alignment: stacks ? .firstTextBaseline : .center, spacing: Note.spacing) {
            glyph.foregroundStyle(tint ?? palette.ink2).readerHidden(true).noteGlyph()
            columns {
                words {
                    title.font(Typography.secondaryBold).foregroundStyle(palette.ink).lineLimit(stacks ? 2 : 1)
                    if let detail {
                        let full = cause.map { Text("\($0)  \(detail)") } ?? detail
                        ViewThatFits(in: stacks ? [] : .horizontal) {
                            full
                            detail.accessibilityLabel(full)
                        }
                        .foregroundStyle(palette.ink2).lineLimit(stacks ? 2 : 1).layoutPriority(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let time {
                    Text(verbatim: ChatTime.stamp(time))
                        .foregroundStyle(palette.ink3).fixedSize().opacity(showsTime ? 1 : 0)
                }
            }
        }
        .frame(minHeight: Rail.row)
        .background(alignment: .leading) { RailStem(rail: rail).stroke(palette.ink3, lineWidth: 1).noteGlyph() }
        .font(Typography.meta)
        .contentShape(.rect)
        #if os(macOS)
        .onHover { hovered = $0 }
        .animation(Motion.fade, value: hovered)
        #endif
        .accessibilityElement(children: .combine)
    }

    private var showsTime: Bool {
        #if os(macOS)
        hovered
        #else
        true
        #endif
    }
}

/// 一行同上一行、下一行的节点连不连。
nonisolated struct Rail: Equatable {
    var above = false
    var below = false

    static let below = Rail(below: true)
    #if os(macOS)
    static let row: CGFloat = 26
    #else
    static let row: CGFloat = 36
    #endif
    /// 轨从行的上下沿各伸进来多长：相邻两行合起来是两个节点正中的一小截，不是一根通到节点的杠
    /// （写在天上的东西都描着一圈边，长杠连边三个点宽，抢在字前面）。
    fileprivate static let stub: CGFloat = 3
}

/// 轨在这一行里的那两截：贴着行的上沿、下沿各一小截（`Rail.stub`）。
nonisolated private struct RailStem: Shape {
    let rail: Rail

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if rail.above {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY + Rail.stub))
        }
        if rail.below {
            path.move(to: CGPoint(x: rect.midX, y: rect.maxY - Rail.stub))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
        return path
    }
}

/// Cue 页的时间：轨上的一个空心节点加一行小字，全页只这一种画法；后面跟着动静、经过的，同它们接成一条轨（`rail`）。
struct SkyStamp: View {
    let date: Date
    var rail = Rail()
    @Environment(\.palette) private var palette

    var body: some View {
        CueNoteRow(rail: rail) {
            Circle().strokeBorder(lineWidth: 1.5).frame(width: Self.ring, height: Self.ring)
        } title: {
            Group {
                if let day = ChatTime.day(date) { Text("\(Text(day).emphasis(.bold)) \(ChatTime.time(date))") } else { Text(ChatTime.time(date)) }
            }
            .font(Typography.secondary)
        }
    }

    private static let ring: CGFloat = 7
}

extension CueChange.Kind {
    func openTint(_ palette: Palette) -> Color {
        self == .waitingForUser ? palette.waiting : palette.failure
    }
}
