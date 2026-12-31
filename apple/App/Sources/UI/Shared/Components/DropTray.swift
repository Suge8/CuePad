import CueStore
import SwiftUI

/// 还没读到的一句：按下当场就有（`Launching`），写进库后认的是同一个编号，不换。
nonisolated struct SpokenDrop {
    let id: UUID
    /// 占着哪一颗的位置：重发的还是原来那一颗
    var place: UUID
    let text: String
    let stage: SpeechStage
    /// 写进库了的
    var said: Said?

    init(id: UUID, text: String, stage: SpeechStage, said: Said? = nil) {
        (self.id, place) = (id, id)
        (self.text, self.stage, self.said) = (text, stage, said)
    }

    /// 末尾最多摆几颗；更早的留在对话里
    static let most = 3
}

nonisolated extension SpokenDrop {
    init?(_ said: Said, at moment: Speech.Moment, session: SessionState? = nil, cueBusySince: Date? = nil) {
        guard let stage = said.stage(at: moment, session: session, cueBusySince: cueBusySince) else { return nil }
        self.init(id: said.id, text: said.text, stage: stage, said: said)
    }
}

/// 你说的、还没读到的几句，是从输入框里长出来、还连着它的玻璃水滴：离没离手就看还连不连着。
/// 读到了就断开，飞进对话成了实心的气泡（`SendPath`）；送到了、对方还没空读的先断开，停在半空。
/// 输入框与水滴要在同一个玻璃容器里才融得到一起，所以连输入框一起包着。
struct DropTray<Composer: View>: View {
    let drops: [SpokenDrop]
    let box: Binding<ComposerDraft>
    let look: BubbleLook
    var session: MessageSession?
    @ViewBuilder let composer: Composer
    @Environment(\.replyCompact) private var compact
    @Environment(\.sendPath) private var path

    var body: some View {
        VStack(spacing: 0) {
            // 字画在玻璃上面的一层：从输入框里飞上来的一路不被那一滴的边裁掉、也不糊在玻璃后面。
            // 与壳同一份排版、同一次更新、同一条动画，不量壳在哪再去追：壳动着时量到的是旧位置，字总晚一拍
            FromBelow { hanging(.words).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).geometryGroup() }
                .background {
                    // 往上翻时回复框收成短胶囊，水滴跟着收，露出的高照旧留着（`ReplyParts.shrunk`）
                    GeometryReader { Color.clear.preference(key: ReplyParts.Key.self, value: ReplyParts(shrunk: compact ? $0.size.height : 0, drops: $0.size.height)) }
                }
                .frame(height: compact ? 0 : nil, alignment: .bottom)
                .allowsHitTesting(false).zIndex(1)
            // 容器只有输入框那么大、水滴挂在它外面：容器长高的话起点跟着挪，里面的都要跳一下
            GlassEffectContainer(spacing: Melt.near) {
                VStack(spacing: 0) {
                    // 挂在输入框上沿的这一格上，不挂在它身上：里面换了一种输入框（写任务的换成回复会话的），挂在它身上的壳跟着重建，不接着原来的走
                    Color.clear.frame(height: 0).overlay(alignment: .bottomTrailing) { hanging(.shell) }.geometryGroup()
                    composer
                }
            }
        }
    }

    private func hanging(_ layer: DropLayer) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            // 收着时壳不摆：玻璃容器里的不认透明度，藏不住。字那层照旧排着，收着时有多高也由它量
            ForEach(layer == .shell && compact ? [] : drops, id: \.place) { drop in
                let leaves = path?.leaving == drop.id
                Drop(drop: drop, layer: layer, box: box, look: look, session: session, leaves: leaves)
                    .padding(.bottom, drop.stage == .queued ? Melt.near + Spacing.item : Spacing.tight)
                    .transition(.asymmetric(insertion: leaves ? .identity : .entry, removal: .opacity.animation(Motion.yield)))
            }
        }
        .padding(.trailing, Spacing.item)
        .fixedSize(horizontal: false, vertical: true)
        .opacity(layer == .words && compact ? 0 : 1)
        .animation(compact ? Motion.yield : Motion.fade, value: compact)
        .animation(Motion.reduced ? Motion.fade : Motion.Send.lift, value: drops.map(\.stage))
        .animation(Motion.reduced ? Motion.fade : Motion.Send.lift, value: drops.map(\.id))
    }
}

/// 占里面那么高，里面的位置却从下沿往上算，同挂在输入框外面的壳一个起点：底下的框高矮变了，字与壳都当场跟着。
/// 从上沿算的话，水滴换说法的那一下框也长高，字就照水滴的动画慢慢挪过去，壳已经在上面了
private struct FromBelow: Layout {
    private static let reach: CGFloat = 4000

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing, proposal: ProposedViewSize(width: bounds.width, height: Self.reach))
    }
}

private nonisolated enum Melt {
    /// 隔这么近就融成一片
    static let near: CGFloat = 22
}

private nonisolated struct Hanging: Equatable {
    let id: UUID
    let seat: CGRect
}

/// 一颗水滴分两层画，排版是同一份：壳那层是玻璃、附件与底下那句话，字那层只画字。
private enum DropLayer { case shell, words }

