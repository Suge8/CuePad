import SwiftUI

/// 对话至少排满一屏（`screen` 这么高），不满时整段贴着底：滚动区里的内容从不比可见区矮，画面停在哪只由滚动位置说了算。
/// 量与摆提同一个尺寸。否决的方案：垫一块一屏高的空白、用 `ZStack` 对齐——它摆的时候换成量出的高再提，是没量过的提议，整段文字又排一遍，滚动时主线程指令多一成半。
///
/// 宽为 0 的提议不排对话。滚动区的边是它自己的安全区（`safeAreaPadding`），系统排这几层边时先问滚动区按 0 宽的最小尺寸，
/// 滚动区就把整段对话按 0 宽排一遍——一字一行，比按真宽排贵好几倍——连带里面几块按几个中间宽再排；之后才按真宽排。
/// 打开一个长会话时这些没人看的排版占了文字排版的七成（真实库，看板→会话：同一段回答按 0、122、632 各排一次，0 宽那次 94M、真宽 18M）。
/// 0 宽只出自这种最小尺寸的问法：页不会把对话真摆成 0 宽，答 0 对边的排法没有影响（几层边都是固定的边距，不放内容）。
struct ChatFill: Layout {
    let screen: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width != 0, let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(proposal)
        return CGSize(width: size.width, height: max(size.height, screen))
    }

    // 从上沿量，不从底边：滚动区把总高对齐到整点，按底边摆的话内容一帧帧变高时上沿跟着差半点来回错
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: CGPoint(x: bounds.minX, y: bounds.minY + max(0, screen - child.sizeThatFits(proposal).height)), proposal: proposal)
    }
}
