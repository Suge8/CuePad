import SwiftUI

/// 宽为 0 的提议不排对话。滚动区的边是它自己的安全区（`safeAreaPadding`），系统排这几层边时先问滚动区按 0 宽的最小尺寸，
/// 滚动区就把整段对话按 0 宽排一遍——一字一行，比按真宽排贵好几倍——连带里面几块按几个中间宽再排；之后才按真宽排。
/// 打开一个长会话时这些没人看的排版占了文字排版的七成（真实库，看板→会话：同一段回答按 0、122、632 各排一次，0 宽那次 94M、真宽 18M）。
/// 0 宽只出自这种最小尺寸的问法：页不会把对话真摆成 0 宽，答 0 对边的排法没有影响（几层边都是固定的边距，不放内容）。
struct ZeroWidthSkip: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width != 0, let child = subviews.first else { return .zero }
        return child.sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
    }
}
