#if os(macOS)
import CueStore
import CueBridge
import Foundation

enum DeliveryMessage {
    /// `asker`：别的会话问的话里发问那条会话的名字，交出去的正文前加一行来源说明（`AskNote`）。
    static func make(_ stored: String, request: DeliveryRequest, session: Session, files: AttachmentFiles, asker: String? = nil) throws -> SessionMessage {
        let content = SendContent(stored: stored), seesImages = session.capabilities.contains(.images)
        let text = try content.agentText(from: files, imagesAsFiles: !seesImages).trimmingCharacters(in: .whitespacesAndNewlines)
        return SessionMessage(
            text: asker.map { AskNote.line(from: $0) + "\n" + text } ?? text, images: seesImages ? try content.messageImages(from: files) : [],
            deliveryID: request.id.uuidString, policy: request.isFromCue ? .cue : request.asker != nil ? .peer(askedAt: request.createdAt) : .user)
    }
}
#endif
