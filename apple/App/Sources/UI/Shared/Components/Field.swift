import SwiftUI

/// 全 App 的系统输入框都经这里。占位字用第三档墨色：系统的占位灰在纸与玻璃上不到 4.5:1。
struct Field: View {
    private let prompt: LocalizedStringResource
    private let label: LocalizedStringResource
    private let text: Binding<String>
    private let axis: Axis
    @Environment(\.palette) private var palette

    /// `label` 是读屏念的名字，占位字说不清这是哪一栏时才另给。
    init(_ prompt: LocalizedStringResource, text: Binding<String>, label: LocalizedStringResource? = nil, axis: Axis = .horizontal) {
        self.prompt = prompt
        self.label = label ?? prompt
        self.text = text
        self.axis = axis
    }

    var body: some View {
        TextField(text: text, prompt: Text(verbatim: String(localized: prompt)).foregroundStyle(palette.ink3), axis: axis) { Text(verbatim: String(localized: label)) }.textTint()
    }
}

extension View {
    /// 文字的选区与光标用系统此刻的强调色（用户没另选时就是 AccentColor 色集），同 AppKit 的文字框。
    /// SwiftUI 按环境里的 tint 画它们，根上那个是墨色（`withPalette`）：选中的字是灰的，看着像没拿到键盘。
    func textTint() -> some View { tint(.accentColor) }
}
