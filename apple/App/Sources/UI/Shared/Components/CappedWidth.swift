import SwiftUI

/// 只有一个子视图：按它的理想宽度排，但不超过 `cap`（超过就在这个宽度里换行，只许一行的截断）。`.frame(maxWidth:)` 做不到：
/// 地方够时它不管内容多短都占满 `cap`（会话胶囊里的分支名后面空出一大截）；表格不接受给的宽（`fixedSize`），格子量的时候没有建议宽度，
/// 它会把子视图按一整行排开再截断。
struct CappedWidth: Layout {
    let cap: CGFloat

    private func offer(_ proposal: ProposedViewSize, _ child: LayoutSubview) -> ProposedViewSize {
        ProposedViewSize(width: min(child.sizeThatFits(.unspecified).width, proposal.width ?? .infinity, cap), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(offer(proposal, $0)) } ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for child in subviews { child.place(at: bounds.origin, proposal: offer(proposal, child)) }
    }
}

/// 只有一个子视图：放不下时跟着变窄，但不窄过 `floor`（五六个字）；本来就更窄的按它自己的宽（`.frame(minWidth:)` 会在短的后面空出一截）。
/// 一行里优先级高的先占地方时，优先级低的靠它留住认得出的一截。
struct FlooredWidth: Layout {
    private static let floor: CGFloat = 80

    private func offer(_ proposal: ProposedViewSize, _ child: LayoutSubview) -> ProposedViewSize {
        ProposedViewSize(width: min(child.sizeThatFits(.unspecified).width, max(Self.floor, proposal.width ?? .infinity)), height: nil)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(offer(proposal, $0)) } ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for child in subviews { child.place(at: bounds.origin, proposal: offer(proposal, child)) }
    }
}
