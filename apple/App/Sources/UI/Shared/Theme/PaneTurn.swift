import SwiftUI

extension Motion {
    static func turn(from edge: HorizontalEdge) -> AnyTransition {
        spatial(.modifier(active: TurnPage(progress: 0, shift: Turn.offset(edge)), identity: TurnPage(progress: 1, shift: Turn.offset(edge))))
    }
}

private struct TurnPage: ViewModifier, Animatable {
    var progress: CGFloat
    let shift: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        TurnHeight(factor: progress) { content.modifier(TurnLook(progress: progress, shift: shift)) }
    }
}

/// 翻页时一页的样子，两页各走各的、只看自己到了几成：走的先淡完、来的才露出来（`Motion.Turn.opacity`），中途反向也不叠字。
private struct TurnLook: ViewModifier, Animatable {
    var progress: CGFloat
    let shift: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.offset(x: shift * (1 - progress)).opacity(Motion.Turn.opacity(progress))
    }
}

/// 否决了 `ZStack`：它取较高的那页，两页各报一半高时容器塌下去一截再长回来。
struct TurnStack: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(proposal) }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: proposal.height)) }
    }
}

private struct TurnHeight: Layout {
    let factor: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height * factor)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
    }
}

extension View {
    func paneTurn(_ index: Int, of selected: Int) -> some View { modifier(PaneTurn(index: index, selected: selected)) }

    /// 同一处换着露的两样：走的先淡完、来的才露出来，字不叠；读屏只读露着的那样。
    func turns(_ shown: Bool) -> some View { turnFade(shown).readerHidden(!shown) }

    /// 只有淡的那一半：按钮标签里的两样用它，`readerHidden` 的容器会把字挡在按钮的名字之外。
    func turnFade(_ shown: Bool) -> some View { turnFade(shown ? 1 : 0) }

    /// 手指拉着走到哪淡到哪的：给露出几成。
    func turnFade(_ progress: CGFloat) -> some View { modifier(TurnFade(progress: progress)) }
}

private struct TurnFade: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View { content.opacity(Motion.Turn.opacity(progress)) }
}

private struct PaneTurn: ViewModifier {
    let index: Int
    let selected: Int

    func body(content: Content) -> some View {
        let shown = index == selected
        content
            .modifier(TurnLook(progress: shown ? 1 : 0, shift: Motion.Turn.offset(index < selected ? .leading : .trailing)))
            .allowsHitTesting(shown)
            .readerHidden(!shown)
    }
}
