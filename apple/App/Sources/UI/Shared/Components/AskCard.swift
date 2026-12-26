import CueStore
import SwiftUI

/// 提问时回复框连同上面的问题与选项合成的那一张纸（`SessionDock`）：外框只有这一层，里面的回复框不再画自己的玻璃（`replyGlass`）。
/// 左沿透一线等你的光（同等你的卡，`StateGlow`），只占选项外面那一道。
struct AskPaper: ViewModifier {
    let asking: Bool
    /// 纸收完才撤：用转场撤走的那块不再跟着排版，问题沉下去时纸停在原来的高
    @State private var laid: Bool
    @State private var level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(asking: Bool) {
        self.asking = asking
        _laid = State(initialValue: asking)
        _level = State(initialValue: asking ? 1 : 0)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.onAskPaper, asking)
            .background {
                if laid {
                    StateGlow(shown: SessionShown(status: .asking), reach: AskMetrics.glow, radius: Radius.field, wide: true)
                        .frame(maxHeight: .infinity)
                        .dockedPaper()
                        .opacity(level)
                }
            }
            .onChange(of: asking) {
                if asking { laid = true }
                withAnimation(Motion.fading(Motion.glide, reduceMotion: reduceMotion)) { level = asking ? 1 : 0 } completion: { if !asking { laid = false } }
            }
            .animation(Motion.fading(Motion.glide, reduceMotion: reduceMotion), value: asking)
    }
}

extension EnvironmentValues {
    @Entry var onAskPaper = false
}

extension View {
    func replyGlass(interactive: Bool = false) -> some View { modifier(ReplyGlass(interactive: interactive)) }
}

private struct ReplyGlass: ViewModifier {
    let interactive: Bool
    @Environment(\.onAskPaper) private var onPaper

    func body(content: Content) -> some View {
        content.glass(in: .rect(cornerRadius: Radius.field), interactive: interactive && !onPaper, drawn: !onPaper)
    }
}

nonisolated enum AskMetrics {
    /// 选项离纸边多远；选项的圆角与纸同心
    static let rim = Spacing.item
    static let radius = Radius.field - rim
    /// 问题、选项、自己写的那句从同一条竖线起
    static let text = rim + Spacing.group
    static let gap = Spacing.tight
    /// 光只在纸边与选项之间那一道里，不伸到选项底下
    static let glow = rim
    static let mark: CGFloat = 20
    #if os(macOS)
    static let row: CGFloat = 40
    #else
    static let row: CGFloat = 48
    #endif
}

/// 问题与选项排在纸的上半截，放不下就在里面滚。`endsPaper`：底下没有自己写的那一行，这一块就到纸的下沿：滚着的选项不从圆角里伸出来。
struct AskScroll<Content: View>: View {
    var endsPaper = false
    @ViewBuilder let content: Content

    var body: some View {
        let end = endsPaper ? Radius.field : 0
        ScrollCap {
            ScrollView { VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading) }.scrollBounceBehavior(.basedOnSize)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.field, bottomLeadingRadius: end, bottomTrailingRadius: end, topTrailingRadius: Radius.field))
    }
}

/// 问题：头一行是问的那句，不论长短都是同一个字号，长了换行；其余几行是补充，小字。
struct AskHeading: View {
    let text: String
    var place: Question.Place?
    @Environment(\.palette) private var palette

    var body: some View {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).map(String.init)
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            VStack(alignment: .leading, spacing: Spacing.tight) {
                if let ask = lines.first { EvenLines { Text(wholeWords: ask).font(Typography.ask).foregroundStyle(palette.ink) } }
                if lines.count > 1 { Text(verbatim: lines[1]).font(Typography.secondary).foregroundStyle(palette.ink2) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .alwaysSelectable()
            .frame(maxWidth: .infinity, alignment: .leading)
            if let place {
                Text(verbatim: "\(place.number)/\(place.count)").font(Typography.gaugeNumber).foregroundStyle(palette.ink3)
                    .accessibilityLabel("第 \(place.number) 题，共 \(place.count) 题")
            }
        }
        .padding(.horizontal, AskMetrics.text).padding(.top, Spacing.block).padding(.bottom, Spacing.group)
    }
}

