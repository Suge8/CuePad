import CueStore
import CueText
import SwiftUI

/// Cue 自己醒来的那几轮（动静）：一行一条，挂在一根轨上写在天上（`onSky`）；这一段前面有时间的，时间是轨的头一个节点。
struct CueNoteLog: View {
    let rounds: [CueNoteRound]
    let settled: Bool
    var stamp: Date?
    @State private var unfolded = DebugHooks.toolsOpen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let folds = CueNoteFold.folds(rounds)
        let newest = Self.newest(folds)
        VStack(alignment: .leading, spacing: 0) {
            if let stamp { SkyStamp(date: stamp, rail: .below) }
            if settled, folds.count > 1 {
                Fold(open: $unfolded, press: .row) {
                    CueNoteRow(time: folds.last?.last.date, rail: Rail(above: stamp != nil, below: unfolded)) {
                        Text(verbatim: "\(folds.count)").emphasis(.bold).accessibilityLabel(Text("\(folds.count) 条动静"))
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
        .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: settled)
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
        link(places, row: CueNoteRow(time: round.date, tint: tint(places), rail: rail) { glyph(places) } title: { title(places) } detail: { detail(places) })
    }

    /// 第一行是找它的锚：哪个会话（几处时是最近那一处加"另外几处"），Cue 自己醒的（没有会话）写为什么醒。名字放不下由排版截，后缀不截。
    @ViewBuilder private func title(_ places: [CueWakeHeader.Place]) -> some View {
        switch places.count {
        case 0: Text(round.header?.wake.reason ?? "")
        case 1: Text(places[0].title).truncationMode(.middle)
        default:
            HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                Text(places[0].title).truncationMode(.middle)
                Text("和另外 \(places.count - 1) 处").fixedSize()
            }
        }
    }

    /// 名字后面：发生了什么、Cue 怎么处置（加粗、带它那一种的色）、几次。「停下了」是最常见的起因，Cue 有处置时不写它，只写处置。
    private func detail(_ places: [CueWakeHeader.Place]) -> Text? {
        let outcome = round.outcome
        let event: String? = switch places.count {
        case 1: places[0].missed.map(ScheduleText.missed) ?? places[0].kind.flatMap { $0 == .settled && outcome != nil ? nil : Self.event($0) }
        case 0: nil
        default: String(localized: "有动静")
        }
        let did = outcome.map { outcome in
            let settled = places.count == 1 ? places[0].settled(by: outcome) : nil
            let words = settled.map(Self.outcome) ?? CueActivity.line(outcome)
            return Text(verbatim: fold.rounds.count > 1 ? "\(words) ×\(fold.rounds.count)" : words).emphasis(.bold).foregroundStyle(Self.ink(outcome.kind, palette))
        }
        switch (event, did) {
        case (let event?, let did?): return Text("\(Text(verbatim: event))  \(did)")
        case (let event?, nil): return Text(verbatim: fold.rounds.count > 1 ? "\(event) ×\(fold.rounds.count)" : event)
        case (nil, let did): return did
        }
    }

    /// 处置各是一种色：让它继续是签名色，做完是绿，留给你是等你的黄；其余同字一样淡。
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
        if let outcome = round.outcome { return Image(CueTrace.icon(outcome.kind)) }
        if places.count == 1, let kind = places[0].kind { return Image(kind.icon) }
        return Image(round.header?.wake.icon ?? .wakeActivity)
    }

    private static func outcome(_ kind: ChatMessage.Tools.Kind) -> String {
        switch kind {
        case .leave: String(localized: "留给你")
        case .done: String(localized: "做完了")
        case .stop: String(localized: "收掉了")
        default: String(localized: "让它继续")
        }
    }

    private static func event(_ kind: CueChange.Kind) -> String {
        switch kind {
        case .settled: String(localized: "停下了")
        case .waitingForUser: String(localized: "在等回答")
        case .failed: String(localized: "出错了")
        case .undelivered: String(localized: "话没送到")
        case .done: String(localized: "做完了")
        case .stalled: String(localized: "子代理卡住了")
        }
    }
}

/// 轨上的一行（动静、Cue 经手的那几处）：图形是轨上的节点，后面一行字，名字（找它的锚）在前、发生了什么在后；行本身在触屏上够一指高。
/// 时间靠在这一段的右沿；Mac 上悬停才出来。字底下那片天只跟着字走（`skyRow`），不铺满一行。
struct CueNoteRow<Glyph: View, Title: View>: View {
    var time: Date?
    var tint: Color?
    var rail = Rail()
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let title: Title
    var detail: Text?
    @Environment(\.palette) private var palette
    #if os(macOS)
    @State private var hovered = false
    #endif

    init(time: Date? = nil, tint: Color? = nil, rail: Rail = Rail(), @ViewBuilder glyph: () -> Glyph, @ViewBuilder title: () -> Title, detail: () -> Text? = { nil }) {
        self.time = time
        self.tint = tint
        self.rail = rail
        self.glyph = glyph()
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        HStack(spacing: Spacing.item) {
            HStack(spacing: Note.spacing) {
                glyph.foregroundStyle(tint ?? palette.ink2).readerHidden(true).noteGlyph()
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    title.font(Typography.secondary).foregroundStyle(palette.ink).lineLimit(1).layoutPriority(1)
                    if let detail { detail.foregroundStyle(palette.ink2).lineLimit(1) }
                }
            }
            .frame(minHeight: Rail.row)
            .skyRow()
            .background(alignment: .leading) { RailStem(rail: rail).stroke(palette.ink3, lineWidth: 1).noteGlyph() }
            Spacer(minLength: 0)
            if let time, showsTime {
                Text(verbatim: [ChatTime.day(time), ChatTime.time(time)].compactMap { $0 }.joined(separator: " "))
                    .foregroundStyle(palette.ink3).fixedSize().skyRow().transition(.opacity)
            }
        }
        .font(Typography.caption)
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
    /// 轨到节点让出多少（从行的中线算）：图形的半高加一点空。
    fileprivate static let gap: CGFloat = 10
}

/// 轨在这一行里的那两截：从行的上沿到节点上面、从节点下面到行的下沿。节点处断开，线不从图形身上穿过。
nonisolated private struct RailStem: Shape {
    let rail: Rail

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if rail.above {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.midY - Rail.gap))
        }
        if rail.below {
            path.move(to: CGPoint(x: rect.midX, y: rect.midY + Rail.gap))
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
            if let day = ChatTime.day(date) {
                Text("\(Text(day).emphasis(.bold)) \(Text(ChatTime.time(date)).foregroundStyle(palette.ink3))")
            } else {
                Text(ChatTime.time(date)).foregroundStyle(palette.ink3)
            }
        }
    }

    private static let ring: CGFloat = 7
}

extension CueChange.Kind {
    func openTint(_ palette: Palette) -> Color {
        self == .waitingForUser ? palette.waiting : palette.failure
    }
}
