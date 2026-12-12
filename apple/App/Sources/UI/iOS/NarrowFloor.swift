#if os(iOS)
import SwiftUI

/// 每一页的底边：底栏那一排的图形是裸放的，滚到这里的内容不被一条直线切断，也不清楚地从图形底下穿过：从停着的内容的下沿起慢慢变透，
/// 到图形的中线只剩一成半、往下淡完。列表与对话是同一条线、同一条曲线：
/// 列表的末尾停在底栏上方，对话的回复框下沿也在那条线上（`start`）；回复框是玻璃，对话照常从它底下透出来，过了它的下沿才淡。
/// 做法两种，画出来一样：列表盖一层页底色（这一个，`RouteView`），对话用遮罩（`fadesAtPageEnds`，`FloatingReply`）。
/// 列表不用遮罩：遮罩要把整页连同页头的玻璃另画一遍。对话用不了盖颜色：盖在回复框上面会把它染了，Cue 页的底又是天空。
/// 否决过的：对话从回复框的上沿就淡（回复框底下、它与底栏之间空着一截，和列表的那条线对不上）、切在回复框半高处（玻璃是透的，那一刀看得见）；
/// 列表在图形的中线就盖满（短而急，看着是一条压在卡上的色带，不是内容自己变透）。
struct NarrowFloor: View {
    let color: Color

    var body: some View {
        LinearGradient(stops: Self.fade(in: color), startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea(edges: .bottom)
            .frame(height: Self.start)
            .allowsHitTesting(false)
            .readerHidden(true)
    }

    /// 淡掉的那一截从哪起：停着的内容的下沿，在安全区下沿以上这么高；往下到屏幕底边淡完。
    static let start = NarrowTabBar.clearance + Spacing.replyBottom

    /// 从上到下淡掉的那一截，两头都是平的（看不出从哪一行开始淡）：`color` 从没有渐渐盖满（盖在内容上的页底色），`out` 时反过来、从盖满到没有（遮罩）。
    /// `steep` 越大上半截淡掉得越多。页底用 6：到底栏图形的上沿还有七成、中线一成半、下沿淡完，字与卡的边线不清楚地压在裸放的图形上；
    /// 4 时中线还有三成，卡上的小字和图形叠在一起。页顶那一截短，用 4（`PageEndsFade`）。
    static func fade(in color: Color, steep: Double = 6, out: Bool = false) -> [Gradient.Stop] {
        stride(from: 0.0, through: 1, by: 0.0625).map { (t: Double) in
            let left: Double = pow(1 - t, steep) * (1 + steep * t)
            return Gradient.Stop(color: color.opacity(out ? left : 1 - left), location: t)
        }
    }
}

/// 这一页自己把画铺到了屏幕底边（空看板的云海，`boardBlank`）：底栏直接压在画上，不垫页底那层淡出（垫了是悬在半截的一道白雾），
/// 图形的墨按画的明暗取（`NarrowTabBar.overPicture`）。
struct NarrowFloorCovered: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// 对话滚出页的那两头淡掉，不被一条直线切断：
    /// 手机的那几格里，滚过回复框下沿的那一截到屏幕底边淡完（见 `NarrowFloor`），往上滚的到页头下沿之前淡完、页头让开时淡进状态栏那一条；
    /// iPad 右侧的 Cue 面板里（`HeaderHost.panel`）只淡顶上，到面板的上沿淡完（底下是回复框的玻璃，一直到面板底）。
    /// 别处（宽屏主区的栏）什么都不做。
    func fadesAtPageEnds() -> some View { modifier(PageEndsFade()) }
}

private struct PageEndsFade: ViewModifier {
    @Environment(\.narrowBarClearance) private var narrowClearance
    @Environment(\.headerHost) private var host
    @Environment(\.headerLedge) private var ledge
    @State private var top: CGFloat = 0
    @State private var bottom: CGFloat = 0

    func body(content: Content) -> some View {
        // 面板里没有底栏：同手机上键盘起来、底栏不在时，底下不淡
        if let clearance = narrowClearance ?? (host == .panel ? 0 : nil) {
            content.mask {
                VStack(spacing: 0) {
                    // 顶上让给页头的那一截（`top`）里没有整排的玻璃挡着，往上滚的对话在这一截里淡掉。淡到哪由页头说（`headerLedge`）：
                    // 页头挡着时（手机上是一颗胶囊加两颗圆钮）到它的下沿之前淡完，从停着的第一行的上沿（让出的那条线再往下 `ChatLayout.edge`）淡起，
                    // 停着的内容不碰。滑到页头底下的话，半行字从胶囊下沿露出来、钮与胶囊之间的缝里夹着字的碎片（被说“半行字压在页头底下露出来”）。
                    // 没有页头挡着时（会话页往上翻、页头让开了；面板里页头是一颗窄胶囊，对话从它两侧露到面板顶）一直淡到顶：
                    // 手机上到状态栏那一行只剩两成，字不叠在时间上；面板里半行字不被上沿切掉。
                    // 这两种不能混：页头让开了还按它在的时候裁，顶上那一整截是空的，对话像被一块黑挡住（真机上被说“顶部一大片是黑的”）。
                    let clear = ledge.map { max(0, top - $0) } ?? 0
                    Color.clear.frame(height: clear)
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .bottom, endPoint: .top)
                        .frame(height: (ledge == nil ? top : top + ChatLayout.edge) - clear)
                    Color.black
                    // 这里已经按底栏让过底边（`RouteView`）：安全区下沿以上 `replyBottom` 是回复框的下沿，从那里淡到屏幕底边
                    LinearGradient(stops: NarrowFloor.fade(in: .black, out: true), startPoint: .top, endPoint: .bottom)
                        .frame(height: clearance > 0 ? Spacing.replyBottom + bottom : 0)
                }
                .ignoresSafeArea()
                // 页头让开、回来是淡的（`BarFade`、`Yield`），顶上这一截同它错开半拍，不一起换：页头回来时对话先让开（`yield`）、页头晚半拍进来，
                // 页头让开时对话等它淡掉一半再露出来。一起换的话，中间那几帧半透明的字压在半透明的返回钮与胶囊上
                .animation(ledge == nil ? Motion.fade.delay(Motion.Fade.yield) : Motion.yield, value: ledge == nil)
            }
            .onGeometryChange(for: [CGFloat].self) { [$0.safeAreaInsets.top, $0.safeAreaInsets.bottom] } action: { (top, bottom) = ($0[0], $0[1]) }
        } else {
            content
        }
    }
}
#endif
