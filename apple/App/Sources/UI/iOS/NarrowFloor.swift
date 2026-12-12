#if os(iOS)
import SwiftUI

/// 每一页的底边：底栏那一排的图形是裸放的，滚到这里的内容慢慢淡掉、到那排图形的中线淡完，不被一条直线切断，也不从图形底下清楚地穿过。
/// 淡的只是滚过去的那一截，停着的内容不碰：列表的末尾停在底栏上方，从那里往下淡（这一个，盖一层页底色，`RouteView`）；
/// 对话的最新一行停在回复框上方，从回复框的上沿就开始淡（`fadesAtPageEnds`，遮罩，`FloatingReply`）：回复框是玻璃，内容照常从它底下透出来，只是越往下越淡。
/// 否决过对话切在回复框半高处：玻璃是透的，那一刀看得见（被说"直接截断"）；淡的那一截短了也被说突然。
/// 列表不用遮罩：遮罩要把整页连同页头的玻璃另画一遍。对话用不了盖颜色：盖在回复框上面会把它染了，Cue 页的底又是天空。
struct NarrowFloor: View {
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(stops: Self.fade(in: color, steep: 2), startPoint: .top, endPoint: .bottom).frame(height: Self.rise)
            color.ignoresSafeArea(edges: .bottom)
        }
        .frame(height: Self.rise + NarrowTabBar.middle)
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    /// 列表淡掉的那一截多高：从底栏图形的中线到列表末尾停的那条线再上去一档。
    static let rise = NarrowTabBar.clearance - NarrowTabBar.middle + Spacing.replyBottom

    /// 从上到下淡掉的那一截，两头都是平的（看不出从哪一行开始淡）：`color` 从没有渐渐盖满（盖在内容上的页底色），`out` 时反过来、从盖满到没有（遮罩）。
    /// `steep` 越大上半截淡掉得越多：2 是 smoothstep，列表的卡在图形后面慢慢化掉（急了像一层黑涂在卡上）；
    /// 对话用 4，到回复框下沿只剩半成，字与卡的边线不拖到图形上。
    static func fade(in color: Color, steep: Double, out: Bool = false) -> [Gradient.Stop] {
        stride(from: 0.0, through: 1, by: 0.125).map { (t: Double) in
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
    /// 手机的那几格里，滚到回复框底下的那一截到底栏为止（见 `NarrowFloor`），往上滚的到页头下沿之前淡完；
    /// iPad 右侧的 Cue 面板里（`HeaderHost.panel`）只淡顶上：页头是一颗窄胶囊，对话从它两侧一直露到面板顶，到面板的上沿淡完（底下是回复框的玻璃，一直到面板底）。
    /// 别处（宽屏主区的栏）什么都不做。
    func fadesAtPageEnds() -> some View { modifier(PageEndsFade()) }
}

private struct PageEndsFade: ViewModifier {
    @Environment(\.narrowBarClearance) private var narrowClearance
    @Environment(\.headerHost) private var host
    @State private var top: CGFloat = 0

    func body(content: Content) -> some View {
        // 面板里没有底栏：同手机上键盘起来、底栏不在时
        if let clearance = narrowClearance ?? (host == .panel ? 0 : nil) {
            // 这里已经按底栏让过底边（`RouteView`）：遮罩的下沿从让出的那条线再往下探到图形的中线。键盘起来时底栏不在，不淡
            let shown = clearance > 0
            content.mask {
                VStack(spacing: 0) {
                    // 顶上让给页头的那一截里没有整排的玻璃挡着。手机上页头是一颗胶囊加两颗圆钮：对话到页头下沿之前就淡完，从停着的第一行的上沿
                    // （让出的那条线再往下 `ChatLayout.edge`）淡到页头下沿，停着的内容不碰。滑到页头底下的话，半行字从胶囊下沿露出来、
                    // 钮与胶囊之间的缝里夹着字的碎片（被说“半行字压在页头底下露出来”）；再往上，状态栏按天取白字，浅色的气泡滑到底下白字压白底。
                    // 面板里页头是一颗窄胶囊，对话从它两侧露到面板顶、到上沿淡完（不淡的话半行字被面板的上沿切掉）
                    Color.clear.frame(height: head ?? 0)
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .bottom, endPoint: .top)
                        .frame(height: head.map { top - $0 + ChatLayout.edge } ?? top)
                    Color.black
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .top, endPoint: .bottom)
                        .frame(height: shown ? NarrowFloor.rise + ComposerMetrics.slot : 0)
                }
                .padding(.bottom, shown ? NarrowTabBar.middle - clearance : 0)
                .ignoresSafeArea(edges: shown ? [.top, .horizontal] : .all)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { top = $0 }
        } else {
            content
        }
    }

    /// 页头的下沿离屏幕顶多远；面板里是 nil（淡到面板顶）。页自己画的页头底下另让了 `Bars.contentGap`，系统导航栏的下沿就是让出的那条线。
    private var head: CGFloat? {
        switch host {
        case .panel: nil
        case .page: top - Bars.contentGap
        case .navigationBar, .column: top
        }
    }
}
#endif
