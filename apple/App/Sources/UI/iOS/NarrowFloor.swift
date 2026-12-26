#if os(iOS)
import SwiftUI

/// 每一页的底边：底栏那一排的图形是裸放的，滚到这里的内容不被一条直线切断，也不清楚地从图形底下穿过：从底栏上方一截（`start`）起慢慢变透，
/// 到图形的上沿剩不到一成、中线几乎淡完，图形四周是空的。列表与对话是同一条线、同一条曲线：
/// 列表的末尾停在这条线上，对话的回复框压着它的上半截；回复框是玻璃，对话照常从它底下透出来。
/// 做法两种，画出来一样：列表盖一层页底色（这一个，`RouteView`），对话用遮罩（`fadesAtPageEnds`，`FloatingReply`）。
/// 列表不用遮罩：遮罩要把整页连同页头的玻璃另画一遍。对话用不了盖颜色：盖在回复框上面会把它染了，Cue 页的底又是天空。
/// 否决过的：对话从回复框的上沿就淡（回复框底下、它与底栏之间空着一截，和列表的那条线对不上）、切在回复框半高处（玻璃是透的，那一刀看得见）；
/// 列表在图形的中线就盖满（短而急，看着是一条压在卡上的色带，不是内容自己变透）。
struct NarrowFloor: View {
    let color: Color

    var body: some View {
        LinearGradient(stops: .fade(color, steep: 8), startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: [.bottom, .horizontal])
            .frame(height: Self.start)
            .allowsHitTesting(false)
            .readerHidden(true)
    }

    /// 淡掉的那一截从哪起：在安全区下沿以上这么高，往下到屏幕底边淡完。比回复框的下沿高出 `Spacing.part`：从回复框的下沿起淡的话，
    /// 到图形上沿还剩五成，项目页的封面图原样亮在三颗图形后面，看不出底栏与内容隔开了。
    static let start = NarrowTabBar.clearance + above
    /// 其中底栏以上的那一段：滚到底要露全的页，页底留这么多
    static let above = Spacing.replyBottom + Spacing.part
}

extension View {
    /// 对话与看板滚出页的那两头淡掉，不被一条直线切断：
    /// 手机的那几格里，滚到底栏那一截淡掉（见 `NarrowFloor`）；往上滚的从页头的玻璃底下照常过去、只在状态栏那一条里淡掉；
    /// iPad 右栏的 Cue 直接待在天上（`SkyGround.window`）：顶上同手机，没有底栏、底下到屏幕边。
    /// 在纸上的（宽屏主区的几块、拉出来的 Cue）到纸边为止，什么都不做。
    func fadesAtPageEnds() -> some View { modifier(PageEndsFade()) }
}

private struct PageEndsFade: ViewModifier {
    @Environment(\.narrowBarClearance) private var narrowClearance
    @Environment(\.skyGround) private var ground
    @Environment(\.statusBarBottom) private var statusBar
    @State private var bottom: CGFloat = 0

    func body(content: Content) -> some View {
        // 右栏没有底栏：同手机上键盘起来、底栏不在时，底下不淡
        if let clearance = narrowClearance ?? (ground == .window ? 0 : nil) {
            content.mask {
                VStack(spacing: 0) {
                    // 对话从页头底下照常过去，只在状态栏那一条里淡：那一条没有玻璃挡着，不淡的话字叠在时间、电量上。
                    // 这是他定的，不是漏了，别改回“到页头下沿之前淡完”（理由在界面口味那一条）
                    LinearGradient(stops: .fade(steep: 4, out: true), startPoint: .bottom, endPoint: .top)
                        .frame(height: statusBar)
                    Color.black
                    // 这里已经按底栏让过底边（`RouteView`）
                    LinearGradient(stops: .fade(steep: 8, out: true), startPoint: .top, endPoint: .bottom)
                        .frame(height: clearance > 0 ? NarrowFloor.start - clearance + bottom : 0)
                }
                .ignoresSafeArea()
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottom = $0 }
        } else {
            content
        }
    }
}
#endif
