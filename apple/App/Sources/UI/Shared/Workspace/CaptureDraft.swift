import CueStore
import Foundation

nonisolated enum CaptureCopy {
    static var prompt: String { String(localized: "存为灵感") }

    static func saved(to destination: String) -> String { String(localized: "已存到 \(destination)") }

    static func added(to destination: String) -> String { String(localized: "任务已加到 \(destination)") }
}

struct CaptureDraft {
    var text: String
    var files: [DraftFile]

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty }

    func save(in project: UUID, asTask: Bool = false, workspace: Workspace) async throws {
        let store = workspace.services.store
        let body = StoredBody.make(text: text, files: files)
        let card = if asTask { try await workspace.createTask(body, in: project) } else { try await workspace.createCard(body: body, in: project) }
        let destination = try await store.project(card.projectID)?.shownName ?? ""
        workspace.say(Dotted(asTask ? CaptureCopy.added(to: destination) : CaptureCopy.saved(to: destination)), next: .go(.project(card.projectID)))
    }
}

extension Workspace {
    func saveReply(_ text: String, of session: MessageSession) async throws {
        try await CaptureDraft(text: text, files: []).save(in: session.projectID ?? Project.defaultID, workspace: self)
    }
}
