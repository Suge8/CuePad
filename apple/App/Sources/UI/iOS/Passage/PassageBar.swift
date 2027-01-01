#if os(iOS)
import SwiftUI

/// 选中的一段在哪、能对它做什么：`PassagePick` 报上来，滚动容器（`passageBar`）照着摆那一条。
struct PassageOffer {
    let picked: Anchor<CGRect>
    let copy: () -> Void
    let annotate: (() -> Void)?

    struct Key: PreferenceKey {
        static var defaultValue: PassageOffer? { nil }
        static func reduce(value: inout PassageOffer?, nextValue: () -> PassageOffer?) { value = value ?? nextValue() }
    }
}

extension View {
    /// 挂在滚动容器上：选区不管怎么挪（滚动、上面的内容变高、转屏），这一条都在同一次排版里跟着它；挂在选区旁会被后面的消息盖住。
    func passageBar() -> some View {
        overlayPreferenceValue(PassageOffer.Key.self) { offer in
            ZStack {
                if let offer {
                    GeometryReader { proxy in
                        OverReply(picked: proxy[offer.picked]) { PassageBar(copy: offer.copy, annotate: offer.annotate) }
                    }
                    .transition(.opacity)
                }
            }
            .animation(Motion.fade, value: offer == nil)
        }
    }
}

private struct OverReply<Bar: View>: View {
    let picked: CGRect
    @ViewBuilder let bar: Bar
    @Environment(\.replySeat) private var seat

    var body: some View { BesidePicked(picked: picked, bottom: seat.height) { bar } }
}

/// 摆在选区上面，放不下就放下面
private struct BesidePicked: Layout {
    let picked: CGRect
    let bottom: CGFloat
    private static let gap = Spacing.block

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bar = subviews.first else { return }
        let size = bar.sizeThatFits(.unspecified)
        let left = Spacing.page, right = bounds.width - Spacing.page - size.width
        let top = Spacing.item, low = bounds.height - bottom - Spacing.item - size.height
        let above = picked.minY - Self.gap - size.height
        let y = above >= top ? above : min(picked.maxY + Self.gap, low)
        bar.place(at: CGPoint(x: bounds.minX + max(left, min(picked.midX - size.width / 2, right)), y: bounds.minY + y), proposal: ProposedViewSize(size))
    }
}

/// 不用系统的 `UIEditMenuInteraction`：它横排的那条只画字，`UIAction` 给了图、`preferredElementSize` 换哪一档都不画图标。
private struct PassageBar: View {
    let copy: () -> Void
    let annotate: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 0) {
            item("复制", icon: .copy, action: copy)
            if let annotate {
                Rectangle().fill(palette.hair).frame(width: 1, height: Spacing.block)
                item("批注", icon: .annotate, action: annotate)
            }
        }
        .foregroundStyle(palette.ink)
        .glass(in: .capsule, interactive: true)
    }

    private func item(_ title: LocalizedStringResource, icon: Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, icon: icon)
                .font(Typography.secondary).lineLimit(1).fixedSize()
                .padding(.horizontal, Spacing.block).frame(height: ControlSize.target)
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }
}
#endif
