#if os(macOS)
import CueEditor
import CueStore
import SwiftUI

/// 往正文里添文件，插在光标那里。同手机的那颗加号
struct CardInsertMenu<Label: View>: View {
    let editing: CardEditing
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button { Task { editing.handle.insert(await FilePicker.files().map(IncomingFile.file)) } } label: { label() }
            .buttonStyle(PressStyle(.button)).accessibilityLabel("添加文件").help("添加文件")
    }
}

extension CardEditing {
    func field(_ card: Card, theme: CueEditorTheme) -> some View {
        var editor = host(card, theme: theme)
        editor.bottomInset = CardEditorBar.clearance(theme)
        return editor.overlay { AttachmentSpotLayer(spot: handle.spot) }
            .overlay(alignment: .bottom) { CardEditorBar(card: card, editing: self, theme: theme) }
    }

    /// 随内容长高的。`submit`：按 ⌘↩
    func fittedField(_ card: Card, theme: CueEditorTheme, submit: @escaping () -> Void) -> some View {
        FittedEditorHost(host: host(card, theme: theme, submit: submit)).overlay { AttachmentSpotLayer(spot: handle.spot) }
    }

    private func host(_ card: Card, theme: CueEditorTheme, submit: (() -> Void)? = nil) -> EditorHost {
        let workspace = workspace
        return EditorHost(
            initialText: { self.text }, theme: theme, handle: handle,
            onChange: { [weak self] in self?.changed($0) },
            selectionActions: [.convertToTasks(from: card, workspace: workspace)],
            onSubmit: submit,
            onError: workspace.fail)
    }
}
#endif
