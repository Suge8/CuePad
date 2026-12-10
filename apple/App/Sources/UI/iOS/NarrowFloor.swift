#if os(iOS)
import SwiftUI

/// 每一页的底边：底栏那一排的图形是裸放的，滚到这里的内容慢慢淡掉、到那排图形的中线淡完，不被一条直线切断，也不从图形底下清楚地穿过。
/// 淡的只是滚过去的那一截，停着的内容不碰：列表的末尾停在底栏上方，从那里往下淡（这一个，盖一层页底色，`RouteView`）；
/// 对话的最新一行停在回复框上方，从回复框的上沿就开始淡（`fadesAtNarrowBar`，遮罩，`FloatingReply`）：回复框是玻璃，内容照常从它底下透出来，只是越往下越淡。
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
    /// 手机上对话两头淡掉：滚到回复框底下的那一截到底栏为止（见 `NarrowFloor`），滚过页头的到状态栏那一条里。
    /// 不在手机的那几格里（`narrowBarClearance` 为 nil）什么都不做。
    func fadesAtNarrowBar() -> some View { modifier(NarrowFloorFade()) }
}

private struct NarrowFloorFade: ViewModifier {
    @Environment(\.narrowBarClearance) private var clearance
    @State private var statusBar: CGFloat = 0

    func body(content: Content) -> some View {
        if let clearance {
            // 这里已经按底栏让过底边（`RouteView`）：遮罩的下沿从让出的那条线再往下探到图形的中线。键盘起来时底栏不在，不淡
            let shown = clearance > 0
            content.mask {
                VStack(spacing: 0) {
                    // 状态栏那一条里没有玻璃挡着：对话从页头上沿往上很快淡掉，到时间、电量那一行只剩两成。清楚地穿过去的话字与时间叠在一起，
                    // Cue 页白天更糟：状态栏按天取白字，浅色的气泡滑到底下，白字压白底读不出
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .bottom, endPoint: .top)
                        .frame(height: statusBar)
                    Color.black
                    LinearGradient(stops: NarrowFloor.fade(in: .black, steep: 4, out: true), startPoint: .top, endPoint: .bottom)
                        .frame(height: shown ? NarrowFloor.rise + ComposerMetrics.slot : 0)
                }
                .padding(.bottom, shown ? NarrowTabBar.middle - clearance : 0)
                .ignoresSafeArea(edges: shown ? [.top, .horizontal] : .all)
            }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { statusBar = $0 }
        } else {
            content
        }
    }
}
#endif