private struct Drop: View {
    let drop: SpokenDrop
    let layer: DropLayer
    let box: Binding<ComposerDraft>
    let look: BubbleLook
    let session: MessageSession?
    /// 正从输入框里长出来
    let leaves: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.sendPath) private var path

    var body: some View {
        let speaks = drop.stage.speaks(workspace.services.syncing.state.status)
        let parts = BubbleParts(drop.text), shape = RoundedRectangle(cornerRadius: Radius.sheet)
        BubbleWidth(fraction: UserBubble.widthFraction, edge: .trailing, aside: SpeechMark.room(drop.stage)) {
            let laid = VStack(alignment: .trailing, spacing: Spacing.tight) {
                words
                Group {
                    if !parts.images.isEmpty { ChatImages(hashes: parts.images) }
                    if !parts.files.isEmpty { ChatFiles(files: parts.files) }
                }
                .padding(.horizontal, Spacing.item).shows(layer == .shell)
                if let said = drop.said, speaks {
                    VStack(alignment: .trailing, spacing: Spacing.item) { SpeechNote(said: said, stage: drop.stage, box: box, look: .session) }
                        .padding(.horizontal, Spacing.block).shows(layer == .shell)
                        .transition(.opacity.animation(Motion.fade))
                }
            }
            .padding(.bottom, !speaks && parts.images.isEmpty && parts.files.isEmpty ? 0 : Spacing.item)
            switch layer {
            case .words: laid
            case .shell:
                laid.glass(in: shape)
                    // 系统缺省的进出是整片淡：长出来时先是一团雾、缩回去时盖着刚离手的气泡
                    .glassEffectTransition(.identity)
                    .overlay { if drop.stage.failed { shape.strokeBorder(palette.failure).transition(.entry) } }
                    .modifier(Rising(from: leaves ? .below(Melt.near * 2) : nil))
                    .onGeometryChange(for: Hanging.self) { [id = drop.id] in Hanging(id: id, seat: $0.frame(in: .named(floatingReplyPage))) } action: { path?.hangs($0.id, at: $0.seat) }
                    .onChange(of: drop.id) { old, _ in path?.gone(old) }
                    .onChange(of: leaves ? nil : drop.id, initial: true) { _, id in
                        if let id { path?.awaits(id, face: UserBubbleFace(id: id, stored: drop.text, look: look)) }
                    }
                    .onDisappear { path?.gone(drop.id) }
                    #if os(iOS)
                    .contentShape(.contextMenuPreview, shape)
                    #endif
                    .contextMenu { if let said = drop.said { workspace.actions(on: said, drop.stage, from: session, box: box) } }
            }
        }
    }

    @ViewBuilder private var words: some View {
        let words = DropText(text: drop.text, stage: drop.stage, look: look)
        switch layer {
        case .shell: words.hidden()
        case .words:
            // 在途时一道光从头到尾扫过字几遍；走不动、等它读的停着不动
            words
                .overlay { if drop.stage == .underway, Motion.loops { LoopLayer(kind: .passing, color: palette.signature).mask { words } } }
                .accessibilityElement(children: .combine)
                .accessibilityValue(drop.stage == .underway ? Text("发送中") : Text(verbatim: ""))
                .modifier(Rising(from: leaves ? path?.origin.map { .page(CGPoint(x: $0.place.x - look.padding.leading * $0.scale, y: $0.place.y - look.padding.top * $0.scale), scale: $0.scale) } : nil) { path?.left(drop.id) })
        }
    }
}

private extension View {
    /// 不画也占着地方
    @ViewBuilder func shows(_ shows: Bool) -> some View { if shows { self } else { hidden() } }
}

/// 从输入框里来：壳从正下方长上来，字从它在输入框里的那一处飞上来。竖着与横着各走各的，走出一道弧。
private struct Rising: ViewModifier {
    enum Start {
        case below(CGFloat)
        /// 按 `floatingReplyPage` 量的左上角，与那时是终位的几倍大
        case page(CGPoint, scale: CGFloat)
    }

    @State private var start: Start?
    @State private var lifted: CGFloat = 0
    @State private var drifted: CGFloat = 0
    private let done: () -> Void

    init(from start: Start?, done: @escaping () -> Void = {}) {
        _start = State(initialValue: start)
        self.done = done
    }

    func body(content: Content) -> some View {
        content.modifier(Way(start: start, lifted: lifted, drifted: drifted))
            .onAppear {
                guard start != nil else { return }
                withAnimation(Motion.Send.lift) { lifted = 1 }
                withAnimation(Motion.Send.drift) { drifted = 1 } completion: {
                    start = nil
                    done()
                }
            }
    }

    private struct Way: ViewModifier, Animatable {
        let start: Start?
        var lifted: CGFloat, drifted: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(lifted, drifted) }
            set { (lifted, drifted) = (newValue.first, newValue.second) }
        }

        func body(content: Content) -> some View {
            content.visualEffect { [start, lifted, drifted] content, place in
                let (away, scale): (CGSize, CGFloat) = switch start {
                case nil: (.zero, 1)
                case .below(let height): (CGSize(width: 0, height: height), 1)
                case .page(let from, let scale):
                    (CGSize(width: from.x - place.frame(in: .named(floatingReplyPage)).minX, height: from.y - place.frame(in: .named(floatingReplyPage)).minY), scale)
                }
                return content.scaleEffect(1 + (scale - 1) * (1 - lifted), anchor: .topLeading).offset(x: away.width * (1 - drifted), y: away.height * (1 - lifted))
            }
        }
    }
}

private struct DropText: View {
    let text: String
    let stage: SpeechStage
    let look: BubbleLook
    @Environment(\.palette) private var palette

    var body: some View {
        let text = BubbleParts(text).text, said = SkillCall.parse(text)?.line ?? text
        if !said.isEmpty || stage.waits {
            HStack(alignment: .lastTextBaseline, spacing: SpeechMark.gap) {
                if !said.isEmpty {
                    Paragraphs(verbatim: said, lineSpacing: Typography.readingLineSpacing, lineLimit: 3).font(Typography.reading).foregroundStyle(palette.ink)
                }
                SpeechMark(stage: stage)
            }
            .padding(look.padding)
        }
    }
}
