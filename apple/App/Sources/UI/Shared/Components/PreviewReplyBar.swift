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
            // 钮一直在：玻璃缩回时新插进来的视图按缩小中的玻璃左上角定位，字会先贴左边再回中；常驻的钮在玻璃里的位置与玻璃一起插值，全程居中
            ZStack {
                Group {
                    if said.isEmpty { Button("回复", icon: .reply) { fold(false) } } else { Button(said, icon: .reply) { fold(false) } }
                }
                .lineLimit(1)
                .buttonStyle(ControlButtonStyle(kind: .quiet))
                .accessibilityHint("批注这一份，随下一句发出")
                .help("批注这一份，随下一句发出")
                .animation(writing ? Motion.yield : Motion.fading(Motion.nudge, reduceMotion: reduceMotion)) { $0.opacity(writing ? 0 : 1) }
                .allowsHitTesting(!writing)
                .readerHidden(writing)
                if writing {
                    PreviewNoteField(prompt: String(localized: "批注这一份"), text: said) {
                        settings.annotate(preview, $0, in: entry, for: session.id)
                    } done: { fold(true) }
                        .id(preview.id)
                        #if os(macOS)
                        .grownInPlace(isPresented: $writing) { fold(true) }
                        #endif
                        .transition(.asymmetric(insertion: Motion.appear(reduceMotion: reduceMotion), removal: .opacity.animation(Motion.yield)))
                }
            }
            .clipShape(.rect(cornerRadius: Radius.field))
            .glass(in: .rect(cornerRadius: Radius.field), interactive: !writing)
            .frame(maxWidth: writing ? nil : 360)
            .onChange(of: preview.id) { writing = false }
        }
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
