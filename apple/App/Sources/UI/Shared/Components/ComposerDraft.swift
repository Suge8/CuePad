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

/// 写好、还没发的回答各答的是哪一问（`Question.promptID`）：框里的字在落下头一个字时定下，选好的在点选时定下，之后不改。
/// 跟着草稿存：它的 Mac 睡着时先写好，等它醒来再发。那时问的已经换了，写好的仍是答原来那一问的，他点「照样发」才改答这一问（`ReplyBar`）。
struct DraftAnswer: Codable, Equatable {
    /// 框里的字写下时它在问的那一问；那时没在问、框空着是 nil
    var prompt: String?
    /// 这一问还没在卡上选过是 nil
    var picked: Picked?

    struct Picked: Codable, Equatable {
        let prompt: String?
        /// `AnswerValue.pick`；选了又都取消的是空的
        let picks: [String]
        /// 写给他看的那几项
        let said: String
    }

    /// 写好了这一问的回答。
    func answers(_ question: Question) -> Bool {
        question.promptID != nil && (prompt == question.promptID || picked?.prompt == question.promptID && picked?.picks.isEmpty == false)
    }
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
        if let picked = answer.picked, !picked.picks.isEmpty { return picked.said }
        let parts = [
            notes.isEmpty ? nil : String(localized: "\(notes.count) 条批注"),
            attachments.isEmpty ? nil : String(localized: "\(attachments.count) 条灵感"),
            files.isEmpty ? nil : String(localized: "\(files.count) 个附件"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : String(localized: "附带 \(parts.formatted(.list(type: .and)))")
    }

    var wordless: Bool { text.allSatisfy(\.isWhitespace) }

    /// 框里的字是写给这一问的（没在问是 nil，就是要对它说的话）：发送时带的只有这样的字。只能点选的一问不收字。
    func speaks(to question: Question?) -> Bool { question?.acceptsText != false && answer.prompt == question?.promptID }

    /// 在卡上选好、还没发，问的却换了：写成框里的字，答的仍是原来那一问。
    mutating func writeOut(_ picked: DraftAnswer.Picked) {
        if answer.picked == picked { answer.picked = nil }
        guard !picked.picks.isEmpty else { return }
        text = [picked.said, text].filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        answer.prompt = picked.prompt
    }

    var hasFiles: Bool { !files.isEmpty || attachments.contains { CueFormat.hasAttachments($0.content) } }

    mutating func attach(_ card: Card) {
        guard !attachments.contains(where: { $0.card == card.id }) else { return }
        attachments.append(Outbox(content: card.handout, card: card.id, project: card.projectID))
    }

    /// 除了这张卡，他另外说的（卡上的正文由 `requestLaunch` 照此刻的拼上）
    func besides(_ card: UUID?) -> String? {
        var draft = self
        if let card { draft.attachments.removeAll { $0.card == card } }
        return draft.stored.nonEmpty
    }

    mutating func append(stored: String) {
        let tokens = CueFormat.parse(stored)
        let words = tokens.map { if case .text(let text) = $0 { text } else { "" } }.joined()
        text = [text, CueFormat.plainText(words)].filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n")
        for file in tokens.compactMap(DraftFile.init) where !files.contains(file) { files.append(file) }
    }

    func isEmpty(accepting kinds: ComposerKinds) -> Bool {
        wordless && (!kinds.contains(.files) || files.isEmpty && importing.isEmpty) && (!kinds.contains(.cards) || attachments.isEmpty)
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
    /// 有画面的（图与视频）按格子摆，别的按文件条摆
    var isPictured: Bool { Thumb.suits(key) }
    var kind: PreviewKind? { PreviewKind(fileName: key) }
    var markup: String { CueFormat.markup(key: key, name: name) }

    @concurrent static func store(_ incoming: IncomingFile, in files: AttachmentFiles) async throws -> DraftFile {
        let stored = try await incoming.store(in: files)
        return DraftFile(key: stored.key, name: stored.name)
    }
}
