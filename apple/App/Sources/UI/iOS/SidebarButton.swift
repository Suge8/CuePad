#if os(iOS)
import SwiftUI

/// 手机每格根页左上角拉出侧栏的钮（`HeadSides`）。收回不靠钮：往左滑，或点侧栏右边空着的地方。
struct SidebarButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button("侧栏", icon: .sidebar) { workspace.sidebarOpen = true }
            .help(Text("侧栏"))
            .accessibilityIdentifier("narrow-sidebar")
    }
}
#endif
