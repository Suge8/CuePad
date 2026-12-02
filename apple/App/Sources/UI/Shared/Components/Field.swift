import SwiftUI

/// 全 App 的系统输入框都经这里。占位字用第三档墨色：系统的占位灰在纸与玻璃上不到 4.5:1。
/// 选区用强调色（同编辑器与回复框）：SwiftUI 按环境里的 tint 画输入框的选区，根上那个是墨色（`withPalette`），选中的字看着像没拿到键盘。
struct Field: View {
    private let prompt: String
    private let label: String
    private let text: Binding<String>
    private let axis: Axis
    @Environment(\.palette) private var palette

    /// `label` 是读屏念的名字，占位字说不清这是哪一栏时才另给。
    init(_ prompt: String, text: Binding<String>, label: String? = nil, axis: Axis = .horizontal) {
        self.prompt = prompt
        self.label = label ?? prompt
        self.text = text
        self.axis = axis
    }

    var body: some View {
        TextField(text: text, prompt: Text(prompt).foregroundStyle(palette.ink3), axis: axis) { Text(label) }
            .tint(Color(.accent))
    }
}