/// 换行的字每行差不多长，末行不孤零零剩一两个字：行数不变，收到最窄的那个宽。
struct EvenLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(ProposedViewSize(width: narrowest(proposal.width, subviews[0]), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: narrowest(proposal.width, subviews[0]), height: nil))
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        subviews[0].dimensions(in: ProposedViewSize(width: narrowest(proposal.width, subviews[0]), height: nil))[guide]
    }

    private func narrowest(_ width: CGFloat?, _ text: LayoutSubview) -> CGFloat? {
        guard let width, width.isFinite, text.sizeThatFits(.unspecified).width > width else { return width }
        let height = text.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        var low = width / 2, high = width
        while high - low > 2 {
            let middle = (low + high) / 2
            if text.sizeThatFits(ProposedViewSize(width: middle, height: nil)).height > height { low = middle } else { high = middle }
        }
        return high
    }
}

/// 一个选项。选上的整行变墨色；能选几项的行尾有方格，只能选一项的没有。
struct AskOption: View {
    enum Shape { case centered, line, stacked }
    enum Mark: Equatable { case none, open, checked, sending }

    let label: String
    var note: String?
    var key: Int?
    var keyed = false
    let shape: Shape
    let mark: Mark
    let picked: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Spacing.group) {
            if let key {
                Text(verbatim: "\(key)").font(Typography.gaugeNumber)
                    .foregroundStyle(picked ? palette.onAction2 : keyed ? palette.signature : palette.ink3)
            }
            words
            if mark != .none, shape != .centered { tail }
        }
        .padding(.horizontal, Spacing.group).padding(.vertical, Spacing.item)
        .frame(maxWidth: .infinity, minHeight: AskMetrics.row)
        .overlay(alignment: .trailing) { if mark != .none, shape == .centered { tail.padding(.trailing, Spacing.group) } }
        .background(picked ? palette.action : palette.fill, in: .rect(cornerRadius: AskMetrics.radius))
        .contentShape(.rect(cornerRadius: AskMetrics.radius))
    }

    private var words: some View {
        Group {
            if shape == .stacked {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    EvenLines { name }
                    if let note { EvenLines { aside(note) } }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
                    name
                    if let note { aside(note) }
                }
                .lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: shape == .centered ? nil : .infinity, alignment: .leading)
    }

    private var name: some View { Text(wholeWords: label).font(Typography.bodyStrong).foregroundStyle(picked ? palette.onAction : palette.ink) }

    private func aside(_ note: String) -> some View { Text(wholeWords: note).font(Typography.secondary).foregroundStyle(picked ? palette.onAction2 : palette.ink2) }

    private var tail: some View {
        ZStack {
            switch mark {
            case .none: EmptyView()
            case .open: RoundedRectangle(cornerRadius: Radius.chip).strokeBorder(palette.ink3, lineWidth: 1.5).transition(.opacity)
            case .checked: Image(.checked).font(Glyph.small).foregroundStyle(picked ? palette.onAction : palette.ink).transition(Motion.pop(reduceMotion: reduceMotion))
            case .sending: Spinner(.small, on: palette.onAction).transition(.opacity)
            }
        }
        .frame(width: AskMetrics.mark, height: AskMetrics.mark)
    }
}

/// 几个短答案并排、一样宽。要的宽按最长的那个算，放不下由外面换成竖排（`ViewThatFits`）。
struct EvenRow: Layout {
    var spacing = AskMetrics.gap

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let gaps = spacing * CGFloat(max(0, subviews.count - 1))
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let width = proposal.width ?? ideal * CGFloat(subviews.count) + gaps
        let cell = ProposedViewSize(width: max(0, width - gaps) / CGFloat(max(1, subviews.count)), height: nil)
        return CGSize(width: width, height: subviews.map { $0.sizeThatFits(cell).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = (bounds.width - spacing * CGFloat(max(0, subviews.count - 1))) / CGFloat(max(1, subviews.count))
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (cell + spacing), y: bounds.minY), proposal: ProposedViewSize(width: cell, height: bounds.height))
        }
    }
}
