#if os(iOS)
import CueStore
import SwiftUI

extension View {
    func replyNotes(session: UUID, messages: [ChatMessage]) -> some View {
        modifier(ReplyNoteLayer(session: session, messages: messages))
    }
}

private struct ReplyNoteLayer: ViewModifier {
    let session: UUID
    let messages: [ChatMessage]
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let id = ReplyNote.id(of: url) else { return .systemAction }
                if let edit = services.settings.editReplyNote(id, in: session) { write(edit) }
                return .handled
            })
            .environment(\.annotate, Annotate(session: session) { write(services.settings.editReplyNote(at: $0, in: session)) })
    }

    private func write(_ edit: ReplyNote.Edit) {
        let settings = services.settings, session = session, order = messages.map(\.id)
        workspace.askLine(.annotate, "写批注", quote: ReplyNote.excerpt(edit.note.quote), text: edit.note.note, lines: ReplyNote.lines) {
            settings.finish(edit, text: $0, order: order, in: session)
        }
    }
}
#endif
