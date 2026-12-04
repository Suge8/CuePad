import CueStore
import SwiftUI

struct PreviewReplyBar: View {
    let reply: PreviewReply
    let preview: PreviewItem
    let about: String
    let entry: UUID?
    let done: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft = ComposerDraft()
    @State private var writing = false

    var body: some View {
        switch reply {
        case .cue: field(String(localized: "说说这一份"), to: .cue).glass(in: .rect(cornerRadius: Radius.field))
        case .session(let session): note(in: session)
        }
    }

    @ViewBuilder private func note(in session: SessionState) -> some View {
        if let entry {
            let settings = workspace.services.settings
            let said = settings.replyNotes(for: session.id).first { $0.preview == preview.id }?.note ?? ""
            ZStack {
                if writing {
                    PreviewNoteField(prompt: String(localized: "批注这一份"), text: said) {
                        settings.annotate(preview, $0, in: entry, for: session.id)
                    } done: { fold(true) }
                        .id(preview.id)
                        #if os(macOS)
                        .grownInPlace(isPresented: $writing) { fold(true) }
                        #endif
                        .transition(swap)
                } else {
                    Group {
                        if said.isEmpty { Button("回复", icon: .reply) { fold(false) } } else { Button(said, icon: .reply) { fold(false) } }
                    }
                    .lineLimit(1)
                    .buttonStyle(ControlButtonStyle(kind: .quiet))
                    .accessibilityHint("批注这一份，随下一句发出")
                    .help("批注这一份，随下一句发出")
                    .transition(swap)
                }
            }
            .clipShape(.rect(cornerRadius: Radius.field))
            .glass(in: .rect(cornerRadius: Radius.field), interactive: !writing)
            .frame(maxWidth: writing ? nil : 360)
            .onChange(of: preview.id) { writing = false }
        }
    }

    /// 钮与输入框换着住在同一块玻璃里：走的那个先让开（`yield`），玻璃长宽时两样字不叠在一起。
    private var swap: AnyTransition {
        .asymmetric(insertion: Motion.appear(reduceMotion: reduceMotion), removal: .opacity.animation(Motion.yield))
    }

    private func fold(_ folded: Bool) {
        withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { writing = !folded }
    }

    private func field(_ prompt: String, to listener: Listener) -> some View {
        let empty = text.isEmpty
        return HStack(spacing: Spacing.item) {
            Field(.verbatim(prompt), text: $draft.text)
                .textFieldStyle(.plain).font(Typography.body)
                .submitLabel(.send)
                .onSubmit { send(to: listener) }
            Button { send(to: listener) } label: { SendGlyph(empty ? .idle : .ready) }
                .buttonStyle(PressStyle(.button))
                .disabled(empty)
                .accessibilityLabel("发送")
        }
        .padding(.leading, Spacing.block).padding(.trailing, Spacing.item).frame(minHeight: ComposerMetrics.slot)
    }

    private var text: String { draft.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(to listener: Listener) {
        guard !text.isEmpty else { return }
        let line = String(localized: "关于「\(about)」：\(text)")
        workspace.speak(to: listener, from: $draft, content: { _ in line })
        done()
    }
}

private struct PreviewNoteField: View {
    let prompt: String
    @State var text: String
    let keep: (String) -> Void
    let done: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Spacing.item) {
            Field(.verbatim(prompt), text: $text)
                .textFieldStyle(.plain).font(Typography.body)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(done)
            Button(action: done) { SendGlyph(.save(enabled: true)) }
                .buttonStyle(PressStyle(.button))
                .accessibilityLabel("记下")
        }
        .padding(.leading, Spacing.block).padding(.trailing, Spacing.item).frame(minHeight: ComposerMetrics.slot)
        .onAppear { focused = true }
        .onChange(of: focused) { if !focused { done() } }
        .onDisappear { keep(text) }
    }
}
