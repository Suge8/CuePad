import CueStore
import CueText
import SwiftUI

enum MemoryMetrics {
    /// 字离纸边多远
    static let margin: CGFloat = Spacing.part
    /// 指针停着的灰底、抬起来的那张纸是同一个框，比字宽出一圈：点下去就是它原地抬起来
    static let bleed = Spacing.group
    static let corner = Radius.sheet
    static let rise: CGFloat = 9
    #if os(macOS)
    /// 读着的字原地换成输入框，要一行对着一行：两边行高取整的办法不同，16 号字的 `Text` 高出 1 点。它的行高没有接口可问，排一个字量出来。
    static let spacing = Typography.readingLineSpacing + ComposerField.lineHeight(.large)
        - NSHostingView(rootView: Text(verbatim: "国").font(Typography.reading)).fittingSize.height
    #endif
}

/// 纸上的圆钮只有这一种：放下、取消重点、忘掉。
struct MemoryButton: View {
    let title: LocalizedStringResource
    let icon: Icon
    let run: () -> Void

    #if os(iOS)
    private static let glyph = Glyph.controlBold
    #else
    private static let glyph = Glyph.small
    #endif
    /// 点按的框比看得见的圆每边宽出这么多
    static let slack = (ControlSize.target - ControlSize.compact.height) / 2
    /// 并排两颗隔多远：点按的框不叠
    static let gap = max(0, Spacing.tight - 2 * slack)

    init(_ title: LocalizedStringResource, icon: Icon, run: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.run = run
    }

    var body: some View {
        Button(action: run) { Label(title, icon: icon).labelStyle(.iconOnly).font(Self.glyph) }
            .buttonStyle(ControlButtonStyle(kind: .round, size: .compact))
    }
}

extension RowAction {
    /// 一条记忆上的两件事：行上（指针停着、右键、长按、左右滑）与抬起来的纸上是同一份。
    static func memory(_ line: CueMemoryLine, pin: @escaping () -> Void, forget: @escaping () -> Void) -> [RowAction] {
        [
            line.pinned
                ? RowAction("取消重点", menu: LocalizedStringResource("取消重点", table: "Menu"), icon: .unpin, run: pin)
                : RowAction("标为重点", menu: LocalizedStringResource("标为重点", table: "Menu"), icon: .pin, run: pin),
            RowAction("忘掉", menu: LocalizedStringResource("忘掉", table: "Menu"), icon: .trash, tone: .destructive, run: forget),
        ]
    }
}

private struct MemoryButtons: View {
    let actions: [RowAction]

    var body: some View {
        HStack(spacing: MemoryButton.gap) {
            ForEach(actions.keyed, id: \.key) { MemoryButton($0.action.title, icon: $0.action.icon, run: $0.action.run).help($0.action.title) }
        }
    }
}

/// 一条记忆或定时：整条是一颗钮，点了原地改；别的动作在 Mac 上指针停着时占末行右端，另在右键、长按与左右滑里，最后那个往左滑。
struct MemoryRow<Words: View>: View {
    let line: CueMemoryLine
    /// 哪天记的，或几点、怎么重复：菜单的抬头，读屏在字后面念
    let about: Dotted
    let hint: LocalizedStringKey
    var fresh = false
    let edit: () -> Void
    let actions: [RowAction]
    @ViewBuilder let words: Words
    #if os(iOS)
    @State private var width: CGFloat = 0
    #endif
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: edit) {
            words
                .padding(.vertical, MemoryMetrics.rise)
                #if os(macOS)
                .hoverReveal(.bottomTrailing) { MemoryHoverActions(actions: actions) }
                #endif
        }
        .buttonStyle(.row)
        .padding(.horizontal, MemoryMetrics.bleed)
        .rowContainer(.rect(cornerRadius: MemoryMetrics.corner), padding: MemoryMetrics.bleed + Spacing.tight)
        .padding(.horizontal, -MemoryMetrics.bleed)
        .accessibilityLabel(Text(verbatim: line.text))
        .accessibilityValue(about.spoken)
        .background(alignment: .leading) {
            if fresh {
                GlowLayer(look: .lit, color: palette.signatureFill, plays: false, form: .edge(radius: 0))
                    .frame(width: MemoryMetrics.margin).offset(x: -MemoryMetrics.margin).transition(.opacity)
            }
        }
        #if os(macOS)
        .contextMenu { menu }
        #else
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // 长按抬起来的也是一张纸：行自己没有底，不另给的话是几行透明的字压在变暗的纸上
        .contextMenu { menu } lifting: {
            words.padding(.vertical, MemoryMetrics.rise).frame(width: width).padding(.horizontal, MemoryMetrics.bleed).background(palette.paper)
        }
        .rowSwipes(RowSwipes(leading: actions.dropLast(), trailing: actions.suffix(1)), clipped: false)
        #endif
        .accessibilityHint(hint)
        .accessibilityActions { RowActionButtons(actions: [.copy(line.text, workspace)] + actions, place: .spoken) }
    }

    private var menu: some View {
        Section(about.visible) { RowActionButtons(actions: [.copy(line.text, workspace)] + actions, place: .menu) }.menuIcons()
    }
}

