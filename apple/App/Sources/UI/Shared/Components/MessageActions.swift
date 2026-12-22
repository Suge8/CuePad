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

    var body: some View {
        let sections = MessageMenu.sections(for: kind)
        ForEach(sections.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(sections[index], id: \.self) { MessageAction(item: $0, message: self) }
        }
        .menuIcons()
    }
}

struct MessageAction: View {
    let item: MessageMenu.Item
    let message: MessageActions
    var inBar = false
    @State private var copied: Date?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.onSky) private var onSky

    var body: some View {
        if inBar {
            control.foregroundStyle(copied != nil ? palette.replied : onSky ? palette.ink2 : palette.ink3)
                .accessibilityLabel(Text(copied == nil ? item.name : "已复制"))
                #if os(macOS)
                .help(Text(item.name))
                #endif
        } else {
            control
        }
    }

    @ViewBuilder private var control: some View {
        let title = inBar ? item.name : .verbatim(item.title), text = message.text, session = message.session
        switch item {
        case .copy: if inBar { copyInPlace } else { Button(title, icon: item.icon) { workspace.copy(text) } }
        case .selectText: if let selectText = message.selectText { Button(title, icon: item.icon, action: selectText) }
        case .annotate: if let annotate = message.annotate { Button(title, icon: item.icon, action: annotate) }
        case .share: ShareLink(item: message.kind == .reply ? text : CueFormat.plainText(text)) { Label(title, icon: item.icon) }
        case .saveAsIdea:
            if let session {
                Button(title, icon: item.icon) { workspace.attempt { try await workspace.saveReply(text, of: session) } }
            }
        case .editAgain: if let session { Button(title, icon: item.icon) { editAgain(session) } }
        case .resend: if let resend = message.resend { Button(title, icon: item.icon, action: resend) }
        case .remove: if let remove = message.remove { Button(title, icon: item.icon, role: .destructive, action: remove) }
        }
    }

    private var copyInPlace: some View {
        Button(copied == nil ? item.name : "已复制", icon: copied == nil ? item.icon : .checked) {
            guard workspace.copy(message.text, says: false) else { return }
            copied = .now
            AccessibilityNotification.Announcement(String(localized: "已复制")).post()
        }
        .contentTransition(.symbolEffect(.replace))
        .animation(Motion.fade, value: copied == nil)
        .task(id: copied) {
            guard copied != nil, (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            copied = nil
        }
    }

    private func editAgain(_ session: MessageSession) {
        let settings = workspace.services.settings
        var draft = settings.replyDraft(for: session.id)
        draft.append(stored: message.text)
        settings.setReplyDraft(draft, for: session.id)
    }
}
