import SwiftUI

struct RiseBehind: ViewModifier, Animatable {
    var shown: CGFloat
    let floats: Bool
    @Environment(\.cardLimit) private var limit

    var animatableData: CGFloat {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View {
        RiseLayout(shown: shown, floats: floats) { content }
            // 矩形裁剪，不用遮罩：遮罩每画一次都要渲染服务另开一遍离屏，卡停着时下面的计时、进展每次换字都付一次
            .clipShape(RiseClip(
                side: floats ? Elevation.lifted.reach : Elevation.lifted.reach * shown,
                top: floats ? limit + Elevation.lifted.reach : Elevation.lifted.reach * shown,
                bottom: shown < 1 ? 0 : Elevation.panel.reach))
    }
}

private nonisolated struct RiseClip: Shape {
    let side: CGFloat
    let top: CGFloat
    /// 升完就不在底边裁：展开的灵感卡影子伸得比缝远，裁了底边是一条直线
    let bottom: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - side, y: rect.minY - top, width: rect.width + 2 * side, height: rect.height + top + bottom))
    }
}

/// 不用转场：拿掉的视图不进排版，占的高当帧就没了，对话照样一跳。页打开时已经在的随页排出来、不升起；没有卡时什么都不排。
/// 曲线是定长的 `Motion.glide`：这一段底栏与对话每帧都要排，弹簧收尾那一两像素还要多排两百多毫秒。
/// 卡与下面回复框（或下一张卡）之间的缝在这里，算在升起的那一截里：缝跟着卡长、跟着收，缝里的影子不被裁掉。
struct DockedCard<Item: Equatable, Card: View>: View {
    let item: Item?
    let gap: CGFloat
    @ViewBuilder let card: (Item) -> Card
    /// 摆着的这一张：摆上时就记下。撤走时才记的话中间有一遍排版没有它，高度先归零再弹回，纸跟着猛地长高一截
    @State private var last: Item?
    @State private var level: CGFloat

    init(_ item: Item?, gap: CGFloat = Spacing.item, @ViewBuilder card: @escaping (Item) -> Card) {
        self.item = item
        self.gap = gap
        self.card = card
        _level = State(initialValue: item == nil ? 0 : 1)
    }

    var body: some View {
        ZStack {
            if let shown = item ?? last {
                GlidingHeight { card(shown).padding(.bottom, gap) }
                    .opacity(Motion.reduced ? level : 1)
                    .modifier(RiseBehind(shown: Motion.reduced ? (item == nil ? 0 : 1) : level, floats: Motion.reduced))
            }
        }
        .onChange(of: item, initial: true) {
            if let item { arrive(item) } else if last != nil { leave() }
        }
    }

    private func arrive(_ item: Item) {
        last = item
        guard level < 1 else { return }
        withAnimation(Motion.glide ?? Motion.fade) { level = 1 }
    }

    private func leave() {
        withAnimation(Motion.glide ?? Motion.fade, completionCriteria: .removed) { level = 0 } completion: {
            if level == 0 { last = nil }
        }
    }
}

/// 摆着的卡里多一行、换一问时，占的高也走过去：一步到位的话对话先跳一截，卡还在半路。改宽是整块重新折行，当场到位。
/// 走到多高由垫在底下的量尺说（里面自己要多高），不量里面此刻占了多高：外层最后摆卡时给的地方就是卡刚报的高，照它量，半路上的高会变成要走到的高，卡停在那里、选项被截住。
private struct GlidingHeight<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var seen: CGSize?
    @Environment(\.cardLimit) private var limit

    var body: some View {
        HeightLayout(limit: limit, seen: seen) {
            Color.clear.onGeometryChange(for: CGSize.self) { $0.size } action: { now in
                withAnimation(seen?.width == now.width ? Motion.glide : nil) { seen = now }
            }
            content
        }
    }
}

private struct HeightLayout: Layout {
    let limit: CGFloat
    /// 量尺上次量到的，只对那个宽算数；没量过、换了宽时照里面的高
    var seen: CGSize?

    var animatableData: CGFloat {
        get { seen?.height ?? 0 }
        set { seen?.height = newValue }
    }

    private func whole(_ width: CGFloat?, _ content: LayoutSubview) -> CGSize {
        let ideal = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: ideal.width, height: min(ideal.height, limit))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = whole(proposal.width, subviews[1])
        let height = if let seen, seen.width == whole.width { seen.height } else { whole.height }
        return CGSize(width: whole.width, height: min(height, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(whole(proposal.width, subviews[1])))
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

extension EnvironmentValues {
    /// 停在回复框上的一张卡至多占对话的一半高
    fileprivate var cardLimit: CGFloat { chatHeight / 2 }
}

struct RiseLayout: Layout {
    let shown: CGFloat
    let floats: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: room(proposal.height)))
        return CGSize(width: proposal.width ?? size.width, height: size.height * shown)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let fit = ProposedViewSize(width: bounds.width, height: room(proposal.height))
        let size = child.sizeThatFits(fit)
        let origin = floats ? CGPoint(x: bounds.minX, y: bounds.maxY - size.height) : bounds.origin
        child.place(at: origin, anchor: .topLeading, proposal: fit)
    }

    private func room(_ offered: CGFloat?) -> CGFloat? {
        guard let offered, shown > 0 else { return nil }
        return (offered / shown).rounded(.up)
    }
}
