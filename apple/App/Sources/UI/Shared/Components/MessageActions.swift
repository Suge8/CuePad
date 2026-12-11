import CueStore
import CueText
import SwiftUI

/// 消息所在的会话里菜单要用的两项（存成灵感放进哪个项目、再改一次写回哪份草稿）：菜单不收整条会话记录，
/// 流式输出时记录每一步都变，收整条的话挂着菜单的每一段话都跟着重建。
nonisolated struct MessageSession: Equatable {
    let id: UUID
    let projectID: UUID?

    init(_ session: SessionState) {
        id = session.id
        projectID = session.projectID
    }
}

struct MessageActions: View {
    let text: String
    let kind: MessageMenu.Kind
    var session: MessageSession?
    var selectText: (() -> Void)?
    var annotate: (() -> Void)?
    var resend: (() -> Void)?
    var remove: (() -> Void)?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let sections = MessageMenu.sections(for: kind)
        ForEach(sections.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(sections[index], id: \.self, content: item)
        }
        .menuIcons()
    }

    @ViewBuilder private func item(_ item: MessageMenu.Item) -> some View {
        switch item {
        case .copy: Button(item.title, icon: item.icon) { workspace.copy(text) }
        case .selectText: if let selectText { Button(item.title, icon: item.icon, action: selectText) }
        case .annotate: if let annotate { Button(item.title, icon: item.icon, action: annotate) }
        case .share: ShareLink(item: kind == .reply ? text : CueFormat.plainText(text)) { Label(item.title, icon: item.icon) }
        case .saveAsIdea:
            if let session {
                Button(item.title, icon: item.icon) {
                    let text = text
                    workspace.attempt { try await workspace.saveReply(text, of: session) }
                }
            }
        case .editAgain: if let session { Button(item.title, icon: item.icon) { editAgain(session) } }
        case .resend:
            if let resend { Button(item.title, icon: item.icon, action: resend) }
        case .remove: if let remove { Button(item.title, icon: item.icon, role: .destructive, action: remove) }
        }
    }

    private func editAgain(_ session: MessageSession) {
        let settings = workspace.services.settings
        var draft = settings.replyDraft(for: session.id)
        draft.append(stored: text)
        settings.setReplyDraft(draft, for: session.id)
    }
}
