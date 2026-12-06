#if os(iOS)
import SwiftUI

/// 手机每格根页左上角开合侧栏的钮（`HeadSides`）；侧栏开着时盖在最上面的也是它（`SidebarHead`）。
struct SidebarButton: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Button("侧栏", icon: .sidebar) { workspace.sidebarOpen.toggle() }
            .help(Text("侧栏"))
            .accessibilityIdentifier("narrow-sidebar")
    }
}
#endif
