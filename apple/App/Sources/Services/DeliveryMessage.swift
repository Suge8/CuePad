#if os(macOS)
import CueStore
import CueBridge
import Foundation

enum DeliveryMessage {
    enum Sender {
        /// 他说的，或 Cue 替他说的。`calls`：他点了名，这条会话能照着去叫（自己就是叫来帮忙的不能接着往下叫，`CallRefusal.helping`）
        case user(calls: Bool)
        /// 别的会话问的（`cuepad ask`），值是发问那条会话的名字
        case peer(String)
        /// 叫它来帮忙的那条会话说的（`cuepad call`）
        case caller(String)
    }

    /// 正文之外 CuePad 加的那一行：谁问的、谁叫来的（`AskNote`），或他点了名、怎么叫它们来（`SessionBrief.calls`）。
    static func make(_ stored: String, request: DeliveryRequest, session: Session, files: AttachmentFiles, from sender: Sender, brief: SessionBrief) throws -> SessionMessage {
        let content = SendContent(stored: stored), seesImages = session.capabilities.contains(.images)
        var text = try content.agentText(from: files, imagesAsFiles: !seesImages).trimmingCharacters(in: .whitespacesAndNewlines)
        var policy: SendPolicy = request.isFromCue ? .cue : .user
        switch sender {
        case .peer(let name): (text, policy) = (AskNote.line(from: name) + "\n" + text, .peer(askedAt: request.createdAt))
        case .caller(let name): (text, policy) = (text + "\n" + AskNote.called(by: name), .caller)
        case .user(let calls):
            let named = calls ? AgentMention.agents(in: text) : []
            if !named.isEmpty { text += "\n" + brief.calls(named, ticket: request.id) }
        }
        return SessionMessage(
            text: text, images: seesImages ? try content.messageImages(from: files) : [], deliveryID: request.id.uuidString, policy: policy)
    }
}
#endif
