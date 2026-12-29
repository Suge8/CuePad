#if os(macOS)
import CueStore
import CueBridge
import CueText
import Foundation

enum DeliveryMessage {
    enum Sender {
        /// 他说的，或 Cue 替他说的。`calls`：他点了名，这条会话能照着去叫（自己就是叫来帮忙的不能接着往下叫，`CallRefusal.helping`）
        case user(calls: Bool)
        /// 叫它来帮忙的那条会话说的（`cuepad call`），值是那条会话的名字
        case caller(String)
    }

    /// 正文之外 CuePad 加的几行（`AgentNote`）：他说的作品是哪一份（已写在 `stored` 末尾）；谁叫它来的，或他点了名、怎么叫它们来（`SessionBrief.calls`）；它还没读到的任务改动（`changed`）。
    static func make(_ stored: String, request: DeliveryRequest, session: Session, files: AttachmentFiles, from sender: Sender, changed: [UUID], brief: SessionBrief) throws -> SessionMessage {
        let said = AgentNote.removed(from: stored), content = SendContent(stored: said), seesImages = session.capabilities.contains(.images)
        var text = try content.agentText(from: files, imagesAsFiles: !seesImages).trimmingCharacters(in: .whitespacesAndNewlines)
        text += try CueFormat.linked(String(stored.dropFirst(said.count))) { key, _ in
            guard let file = files.fileURL(for: key) else { throw SendError.attachmentUnavailable(key) }
            return file.path(percentEncoded: false)
        }
        var policy: SendPolicy = request.isFromCue ? .cue : .user
        switch sender {
        case .caller(let name): (text, policy) = (text + "\n" + AgentNote.called(by: name), .caller)
        case .user(let calls):
            let named = calls ? AgentMention.agents(in: text) : []
            if !named.isEmpty { text += "\n" + brief.calls(named, ticket: request.id) }
        }
        if !changed.isEmpty { text += "\n" + brief.changed(changed) }
        return SessionMessage(
            text: text, images: seesImages ? try content.messageImages(from: files) : [], deliveryID: request.id.uuidString, policy: policy)
    }
}
#endif
