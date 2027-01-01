import CueStore
import SwiftUI

/// 一段动静（`CueNotes`）：一件事一行，写在天上（`onSky`）；这一段前面有时间的，时间是轨的头一个节点。
/// 后面来了别的，不用他管的收成一行；还在等他的一直露着，他回了才收进去。
struct CueNoteLog: View {
    let notes: CueNotes
    let settled: Bool
    var stamp: Date?
    @State private var unfolded = DebugHooks.toolsOpen
    /// 露在外面的：等他的那几件，与他刚回掉、橙星闪过变白还没收进去的
    @State private var held = Set<CueMatter.ID>()
    @State private var flares: [CueMatter.ID: Int] = [:]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let waiting = workspace.lineup.held.waiting(notes.matters)
        let shown = waiting.union(held), out = notes.matters.filter { shown.contains($0.id) }, rest = notes.matters.filter { !shown.contains($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            if let stamp { SkyStamp(date: stamp, rail: .below) }
            if settled, rest.count > 1 {
                VStack(alignment: .leading, spacing: 0) {
                    Fold(open: $unfolded, press: .row) {
                        CueNoteRow(time: unfolded ? nil : rest.last?.at, rail: Rail(above: stamp != nil, below: unfolded || !out.isEmpty)) {
                            DisclosureChevron(open: unfolded)
                        } title: {
                            Text(out.isEmpty ? "\(rest.count) 件有进展" : "另 \(rest.count) 件有进展").font(Typography.secondary).contentTransition(.numericText())
                        }
                    } content: {
                        if unfolded { rows(rest, after: nil, waiting: waiting, above: true, below: !out.isEmpty).transition(.opacity) }
                    }
                    rows(out, after: unfolded ? rest.last : nil, waiting: waiting, above: true, below: false)
                }
                .transition(Self.swap)
            } else {
                VStack(alignment: .leading, spacing: 0) { rows(notes.matters, after: nil, waiting: waiting, above: stamp != nil, below: false) }
                    .transition(Self.swap)
            }
        }
        .environment(\.noteGutter, CueMatterRow.cover)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipsFold()
        .onSky()
        .animation(Motion.fade, value: notes)
        .animation(Motion.glide, value: settled)
        // 后面来了回复，上面那条的操作排同一次撤掉：矮掉的那一截当场到位，不跟着收拢慢慢滑（同在跑的那一轮，`ChatSegment`）
        .geometryGroup()
        .transition(.entry)
        .onChange(of: notes) { old, new in
            let was = Dictionary(old.matters.map { ($0.id, $0.at) }) { first, _ in first }
            for matter in new.matters where was[matter.id] != matter.at { flare(matter.id) }
        }
        .onChange(of: waiting, initial: true) { old, new in
            held.formUnion(new)
            let answered = old.subtracting(new)
            if !answered.isEmpty { fold(answered) }
        }
    }

    private func flare(_ id: CueMatter.ID) {
        if !Motion.reduced { flares[id, default: 0] += 1 }
    }

    private func fold(_ answered: Set<CueMatter.ID>) {
        answered.forEach(flare)
        Task {
            try? await Task.sleep(for: Motion.Star.rests)
            withAnimation(Motion.glide ?? Motion.fade) { held.subtract(answered.subtracting(workspace.lineup.held.waiting(notes.matters))) }
        }
    }

    /// 换了项目的那一行放封面、写项目名，接着还是它的只放星。`after` 是上面挨着的那一行。
    private func rows(_ matters: [CueMatter], after previous: CueMatter?, waiting: Set<CueMatter.ID>, above: Bool, below: Bool) -> some View {
        ForEach(Array(zip(matters, [previous] + matters.dropLast())), id: \.0.id) { matter, previous in
            CueMatterRow(
                matter: matter, project: matter.project == previous?.project ? nil : workspace.catalog?.project(matter.project),
                waiting: waiting.contains(matter.id), flares: flares[matter.id, default: 0],
                rail: Rail(above: above || matter.id != matters.first?.id, below: below || matter.id != matters.last?.id))
        }
    }

    /// 最新的一批后面来了别的，摊着的几行收成一行：几行淡着被变矮的底收掉，那一行等它们淡了才出来（它就排在第一行的位置上，同时在的话字叠着字）。
    private static let swap = AnyTransition.asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.yield)), removal: .opacity.animation(Motion.fade))
}

/// 轨上一行里找它的锚（任务、记忆的名字）：放不下截中间，后面的字再长也留住五六个字，不被挤没。
struct NoteName: View {
    let text: String

    var body: some View { FlooredWidth { Text(verbatim: text).truncationMode(.middle) } }
}

/// 轨上的一行字（时间、收着的动静、Cue 经手的那几处）：图形是轨上的节点，名字在前、做了什么在后；行本身在触屏上够一指高。
struct CueNoteRow<Glyph: View, Title: View>: View {
    var time: Date?
    var rail = Rail()
    @ViewBuilder let glyph: Glyph
    @ViewBuilder let title: Title
    var detail: Text?
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    init(time: Date? = nil, rail: Rail = Rail(), @ViewBuilder glyph: () -> Glyph, @ViewBuilder title: () -> Title, detail: () -> Text? = { nil }) {
        self.time = time
        self.rail = rail
        self.glyph = glyph()
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        // 辅助字号下一行放不下名字、做了什么与时间三样：各占一行，不截成几个点
        let stacks = typeSize.isAccessibilitySize
        let columns = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.item))
        HStack(alignment: stacks ? .firstTextBaseline : .center, spacing: Note.spacing) {
            glyph.foregroundStyle(palette.ink2).readerHidden(true).noteGlyph()
            columns {
                title.font(Typography.secondaryBold).foregroundStyle(palette.ink).lineLimit(stacks ? 2 : 1)
                if let detail { detail.foregroundStyle(palette.ink2).lineLimit(stacks ? 2 : 1).layoutPriority(1) }
                if let time {
                    if !stacks { Spacer(minLength: 0) }
                    NoteTime(date: time)
                }
            }
        }
        .frame(minHeight: Rail.row)
        .background(alignment: .leading) { RailStem(rail: rail).stroke(palette.ink3, lineWidth: 1).noteGlyph() }
        .font(Typography.meta)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// 一行靠右沿的时间。
struct NoteTime: View {
    let date: Date
    @Environment(\.palette) private var palette

    var body: some View { Text(verbatim: ChatTime.stamp(date)).font(Typography.meta).foregroundStyle(palette.ink3).fixedSize() }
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
nonisolated struct RailStem: Shape {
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
