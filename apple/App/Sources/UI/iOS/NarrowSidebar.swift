#if os(iOS)
import SwiftUI

/// 手机的侧栏：宽屏会话条的那几样（等你的会话、项目与它们的会话、底下那排全局的钮与额度），同一套组件（`RailSessions`、`RailTools`）；
/// 顶上那两格（Cue、进展）在手机是底栏，这里不再放。
/// 没有自己的板：压在蒙住那一页的一片天色上（`NarrowRoot` 的 `SidebarVeil`）。只占左边一列，右边空着、不接点按（落到底下那层上，收回）。
struct NarrowSidebar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        VStack(spacing: Chrome.groupGap) {
            RailSessions(data: services.sessionFeed.rail, marked: Set(workspace.shownSessions.compactMap(\.sessionID)), page: workspace.mainRoute, waitingCap: 3) { session, _ in
                workspace.openSession(session.id, sessionID: session.sessionID)
            }
            // 顶上是状态栏、没有栏头：列表滚上去时淡出，停在顶上时第一行在淡出的那一截底下
            .contentMargins(.top, Chrome.fade, for: .scrollContent)
            .fades(.top)
            RailTools()
        }
        .padding(.bottom, Spacing.item)
        // 比宽屏会话条多让一档：手机屏幕是圆角，选中行的底贴着边
        .padding(.horizontal, Chrome.gutter + Spacing.tight)
        .rowContainer(.rect)
        .environment(\.afloat, true)
        .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in NarrowSlide.reach(in: width) }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAction(.escape) { workspace.sidebarOpen = false }
    }
}
#endif
