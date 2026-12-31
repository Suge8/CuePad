#if os(macOS)
import SwiftUI

struct NewInputPanel: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let from = workspace.press.source.rect
        return content
            .panel(item: Bindable(workspace).newSession, style: .bare(from: from)) { NewSessionInput(start: $0).frame(width: Self.width) }
            .panel(item: Bindable(workspace).newTask, style: .bare(from: from)) { NewTaskInput(start: $0).frame(width: Self.width) }
    }

    private static let width: CGFloat = 480
}
#endif
