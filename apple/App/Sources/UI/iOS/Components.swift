#if os(iOS)
import CueStore
import SwiftUI
import UIKit

extension View {
    func deskBackground() -> some View { modifier(DeskBackground()) }

    func projectActions(_ project: Project?, cornerRadius: CGFloat) -> some View {
        modifier(ProjectContextMenu(project: project, cornerRadius: cornerRadius))
    }
}

extension View {
    /// 长按菜单带一块浮起的预览（长按预览只经这里）。预览由系统另起一层宿主来排，只带过去外观与字号，不带 App 注入的对象：
    /// 里面读 `Workspace` 这类对象时缺了就是 fatalError。
    func contextMenu(@ViewBuilder menu: @escaping () -> some View, @ViewBuilder lifting preview: @escaping () -> some View) -> some View {
        modifier(LiftedContextMenu(menu: menu, preview: preview))
    }
}

private struct LiftedContextMenu<Menu: View, Preview: View>: ViewModifier {
    let menu: () -> Menu
    let preview: () -> Preview
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        content.contextMenu(menuItems: menu) { preview().environment(workspace).environment(services) }
    }
}

private struct ProjectContextMenu: ViewModifier {
    let project: Project?
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let project {
            content
                .contentShape(.contextMenuPreview, .rect(cornerRadius: cornerRadius))
                .contextMenu { ProjectActions(project: project) }
        } else {
            content
        }
    }
}

private struct DeskBackground: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View { content.scrollContentBackground(.hidden).background(palette.desk) }
}

#endif
