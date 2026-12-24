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
    @State private var edit: ReplyNote.Edit?

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let id = ReplyNote.id(of: url) else { return .systemAction }
                edit = services.settings.editReplyNote(id, in: session)
                return .handled
            })
            .environment(\.annotate, Annotate(session: session) { edit = services.settings.editReplyNote(at: $0, in: session) })
            .modifier(NoteDialog(edit: $edit, session: session, order: messages.map(\.id)))
    }
}

private struct NoteDialog: ViewModifier {
    @Binding var edit: ReplyNote.Edit?
    let session: UUID
    let order: [UUID]
    @Environment(AppServices.self) private var services
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .dialog(
                "批注", isPresented: Binding { edit != nil } set: { if !$0 { edit = nil } },
                message: edit.map { "「\(ReplyNote.excerpt($0.note.quote))」" },
                field: DialogField(prompt: "写批注", text: $text), buttons: edit.map(buttons) ?? [])
            .onChange(of: edit) { text = edit?.note.note ?? "" }
    }

    private var written: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func buttons(_ edit: ReplyNote.Edit) -> [DialogButton] {
        let settings = services.settings, session = session, order = order
        let save = DialogButton(title: edit.fresh ? "添加" : "完成", disabled: written.isEmpty) {
            settings.save(edit, text: written, order: order, in: session)
        }
        let cancel = DialogButton(title: "取消", role: .cancel) {}
        guard !edit.fresh else { return [cancel, save] }
        return [DialogButton(title: "删除", role: .destructive) { settings.removeReplyNote(edit.note.id, in: session) }, cancel, save]
    }
}
#endif
