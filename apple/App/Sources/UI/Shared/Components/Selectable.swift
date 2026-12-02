import SwiftUI

#if os(iOS)
extension EnvironmentValues {
    @Entry var inlineTextSelection = true
}
#endif

extension View {
    /// 选区用强调色（同输入框）：SwiftUI 按环境里的 tint 画可选中文字的选区，根上那个是墨色（`withPalette`）
    func alwaysSelectable() -> some View { textSelection(.enabled).tint(Color(.accent)) }

    @ViewBuilder func selectable() -> some View {
        #if os(macOS)
        alwaysSelectable()
        #else
        modifier(InlineSelection())
        #endif
    }
}

#if os(iOS)
private struct InlineSelection: ViewModifier {
    @Environment(\.inlineTextSelection) private var enabled

    func body(content: Content) -> some View {
        if enabled { content.alwaysSelectable() } else { content }
    }
}
#endif