/// 记忆的字，末行右端是哪天记的，每条都到同一条线止。
struct MemoryWords: View {
    let line: CueMemoryLine
    let date: String
    let fresh: Bool
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var spacing = Typography.readingLineSpacing
    #else
    private let spacing = MemoryMetrics.spacing
    #endif
    @Environment(\.palette) private var palette

    var body: some View {
        Text("\(Text(unwidowed: line.text))\(room)")
            .font(Typography.reading).lineSpacing(spacing).foregroundStyle(palette.ink)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                Text(verbatim: date).font(Typography.meta).foregroundStyle(fresh ? palette.signature : palette.ink3).fixedSize().yieldsToReveal()
            }
    }

    /// 末行右端空给日期的那一截，放不下就自己折到下一行：字永远不被日期压住，Mac 上也不被换上来的两颗钮压住。
    private var room: Text {
        #if os(macOS)
        MemoryHoverActions.room(2)
        #else
        Text(verbatim: "  " + date.map(String.init).joined(separator: "\u{2060}")).font(Typography.meta).foregroundStyle(.clear)
        #endif
    }
}

#if os(macOS)
/// 指针停着时占着末行右端的圆钮：只有一行字时，离灰底的上、下、右边一样远。
struct MemoryHoverActions: View {
    let actions: [RowAction]

    /// 离灰底的边多远：一行字的灰底高减去钮，上下各一半
    private static let nest = (Typography.readingSize * 1.2 + 2 * MemoryMetrics.rise - ControlSize.compact.height) / 2

    /// 给几颗钮空出的地方，连同与字之间的一道空。
    static func room(_ count: CGFloat) -> Text {
        let width = count * ControlSize.compact.height + (count - 1) * MemoryButton.gap + nest - MemoryMetrics.bleed + Spacing.item
        return Text("\u{200B}\(Text(Image(size: CGSize(width: width, height: 1)) { _ in }))\u{2060}\u{00A0}")
    }

    var body: some View {
        MemoryButtons(actions: actions).padding(.bottom, Self.nest).padding(.trailing, Self.nest - MemoryMetrics.bleed)
    }
}
#endif

