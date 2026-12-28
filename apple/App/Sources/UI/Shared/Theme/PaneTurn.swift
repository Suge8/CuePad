import SwiftUI

extension Motion {
    static func turn(from edge: HorizontalEdge) -> AnyTransition {
        spatial(.modifier(active: TurnPage(progress: 0, shift: Turn.offset(edge)), identity: TurnPage(progress: 1, shift: Turn.offset(edge))))
    }
}

/// 一行里会换内容、会有会没的一格。换（`shows` 变了）时前半程旧的在原处退干净、地方同时让足，后半程新的才露、多出来的才收回：
/// 看得见的字一直有整格的地方，旁边的字跟着格子让，谁也不压谁。`shows` 是 nil 时不占地方，所以与邻居的间距写在内容里，随它来去。
/// 上一份自己留着、不用移除的转场：系统把正在移除的当场撤出排版，旁边的字会从它身上走过去。
struct TurnCell<ID: Hashable, Content: View>: View {
    let shows: ID?
    var alignment = Alignment.leadingFirstTextBaseline
    @ViewBuilder let content: Content
    @State private var seats = TurnSeats<ID, Content>()

    var body: some View {
        ZStack(alignment: alignment) {
            ForEach(seats.turned(to: shows, content), id: \.id) { seat in
                let shown = seat.id == shows
                seat.content
                    .modifier(TurnSeat(progress: shown ? 1 : 0))
                    .allowsHitTesting(shown).readerHidden(!shown)
                    .transition(.asymmetric(insertion: .modifier(active: TurnSeat(progress: 0), identity: TurnSeat(progress: 1)), removal: .identity))
            }
        }
        // 所在的行正在换位时，新来的跟着这一格走，不直接站到终点
        .geometryGroup()
        .transaction(value: shows) { if Motion.reduced { $0.animation = Motion.fade } }
    }
}

/// 一格里此刻的一份与上一份
private final class TurnSeats<ID, Content> {
    typealias Seat = (id: ID, content: Content)
    private var was: Seat?, now: Seat?

    /// 同一份内容问几遍都一样，排版重算不多翻一次
    func turned(to id: ID?, _ content: Content) -> [Seat] where ID: Equatable {
        if let now, now.id != id { (was, self.now) = (now, nil) }
        if let id {
            now = (id, content)
            if was?.id == id { was = nil }
        }
        return [was, now].compactMap(\.self)
    }
}

private struct TurnSeat: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // 减弱动态效果时旁边的字不滑，两份都看不见的那一刻一次到位
        TurnSize(width: Motion.reduced ? (progress < 0.5 ? 0 : 1) : Motion.Turn.room(progress)) { if progress > 0 { content } }.opacity(Motion.Turn.opacity(progress))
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
        TurnSize(height: progress) { content.modifier(TurnLook(progress: progress, shift: shift)) }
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

private struct TurnSize: Layout {
    var width: CGFloat = 1
    var height: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(proposal) else { return .zero }
        return CGSize(width: size.width * width, height: size.height * height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width == 1 ? bounds.width : proposal.width, height: proposal.height))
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
