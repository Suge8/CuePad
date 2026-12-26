#if os(macOS)
import SwiftUI

/// 会话条开着时它与红绿灯裸放在会话条顶上；收起时落在最左那块上，对话会从底下滚过去，垫一颗同栏头胶囊一样的玻璃，连红绿灯一起托住。
struct SidebarToggle: View {
    let sizes: WideMetrics
    @Environment(Workspace.self) private var workspace

    private static let lights = Chrome.lead - Spacing.item

    var body: some View {
        let bare = workspace.railShown(sizes)
        Button("显示或隐藏侧栏", icon: .sidebar) { workspace.toggleRail(sizes) }
            .labelStyle(.iconOnly)
            .buttonStyle(ControlButtonStyle(kind: .icon, size: .compact))
            .railWaitingDot(hidden: !bare)
            .help(Text("显示或隐藏侧栏（⌃⌘S）"))
            .padding(.leading, Chrome.toggle - Self.lights).padding(.trailing, Spacing.tight)
            .frame(height: Chrome.control)
            .glass(in: .capsule, ink: bare ? .bare : .frosted)
            .animation(Motion.fade, value: bare)
            .padding(.leading, Self.lights)
            .frame(height: Chrome.band)
    }
}
#endif
