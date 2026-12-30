#if os(iOS)
import SwiftUI

/// 每一页的底边：底栏那一排的图形是裸放的，滚到这里的内容不被一条直线切断，也不清楚地从图形底下穿过：从底栏上方一截（`above`）起慢慢变透，
/// 到图形的上沿剩不到一成、中线几乎淡完，图形四周是空的。列表与对话是同一条线、同一条曲线：
/// 列表的末尾停在这条线上，对话的回复框压着它的上半截；回复框是玻璃，对话照常从它底下透出来。
/// 做法两种，画出来一样：列表盖一层页底色（这一个，`RouteView`），对话用遮罩（`fadesAtPageEnds`，`FloatingReply`）。
/// 列表不用遮罩：遮罩要把整页连同页头的玻璃另画一遍。对话用不了盖颜色：盖在回复框上面会把它染了，Cue 页的底又是天空。
/// 否决过的：对话从回复框的上沿就淡（回复框底下、它与底栏之间空着一截，和列表的那条线对不上）、切在回复框半高处（玻璃是透的，那一刀看得见）；
/// 列表在图形的中线就盖满（短而急，看着是一条压在卡上的色带，不是内容自己变透）。
struct NarrowFloor: View {
    let color: Color

    var body: some View {
        LinearGradient(stops: Self.fade(in: color), startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: [.bottom, .horizontal])
            .frame(height: Self.above)
            .allowsHitTesting(false)
            .readerHidden(true)
    }

    /// 淡掉的那一截从哪起：在底栏以上这么高，往下到屏幕底边淡完；滚到底要露全的页，页底留这么多。比回复框的下沿高出 `Spacing.part`：
    /// 从回复框的下沿起淡的话，到图形上沿还剩五成，项目页的封面图原样亮在三颗图形后面，看不出底栏与内容隔开了。
    static let above = Spacing.replyBottom + Spacing.part

    /// 从上到下淡掉的那一截，两头都是平的（看不出从哪一行开始淡）：`color` 从没有渐渐盖满（盖在内容上的页底色），`out` 时反过来、从盖满到没有（遮罩）。
    /// `steep` 越大上半截淡掉得越多。页底用 8：到底栏的上沿剩一成多、图形的上沿不到一成、中线几乎没有。页顶那一截短，用 4（`PageEndsFade`）。
    static func fade(in color: Color, steep: Double = 8, out: Bool = false) -> [Gradient.Stop] {
        stride(from: 0.0, through: 1, by: 0.0625).map { (t: Double) in
            let left: Double = pow(1 - t, steep) * (1 + steep * t)
            return Gradient.Stop(color: color.opacity(out ? left : 1 - left), location: t)
        }
    }
}

/// 这一页自己把天铺到了屏幕的哪一头，页自己报、`RouteView` 记到 `Workspace.pictures`：
/// 铺到底边（空看板的云海 `boardBlank`、没有待办的那一页天）：底栏直接压在画上，不垫页底那层淡出（垫了是悬在半截的一道白雾），图形的墨按画的明暗取（`NarrowTabBar`）；
/// 铺到顶边（待办页的天 `TodoSky`）：状态栏的字按那一截天的明暗取（`NarrowRoot`），页顶不垫系统那层雾。
struct PagePicture: OptionSet, Hashable {
    let rawValue: Int
    static let floor = PagePicture(rawValue: 1)
    static let top = PagePicture(rawValue: 2)
}

struct PagePictured: PreferenceKey {
    static let defaultValue = PagePicture()
    static func reduce(value: inout PagePicture, nextValue: () -> PagePicture) { value.formUnion(nextValue()) }
}

extension View {
    /// 对话滚出页的那两头淡掉，不被一条直线切断：
    /// 手机的那几格里，滚到底栏那一截淡掉（见 `NarrowFloor`）；往上滚的从页头的玻璃底下照常过去、只在状态栏那一条里淡掉；
    /// iPad 右栏的 Cue 直接待在天上（`SkyGround.window`）：顶上同手机，没有底栏、底下到屏幕边。
    /// 在纸上的（宽屏主区的几块、拉出来的 Cue）到纸边为止，什么都不做。
    func fadesAtPageEnds() -> some View { modifier(PageEndsFade()) }
}

private struct PageEndsFade: ViewModifier {
    @Environment(\.narrowBar) private var bar
    @Environment(\.skyGround) private var ground
    @Environment(\.statusBarBottom) private var statusBar
    @State private var bottom: CGFloat = 0

    func body(content: Content) -> some View {
        // 右栏没有底栏：同手机上键盘起来、底栏不在时，底下不淡
        if let bar = bar?.up ?? (ground == .window ? false : nil) {
            content.mask {
                VStack(spacing: 0) {
                    // 对话从页头底下照常过去，只在状态栏那一条里淡：那一条没有玻璃挡着，不淡的话字叠在时间、电量上。
                    // 这是他定的，不是漏了，别改回“到页头下沿之前淡完”（理由在界面口味那一条）
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .bottom, endPoint: .top)
                        .frame(height: statusBar)
                    Color.black
                    LinearGradient(stops: NarrowFloor.fade(in: .black, out: true), startPoint: .top, endPoint: .bottom)
                        .frame(height: bar ? NarrowFloor.above + bottom : 0)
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
