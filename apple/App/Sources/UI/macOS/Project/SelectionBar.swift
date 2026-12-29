#if os(macOS)
import SwiftUI

/// 删除不用单独的 ⌫：没有修饰键的快捷键会先于浮层里的输入框接到退格；带 ⌘ 的在浮层开着时不交给窗口（`PanelHost`）。
struct SelectionBar: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let presses = workspace.presses
        let count = presses.selected.count
        HStack(spacing: Spacing.block) {
            Text("已选 \(count) 条").font(Typography.secondaryBold).foregroundStyle(palette.ink)
            Button("全选") { presses.selectAll() }
                .keyboardShortcut("a")
                .disabled(Set(presses.selectable).isSubset(of: presses.selected))
            Spacer(minLength: Spacing.item)
            Button("完成") { presses.clearSelection() }
                .keyboardShortcut(.cancelAction)
            Menu("移到", icon: .folder) {
                if let project = workspace.currentProject {
                    MoveItems(ideas: Array(presses.selected), project: project, folder: workspace.currentFolder) { presses.clearSelection() }
                }
            }
            .menuStyle(ButtonMenu()).fixedSize()
            .disabled(count == 0)
            Button(role: .destructive) { delete() } label: {
                Label("删除", icon: .trash)
                    .font(Typography.secondaryBold).foregroundStyle(palette.onFill)
                    .padding(.horizontal, Spacing.inset).frame(height: 32)
                    .background(palette.failureFill, in: .capsule)
                    .pressFace(.capsule)
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(count == 0)
            .help("删除选中的 \(count) 条（⌘⌫），可撤销")
        }
        .buttonStyle(PressStyle())
        .font(Typography.secondary)
        .foregroundStyle(palette.ink2)
        .padding(.leading, Spacing.panel).padding(.trailing, Spacing.item)
        .frame(width: 460, height: 48)
        .glass(in: .capsule, interactive: true)
    }

    private func delete() {
        let ids = Array(workspace.presses.selected)
        workspace.presses.clearSelection()
        workspace.attempt { try await workspace.trash(ids) }
    }
}
#endif