/// 正在改的那条：原地抬起来的一张小纸，字还在原来的位置上。回车、点别处就存下，Esc 作罢。
struct MemorySlip: View {
    let line: CueMemoryLine
    @Binding var draft: String
    /// 抬起来停稳了
    let raised: () -> Void
    let save: () -> Void
    let cancel: () -> Void
    let actions: [RowAction]
    @State private var lifted = false
    @FocusState private var focused: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let over = !draft.isEmpty && !CueMemoryLine.fits(draft)
        VStack(alignment: .leading, spacing: Spacing.item) {
            ComposerField(text: $draft, prompt: String(localized: "清空就是忘掉"), label: String(localized: "改这一条"), maxLines: 8, ink: palette.ink, focus: $focused, keys: key)
                #if os(iOS)
                .matchingText()
                .padding(.top, Self.climb)
                #else
                .padding(.horizontal, -GrowingTextView.caretRoom)
                #endif
                .focused($focused)
                .padding(.top, MemoryMetrics.rise).padding(.horizontal, MemoryMetrics.bleed)
            HStack(spacing: MemoryButton.gap) {
                MemoryButtons(actions: actions)
                Spacer(minLength: Spacing.item)
                Group {
                    if over {
                        Text(verbatim: String(localized: "太长了，拆成几条记")).foregroundStyle(palette.failure)
                    } else {
                        Text(Dotted(DateLabel.short(line.createdAt), line.source == .known(.you) ? String(localized: "你说的") : nil)).foregroundStyle(palette.ink3)
                    }
                }
                .font(Typography.meta).lineLimit(1).padding(.trailing, Spacing.item)
                Button(action: save) { SendGlyph(.save(enabled: !over)) }.buttonStyle(PressStyle(.button)).disabled(over)
                    .help("改好了（↩）").accessibilityLabel("改好了")
            }
            .padding(.leading, Self.nest(ControlSize.target)).padding(.trailing, Self.nest(ComposerMetrics.glyphTarget))
            .opacity(lifted ? 1 : 0)
        }
        .padding(.bottom, Self.nest(max(ControlSize.target, ComposerMetrics.glyphTarget)))
        .background { Color.clear.paper(cornerRadius: MemoryMetrics.corner, lifted: true).opacity(lifted ? 1 : 0) }
        .padding(.horizontal, -MemoryMetrics.bleed)
        .contentShape(.rect).onTapGesture { focused = true }
        .onAppear { withAnimation(Motion.nudge) { lifted = true } completion: { raised() } }
        .task {
            // 摆出来的那一帧输入框还没进窗口的响应链
            await NextFrame.wait()
            focused = true
        }
        .onChange(of: focused) { if !focused, workspace.cue.editing?.id == line.id { save() } }
        .onChange(of: draft) { old, new in
            guard new.contains(where: \.isNewline) else { return }
            draft = new.split(whereSeparator: \.isNewline).joined(separator: " ")
            // 软键盘的回车打进来的是一个换行；粘贴进来的几行并成一行，接着改
            if new.count == old.count + 1 { save() }
        }
    }

    private func key(_ key: ComposerKey) -> Bool {
        switch key {
        case .accept: save()
        case .dismiss: cancel()
        default: return false
        }
        return true
    }

    #if os(iOS)
    /// 行高夹到同 `Text` 一样时系统从上面夹，整段高出这么多（模拟器量的）
    private static let climb: CGFloat = 1
    #endif

    /// 圆心落在圆角的圆心上：点按的框这么大的一颗圆，离这张纸的边多远
    private static func nest(_ frame: CGFloat) -> CGFloat { MemoryMetrics.corner - frame / 2 }
}

/// 忘掉时散成网点、记下时从网点里聚出来，从左往右扫过去：同出字、飞着的气泡一套画法（`Halftone`）。
struct MemoryDots: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.textRenderer(DotText(part: phase.isIdentity ? 1 : 0))
    }
}

nonisolated private struct DotText: TextRenderer {
    var part: Double

    var animatableData: Double {
        get { part }
        set { part = newValue }
    }

    /// 扫过去的那道边占整行的几成
    private static let edge = 0.7

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard part < 1 else { return layout.forEach { context.draw($0) } }
        let box = layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
        guard part > 0, !box.isEmpty else { return }
        let columns = Int(box.width / DotField.cell) + 1, rows = Int(box.height / DotField.cell) + 1
        let dots = DotField.paint(columns: columns, rows: rows, pixels: 4, color: Color.Resolved(red: 0, green: 0, blue: 0), levels: [1]) { x, y in
            part * (1 + Self.edge) - Double(x) / Double(columns) * Self.edge > Halftone.bayer(x, y) ? 0 : nil
        }
        context.drawLayer { layer in
            for line in layout { layer.draw(line) }
            layer.blendMode = .destinationIn
            layer.draw(Image(decorative: dots, scale: 1), in: CGRect(origin: box.origin, size: CGSize(width: CGFloat(columns) * DotField.cell, height: CGFloat(rows) * DotField.cell)))
        }
    }
}
