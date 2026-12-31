import CueStore
import SwiftUI

/// 对话里你说的一句。还没读到的多半是输入框上的水滴（`DropTray`）；Cue 替你说的、叫它来的会话说的、水滴摆不下的留在这里，底下写它怎么了。
struct SpeechBubble: View {
    struct Underway {
        let said: Said
        let stage: SpeechStage
        /// 退回来的字放回哪个输入框
        let box: Binding<ComposerDraft>
    }

    let id: UUID
    let text: String
    let underway: Underway?
    var fromCue = false
    var caller: ChatCaller?
    let look: BubbleLook
    var acts = Acts.platform
    let actions: MessageActions

    var body: some View {
        VStack(alignment: .trailing, spacing: look.statusSpacing) {
            UserBubble(id: id, stored: text, look: look, stage: underway?.stage, fromCue: fromCue, caller: caller, menu: acts == .menu ? actions : nil)
            if let underway { SpeechNote(said: underway.said, stage: underway.stage, box: underway.box, look: look) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        #if os(macOS)
        .gapBar(acts == .bar ? actions : nil)
        #endif
    }
}

extension Workspace {
    /// 在途的一句能做什么：对话里的与水滴同一份
    func actions(on said: Said, _ stage: SpeechStage, from session: MessageSession?, box: Binding<ComposerDraft>) -> MessageActions {
        guard case .request = said else { return MessageActions(text: said.text, kind: .cue) }
        let kind: MessageMenu.Kind = if case .unconfirmed = stage { .unconfirmed } else { .outgoing(failed: stage.failed) }
        return MessageActions(
            text: said.text, kind: kind, session: session,
            resend: { self.resend(said, restoringInto: box) }, remove: { self.remove(said) })
    }
}
