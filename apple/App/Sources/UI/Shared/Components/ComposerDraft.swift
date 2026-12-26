import CueStore
import CueEditor
import CueText
import SwiftUI

struct Outbox: Identifiable {
    let id = UUID()
    var content: String
    var card: UUID?
    var project: UUID?

    var launchKey: SessionLaunching.Key { card.map { .card($0) } ?? .form }
}

/// 会话在问你时，回复框里写着的、卡上选好的答的是哪一问。跟着草稿存：它的 Mac 睡着时先写好，等它醒来再发；
/// 那时问的已经换了，旧的只会被退回来，不会答到新的一问上（`CueStore.speak` 按它核）。
struct DraftAnswer: Codable, Equatable {
    /// 那一问（`Question.promptID`）；没在答哪一问是 nil
    var prompt: String?
    /// 选好的（`AnswerValue.pick`）；这一问还没在卡上选过是 nil
    var picks: [String]?
}

struct ComposerDraft {
    var text = ""
    var files: [DraftFile] = []
    var attachments: [Outbox] = []
    var notes: [ReplyNote] = []
    var importing: [UUID] = []
    var answer = DraftAnswer()

    var preview: String? {
        var rest = text[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { return line }
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
        }
        if let picks = answer.picks, !picks.isEmpty { return picks.formatted(.list(type: .and, width: .narrow)) }
        let parts = [
            notes.isEmpty ? nil : String(localized: "\(notes.count) 条批注"),
            attachments.isEmpty ? nil : String(localized: "\(attachments.count) 条灵感"),
            files.isEmpty ? nil : String(localized: "\(files.count) 个附件"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : String(localized: "带了 \(parts.formatted(.list(type: .and)))")
    }

    var hasFiles: Bool { !files.isEmpty || attachments.contains { CueFormat.hasAttachments($0.content) } }

    mutating func attach(_ card: Card) {
        guard !attachments.contains(where: { $0.card == card.id }) else { return }
        attachments.append(Outbox(content: card.handout, card: card.id, project: card.projectID))
    }

    func retelling(_ card: UUID?, as content: String?) -> ComposerDraft {
        guard let card, let content else { return self }
        var draft = self
        for index in draft.attachments.indices where draft.attachments[index].card == card { draft.attachments[index].content = content }
        return draft
    }

    mutating func append(stored: String) {
        let tokens = CueFormat.parse(stored)
        let words = tokens.map { if case .text(let text) = $0 { text } else { "" } }.joined()
        text = [text, CueFormat.plainText(words)].filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n")
        for file in tokens.compactMap(DraftFile.init) where !files.contains(file) { files.append(file) }
    }

    func isEmpty(accepting kinds: ComposerKinds) -> Bool {
        text.allSatisfy(\.isWhitespace) && (!kinds.contains(.files) || files.isEmpty && importing.isEmpty) && (!kinds.contains(.cards) || attachments.isEmpty)
            && (!kinds.contains(.notes) || notes.isEmpty)
    }

    func accepting(_ kinds: ComposerKinds) -> ComposerDraft {
        guard !kinds.contains(.files) else { return self }
        var draft = self
        draft.files = []
        draft.importing = []
        draft.attachments = attachments.map { outbox in
            var outbox = outbox
            outbox.content = CueFormat.plainText(outbox.content)
            return outbox
        }
        return draft
    }

    var stored: String {
        StoredBody.make(attachments: attachments.map(\.content), text: ReplyNote.message(notes, said: text), files: files)
    }
}

struct ComposerKinds: OptionSet {
    let rawValue: Int
    static let files = ComposerKinds(rawValue: 1)
    static let cards = ComposerKinds(rawValue: 2)
    static let notes = ComposerKinds(rawValue: 4)
    static let reply: ComposerKinds = [.files, .cards, .notes]
}

enum ComposerSource { case cards, photos, camera, files }

extension Binding where Value == ComposerSource? {
    func isOn(_ target: ComposerSource) -> Binding<Bool> {
        Binding<Bool>(get: { wrappedValue == target }, set: { if !$0, wrappedValue == target { wrappedValue = nil } })
    }
}

nonisolated struct DraftFile: Identifiable, Hashable, Sendable {
    let key: String
    let name: String

    var id: String { key }

    init(key: String, name: String) {
        self.key = key
        self.name = name
    }

    init?(_ token: CueToken) {
        switch token {
        case .text: return nil
        case .image(let key): self.init(key: key, name: "")
        case .file(let key, let name): self.init(key: key, name: name)
        }
    }

    static func == (lhs: DraftFile, rhs: DraftFile) -> Bool { lhs.key == rhs.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
    var isImage: Bool { AttachmentKey.isImage(key) }
    var markup: String { CueFormat.markup(key: key, name: name) }

    @concurrent static func store(_ incoming: IncomingFile, in files: AttachmentFiles) async throws -> DraftFile {
        let stored = try await incoming.store(in: files)
        return DraftFile(key: stored.key, name: stored.name)
    }
}
