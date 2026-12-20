import CueStore
import SwiftUI

struct BoardLink<Label: View>: View {
    enum Role {
        /// 整张卡点进这个会话
        case card
        /// 卡里还有点进别的会话的块（`part`）：卡本身不做成钮（钮里的钮点不到，点下去是外面那颗），点空处进这个会话
        case holder
        /// 卡里的一块（等你卡里别的步骤）：悬停、按下是那一块的底，不是整张卡
        case part
    }

    let to: SessionState
    var role = Role.card
    @ViewBuilder let label: Label
    @Environment(Workspace.self) private var workspace

    var body: some View {
        // 不在这里挂拖动：卡的拖动由看板挂在外面（`boardDraggable`，宽屏上同时带着会话、能拖进并排的会话格）。里层的拖动先认手势，
        // 只带会话的那份落不进看板的列。
        control
            .accessibilityHint(Text("打开会话"))
    }

    @ViewBuilder private var control: some View {
        switch role {
        case .part:
            Button { open(beside) } label: { label }.buttonStyle(RowStyle())
        case .holder:
            // 读屏把整张卡当一颗钮念，卡里那几块由卡的动作打开（`BoardWaitCard`）
            #if os(macOS)
            label.contentShape(.rect)
                .modifier(PressFeedback(pressed: false, kind: .card))
                .onTapGesture { open(beside) }
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityAction { open(false) }
            #else
            Group {
                if workspace.layout == .wide {
                    label.contentShape(.rect).gesture(SessionTap(action: open))
                } else {
                    label.contentShape(.rect).onTapGesture { open(false) }
                }
            }
            .accessibilityElement(children: .ignore).accessibilityAddTraits(.isButton).accessibilityAction { open(false) }
            #endif
        case .card:
            #if os(macOS)
            Button { open(beside) } label: { label }.buttonStyle(PressStyle(.card))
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
    }

    private var beside: Bool {
        #if os(macOS)
        NSApp.currentEvent?.modifierFlags.contains(.command) == true
        #else
        false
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
