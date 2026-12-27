import CueStore
import CueText
import SwiftUI

/// Cue 举着它记得的：一张纸，上面只有字。点哪条改哪条，那一条原地抬起来（`MemorySlip`），取消重点、忘掉、改完都在它自己身上；
/// 成批的直接跟纸底下的 Cue 说，看着纸上变，它回的那句也在纸底下。
/// 放下：右上角那颗、往下拉（`PullPast`，上沿跟着手走）、点纸外面、Esc，都回到举起来之前那面。
struct CueMemorySheet: View {
    let below: Beyond
    /// Cue 最后说的那句
    let said: CueMessage?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.chatBottomInset) private var replyInset
    @Environment(\.skyGround) private var ground
    @Environment(\.palette) private var palette
    @EscapeTaken private var escapeTaken
    @State private var memory: [CueMemoryLine]?
    @State private var draft = ""
    /// 全排开多高：纸只要这么高，再多就在里面滚
    @State private var length: CGFloat = 0
    /// 展开后多高
    @State private var tall: CGFloat = 0
    @State private var place = ScrollPosition(edge: .top)
    @State private var rest = Rest()
    @ScaledMetric(relativeTo: .body) private var spacing = Typography.readingLineSpacing

    /// 抬头那一组已经滚过去，看的是「其余」
    @State private var past = false

    private static let least: CGFloat = 240
    /// 叉离纸的上边与右边一样远
    private static let corner = Spacing.block
    private static let top = corner - MemoryButton.slack
    /// 抬头占的高，字从它底下起
    private static let head = top + ControlSize.target + Spacing.tight

    private var cue: CueWatch { workspace.cue }
    private var up: Bool { cue.face == .memory }

    var body: some View {
        GeometryReader { room in
            // 键盘上来时纸落到回复框（正改着字时是键盘）上沿，占满剩下的；Cue 不跟着挪，在它们后面（`CueSky`）
            let keyboard = room.size.height - (room.bounds(of: .named(floatingReplyPage))?.maxY ?? room.size.height), over = replyInset + keyboard + Spacing.item
            let stands = max(over, ground.crown(room.safeAreaInsets.bottom, asleep: cue.asleep)), roomy = room.size.height - stands >= Self.least
            VStack(spacing: Spacing.item) {
                sheet
                if let said, said.createdAt > cue.raisedAt { answer(said).turnFade(cue.shown(.memory)).turning(with: cue).transition(Motion.surface(from: .bottom)) }
            }
            .animation(Motion.travel, value: said?.id)
            .frame(maxWidth: Spacing.reading)
            .padding(.horizontal, Spacing.panel)
            .padding(.bottom, roomy ? stands : over)
            // 离页头留一道缝：贴着的话系统把滚动区往页头底下伸一截，这一截跟着纸长高的动画变，停下时离顶差一点，滚轮的第一格白滚
            .padding(.top, Spacing.tight)
            .frame(width: room.size.width, height: room.size.height, alignment: .bottom)
            .background { if up { Color.clear.contentShape(.rect).onTapGesture(perform: putDown) } }
            .animation(Motion.travel, value: roomy)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .background {
            if up, cue.editing == nil, !escapeTaken { Button("关闭", action: putDown).keyboardShortcut(.escape, modifiers: []).opacity(0).readerHidden(true) }
        }
        .onChange(of: up) { if !up { settle() } }
        .observing(services.store, into: $memory, onError: workspace.fail) { try $0.recentCueMemory() }
    }

    private var sheet: some View {
        let lines = shown, pinned = lines.filter(\.pinned), others = lines.filter { !$0.pinned }
        return ScrollViewReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if lines.isEmpty { empty }
                    rows(pinned, in: page)
                    if !pinned.isEmpty, !others.isEmpty {
                        Text("其余").modifier(MemoryHead())
                            .onGeometryChange(for: Bool.self) { [head = Self.head] in ($0.bounds(of: .scrollView)?.minY ?? 0) + head > 0 } action: { past = $0 }
                            .padding(.top, Spacing.group)
                    }
                    rows(others, in: page)
                }
                .padding(.horizontal, MemoryMetrics.margin)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect).onTapGesture { settle() }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { length = $0 }
                // 一比一：上沿要走的路是整张纸，连同底下的 Cue 沉下去的那一截
                .background { PullPast(edge: .top, reach: tall + (cue.beyond(.memory) == .talk ? CueSky.side : 0), pulled: below.pulled) }
            }
            // 内容的边距，不是内容自己的留白：滚到某一条时也让出这一截，不压在抬头与淡出里
            .contentMargins(.top, Self.head, for: .scrollContent)
            .contentMargins(.bottom, Spacing.block, for: .scrollContent)
            .scrollBounceBehavior(.always)
            .scrollIndicators(.never)
            .fades([.top, .bottom], under: Self.head - Spacing.group)
            .scrollPosition($place)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { [rest] in rest.now = $1 }
            // 键盘把纸压短、那条抬起来变高、字多了折行：高一变就重新露全
            .onScrollGeometryChange(for: CGSize.self) { CGSize(width: $0.containerSize.height, height: $0.contentSize.height) } action: { _, _ in reveal(in: page) }
            // 改完回到动手之前停的地方，不留在被它带走的位置上
            .onChange(of: cue.editing?.id) { old, id in
                if old == nil { rest.before = rest.now }
                if id == nil { withAnimation(Motion.nudge) { place.scrollTo(y: rest.before) } } else { reveal(in: page) }
            }
        }
        .frame(maxHeight: length + Self.head + Spacing.block)
        .overlay(alignment: .top) { head(pinned, others) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tall = $0 }
        .modifier(Unrolled(shown: cue.shown(.memory), sunk: cue.shown(.talk), tall: tall))
        .turning(with: cue)
        .animation(Motion.nudge, value: lines)
        .animation(Motion.nudge, value: cue.editing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(cue.name) 记得什么")
    }

    /// 正在改的那条整张露着
    private func reveal(in page: ScrollViewProxy) {
        if let line = cue.editing { withAnimation(Motion.glide) { page.scrollTo(line.id) } }
    }

    /// 纸的抬头，不跟着滚：此刻看的是哪一组，右端放下。字不接点按，手按在上面照样拉得动底下的纸。
    private func head(_ pinned: [CueMemoryLine], _ others: [CueMemoryLine]) -> some View {
        let past = pinned.isEmpty || past && !others.isEmpty
        return ZStack(alignment: .leading) {
            HStack(spacing: Spacing.group) {
                Text("重点")
                PinnedUsage(bytes: CueMemoryLine.bytes(pinned))
            }
            .turnFade(!past).readerHidden(past || !up)
            Text(pinned.isEmpty ? "记下的" : "其余").turnFade(past && !others.isEmpty).readerHidden(!past || others.isEmpty || !up)
        }
        .modifier(MemoryHead())
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        .overlay(alignment: .trailing) {
            MemoryButton("放下", icon: .close, run: putDown).help("放下（Esc）").readerHidden(!up)
                .padding(.trailing, Self.corner - MemoryButton.slack - MemoryMetrics.margin)
        }
        .padding(.horizontal, MemoryMetrics.margin).padding(.top, Self.top)
        #if os(iOS)
        .overlay(alignment: .top) { Capsule().fill(palette.track).frame(width: 36, height: 5).padding(.top, Spacing.glyph).readerHidden(true) }
        #endif
        .animation(Motion.fade, value: past)
    }

    /// 正在改的那条被 Cue 换掉、别的设备忘掉了也留在原处，改到一半的字不丢；存下时另记一条（`settle`）。
    private var shown: [CueMemoryLine] {
        let lines = (memory ?? []).map { line in if let saving = cue.saving, saving.old == line { saving.new } else { line } }
        guard let editing = cue.editing, !lines.contains(where: { $0.id == editing.id }) else { return lines }
        return (lines + [editing]).sorted { $0.createdAt > $1.createdAt }
    }

    private func rows(_ lines: [CueMemoryLine], in page: ScrollViewProxy) -> some View {
        ForEach(lines) { line in
            let actions = RowAction.memory(line, pin: { pin(line) }, forget: { forget(line) })
            Group {
                if cue.editing?.id == line.id {
                    // 最后那条抬起来之前，纸还没有那么长、滚不到位：停稳了再露一次
                    MemorySlip(line: line, draft: $draft, raised: { reveal(in: page) }, save: { settle() }, cancel: { close() }, actions: actions)
                } else {
                    let fresh = line.createdAt > cue.raisedAt - Self.recent, date = DateLabel.short(line.createdAt)
                    MemoryRow(line: line, about: Dotted(date), hint: "改这一条", fresh: fresh, edit: { edit(line) }, actions: actions) {
                        MemoryWords(line: line, date: date, fresh: fresh)
                    }
                    .opacity(cue.editing == nil ? 1 : 0.35)
                }
            }
            .id(line.id)
            .transition(MemoryDots())
        }
    }

    private static let recent: TimeInterval = 600

    private var empty: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Text("还没记住什么").modifier(MemoryHead())
            Text(verbatim: String(localized: "你说过的要紧事，它会自己记下")).font(Typography.secondary).foregroundStyle(palette.ink2)
        }
        .padding(.bottom, Spacing.item)
    }

    /// 纸举着时 Cue 又说了一句：在它头顶、纸底下，不用翻去对话；点它就去。
    private func answer(_ said: CueMessage) -> some View {
        Button { cue.turn(to: .talk) } label: {
            Text(CueFormat.plainText(said.text)).font(Typography.reading).lineSpacing(spacing).foregroundStyle(palette.ink)
                .lineLimit(2).multilineTextAlignment(.leading)
                .cueBubble(joined: false)
        }
        .buttonStyle(PressStyle(.card))
        .help("看对话")
    }

    // MARK: 动作

    private func edit(_ line: CueMemoryLine) {
        if cue.editing == nil { close(for: line) } else { settle(for: line) }
    }

    /// 收起正在改的那条：字变了就换成新的，清空了就忘掉；太长的留在手上。next 是接着改的那条。
    private func settle(pinned: Bool? = nil, for next: CueMemoryLine? = nil) {
        guard let line = cue.editing else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return forget(line, for: next) }
        guard CueMemoryLine.fits(text) else { return }
        guard text != line.text else {
            close(for: next)
            if let pinned { workspace.pinCueLine(line.id, pinned) }
            return
        }
        var new = line
        (new.text, new.pinned) = (text, pinned ?? line.pinned)
        // 收起之前就换上：交还键盘的那一下当场重画
        cue.saving = (line, new)
        close(for: next)
        workspace.attempt {
            do { try await workspace.rewriteCueLine(line, as: new) } catch {
                cue.saving = nil
                throw error
            }
        }
    }

    private func pin(_ line: CueMemoryLine) {
        if cue.editing?.id == line.id { settle(pinned: !line.pinned) } else { workspace.pinCueLine(line.id, !line.pinned) }
    }

    private func forget(_ line: CueMemoryLine, for next: CueMemoryLine? = nil) {
        if cue.editing?.id == line.id { close(for: next) }
        workspace.forgetMemory(line.id)
    }

    /// 改完了。接着改另一条时键盘留着、直接交给它：收了再弹，一来一回纸要重排几十遍。
    /// 不接着改的，先清掉再交还键盘：交还的那一下输入框当场报失焦、又来存一次（`MemorySlip`），清过了它就不存第二遍。
    /// 键盘要在这一拍交还，不等输入框被撤走：等它的话，系统隔一秒才把键盘一下子收掉，没有滑下去那一程。
    private func close(for next: CueMemoryLine? = nil) {
        if let next { return (draft, cue.editing) = (next.text, next) }
        cue.editing = nil
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }

    private func putDown() {
        settle()
        if cue.editing == nil { below.go() }
    }
}

