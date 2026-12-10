import CueStore
import SwiftUI

struct BoardLink<Label: View>: View {
    let to: SessionState
    @ViewBuilder let label: Label
    @Environment(Workspace.self) private var workspace

    var body: some View {
        // 不在这里挂拖动：卡的拖动由看板挂在外面（`boardDraggable`，宽屏上同时带着会话、能拖进并排的会话格）。里层的拖动先认手势，
        // 只带会话的那份落不进看板的列。
        control
            .accessibilityHint(Text("打开会话"))
    }

    @ViewBuilder private var control: some View {
        #if os(macOS)
        Button { open(NSApp.currentEvent?.modifierFlags.contains(.command) == true) } label: { label }
            .buttonStyle(PressStyle(.card))
        #else
        if workspace.layout == .wide {
            label.contentShape(.rect)
                .gesture(SessionTap(action: open))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { open(false) }
        } else {
            Button { open(false) } label: { label }.buttonStyle(PressStyle(.card))
        }
        #endif
    }

    private func open(_ beside: Bool) {
        workspace.openSession(to.id, sessionID: to.sessionID, in: beside ? .aside : .main)
    }
}

struct OpenSessionBeside: View {
    let session: SessionState
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.layout == .wide, !workspace.shownSessions.contains(where: { $0.sessionID == session.sessionID }) {
            Button(LocalizedStringResource("并排打开", table: "Menu"), icon: .rightColumn) { workspace.openSession(session.id, sessionID: session.sessionID, in: .aside) }
        }
    }
}
