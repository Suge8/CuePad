import CueStore
import CueText
import SwiftUI

struct CueNoteLog: View {
    let rounds: [CueNoteRound]
    let settled: Bool
    @State private var unfolded = DebugHooks.args.layoutOpts.toolsOpen
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let folds = CueNoteFold.folds(rounds)
        let newest = Self.newest(folds)
        BubbleWidth(fraction: CueBubble.cueWidth, edge: .leading) {
            VStack(alignment: .leading, spacing: 0) {
                if settled, folds.count > 1 {
                    Fold(open: $unfolded, press: .row) {
                        let names = Self.names(folds)
                        CueNoteRow(time: folds.last?.last.date) { DisclosureChevron(open: unfolded) } title: {
                            Text(names.isEmpty ? String(localized: "\(folds.count) 条动静") : names.formatted(.list(type: .and)))
                        } detail: {
                            names.isEmpty ? nil : Text("\(folds.count) 条动静")
                        }
                    } content: {
                        if unfolded { ForEach(folds) { fold in CueNoteLine(fold: fold, newest: newest.contains(fold.id)).transition(.opacity) } }
                    }
                    .transition(Self.swap)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(folds) { fold in CueNoteLine(fold: fold, newest: newest.contains(fold.id)) }
                    }
                    .transition(Self.swap)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipsFold()
            .onSky()
            .animation(Motion.fade, value: folds)
            .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: settled)
        }
        .transition(.entry)
    }

    /// 最新的一批后面来了别的，摊着的几行收成一行：几行淡着被变矮的底收掉，那一行等它们淡了才出来（它就排在第一行的位置上，同时在的话字叠着字）。
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.yield)), removal: .opacity.animation(Motion.fade))

    /// 收起时那一行的名字：几处按最近的在前排开，放不下由排版截尾。
    private static func names(_ folds: [CueNoteFold]) -> [String] {
        var names: [String] = []
        for place in folds.reversed().flatMap({ $0.last.header?.places ?? [] }) where !names.contains(place.title) { names.append(place.title) }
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
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private var round: CueNoteRound { fold.last }

    var body: some View {
        let places = round.header?.places ?? []
        link(places, row: CueNoteRow(time: round.date, tint: tint(places)) { glyph(places) } title: { title(places) } detail: { detail(places) })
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

    /// 第二行是发生了什么、Cue 怎么处置、几次，各是一段。
    private func detail(_ places: [CueWakeHeader.Place]) -> Text? {
        let event: String? = switch places.count {
        case 1: places[0].missed.map(ScheduleText.missed) ?? places[0].kind.map(Self.event)
        case 0: nil
        default: String(localized: "有动静")
        }
        let outcome: String? = round.outcome.map { outcome in
            places.count == 1 ? places[0].settled(by: outcome).map(Self.outcome) ?? CueActivity.line(outcome) : CueActivity.line(outcome)
        }
        let times = fold.rounds.count > 1 ? String(localized: "\(fold.rounds.count) 次") : nil
        return Dotted(event, outcome, times).nonEmpty.map(Text.init)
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

/// Cue 页的记录行与 Cue 经手的那几行：第一行是名字（找它的锚）与时间，第二行是发生了什么；两行本身在触屏上就够一指高，不另抬行高。
/// 时间跟在第一行尾、按字宽排，不预留一列；Mac 上悬停才显出来。
struct CueNoteRow<Glyph: View, Title: View>: View {
    var time: Date?
    var tint: Color?
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let title: Title
    var detail: Text?
    @Environment(\.palette) private var palette
    #if os(macOS)
    @State private var hovered = false
    #endif

    init(time: Date? = nil, tint: Color? = nil, @ViewBuilder glyph: () -> Glyph, @ViewBuilder title: () -> Title, detail: () -> Text? = { nil }) {
        self.time = time
        self.tint = tint
        self.glyph = glyph()
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Note.spacing) {
            glyph.foregroundStyle(tint ?? palette.ink3).readerHidden(true).noteGlyph()
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Note.spacing) {
                    title.font(Typography.secondary).foregroundStyle(palette.ink2).lineLimit(1)
                    Spacer(minLength: 0)
                    if let time {
                        Text(verbatim: [ChatTime.day(time), ChatTime.time(time)].compactMap { $0 }.joined(separator: " "))
                            .foregroundStyle(palette.ink3)
                            .fixedSize()
                            #if os(macOS)
                            .opacity(hovered ? 1 : 0)
                            .animation(Motion.fade, value: hovered)
                            #endif
                    }
                }
                if let detail { detail.foregroundStyle(palette.ink3).lineLimit(1) }
            }
        }
        .font(Typography.caption)
        .padding(.vertical, Spacing.glyph)
        .contentShape(.rect)
        #if os(macOS)
        .onHover { hovered = $0 }
        #endif
        .accessibilityElement(children: .combine)
    }
}

extension CueChange.Kind {
    func openTint(_ palette: Palette) -> Color {
        self == .waitingForUser ? palette.waiting : palette.failure
    }
}