/// 滚到哪了。每一帧都变，只在开始改、改完时读，不带着整张纸重算
private final class Rest {
    var now: CGFloat = 0
    var before: CGFloat = 0
}

/// 纸从 Cue 头顶往上展开、往下收回：下沿一直搁在它头上（它沉下去就跟着沉，`Sinking`），上沿走到哪露到哪，字跟着上沿走。一路是一张实的纸，不靠淡。
/// 整张先排好，展开收回只在画的时候（理由见 `DrawnAt`）。
private struct Unrolled: ViewModifier, Animatable {
    /// 展开几成
    var shown: CGFloat
    /// 顶着它的 Cue 沉下去几成
    var sunk: CGFloat
    let tall: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(shown, sunk) }
        set { (shown, sunk) = (newValue.first, newValue.second) }
    }

    func body(content: Content) -> some View {
        let rolled = Motion.reduced ? 0 : tall * (1 - shown)
        content
            .modifier(DrawnAt(y: rolled).ignoredByLayout())
            .mask { RoundedRectangle(cornerRadius: Radius.field).padding(.top, rolled) }
            .background { Color.clear.paper(cornerRadius: Radius.field, lifted: true).padding(.top, rolled) }
            .modifier(DrawnAt(y: Motion.reduced ? 0 : CueSky.side * sunk).ignoredByLayout())
            // 只剩一线时化掉
            .opacity(Motion.reduced ? shown : min(1, shown * 12))
    }
}

private struct MemoryHead: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.font(Typography.title).foregroundStyle(palette.ink).fixedSize().frame(minHeight: ControlSize.target).accessibilityAddTraits(.isHeader)
    }
}

/// 重点用了几成，紧跟着它量的那两个字；与会话上下文同一只圆弧、同一种读数。
private struct PinnedUsage: View {
    let bytes: Int
    @Environment(\.palette) private var palette

    var body: some View {
        if let meter = ContextMeter(ContextUsage(tokens: bytes, window: CueMemoryLine.pinnedHard)) {
            HStack(spacing: Spacing.glyph) {
                ContextArc(meter: meter, side: 14)
                Text(verbatim: meter.percent).font(Typography.secondary).foregroundStyle(palette.ink2).fixedSize()
            }
            .help("重点每次都带给 Cue，用了上限的 \(meter.percent)")
        }
    }
}

struct CueMemoryTitle: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var count: Int?

    var body: some View {
        OnSky { palette in
            Text("记得 \(count ?? 0) 件事").font(Typography.title).foregroundStyle(palette.ink).lineLimit(1).counting(count ?? 0)
        }
        .observing(services.store, into: $count, onError: workspace.fail) { try $0.cueMemoryCount() }
    }
}
