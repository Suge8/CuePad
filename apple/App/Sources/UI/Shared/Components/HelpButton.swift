import SwiftUI

/// 系统导航栏里的项不用它（栏里建好的项不再跑 `onChange`，开不出来）：用 `BarHelpButton`。
/// 说明只放不影响操作的解释；操作前必须知道的后果写在按钮旁，不收进这里。
/// 触屏上钮本身是 `ControlSize.target` 见方、排版只占看得见的那颗：钮点得到的只是它自己的框，标签外扩的 contentShape 出了框不认（实测，同 `LaneAddButton`）。
struct HelpButton<Content: View>: View {
    var kind = ControlButtonStyle.Kind.round
    var size = ControlSize.compact
    @ViewBuilder var content: Content
    @State private var shown = BubbleSwitch()

    var body: some View {
        Button { shown.toggle() } label: { face }
            .debugOpensHelp { shown.open = true }
            #if os(iOS)
            .buttonStyle(PressStyle(.button))
            .frame(width: size.height, height: size.height)
            #else
            .buttonStyle(ControlButtonStyle(kind: kind, size: size))
            #endif
            .help("说明")
            .accessibilityLabel("说明")
            .bubble($shown) { content }
    }

    #if os(iOS)
    private var face: some View {
        Image(.help).modifier(ControlSurface(kind: kind, size: size))
            .frame(minWidth: ControlSize.target, minHeight: ControlSize.target)
            .contentShape(.rect)
    }
    #else
    private var face: some View { Image(.help) }
    #endif
}
