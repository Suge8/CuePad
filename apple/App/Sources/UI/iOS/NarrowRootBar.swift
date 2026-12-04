#if os(iOS)
import SwiftUI

/// 进展、项目两格根页的那一排：左边拉出侧栏；这一页自己的钮由页交给页头（`floatingHeader`），排在右边。
/// 提示盖上页头时它让开（`NoticeBanner`）。
struct NarrowRootBar: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let givesWay = workspace.noticeOnHead
        content.toolbar {
            ToolbarItem(placement: .topBarLeading) {
                SidebarButton().opacity(givesWay ? 0 : 1).allowsHitTesting(!givesWay).readerHidden(givesWay)
            }
        }
        .animation(NoticeBanner.giveWay(givesWay), value: givesWay)
    }
}

struct SidebarButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button("侧栏", icon: .sidebar) { workspace.sidebarOpen = true }
            .help(Text("侧栏"))
            .accessibilityIdentifier("narrow-sidebar")
    }
}
#endif
