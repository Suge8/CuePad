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
