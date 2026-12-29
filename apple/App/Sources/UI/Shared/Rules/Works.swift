import CueStore
import CueText
import SwiftUI

/// 摆出来的一份：写的名字与路径，和存下的那份（正说着、还没到的没有）。
nonisolated struct Work: Equatable, Identifiable, Sendable {
    let name: String
    let path: String
    let item: PreviewItem?

    init(_ reference: WorkReference, _ item: PreviewItem?) { (name, path, self.item) = (reference.name, reference.path, item) }
    init(_ item: PreviewItem) { (name, path, self.item) = (item.title, item.name, item) }

    var id: String { item?.id.uuidString ?? path }
    var kind: PreviewKind? { item?.kind ?? PreviewKind(fileName: path) }
}

/// 一个会话做过的全部。话里写到的按哪段话、哪个路径找，只有摆着它的那一处来读：新到一份，别的正文不重画。
nonisolated struct SessionWorks: Equatable, Sendable {
    let session: UUID
    private let items: [UUID: PreviewItem]

    init(session: UUID, _ items: [PreviewItem]) {
        self.session = session
        self.items = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }

    func written(_ references: [WorkReference], in spoken: UUID) -> [Work] {
        references.map { Work($0, items[PreviewItem.id(of: $0.path, in: spoken)]) }
    }
}

extension EnvironmentValues {
    @Entry var works: SessionWorks?
}

/// 一个会话做过的全部作品：最近说的那段话在前，一段话里照写的先后。一组是挨着写的几份，带着上面说到它的那句。
/// 没变过的一份摆过几次的只列一次，归最近那次。
nonisolated struct WorkLog: Equatable, Sendable {
    struct Group: Equatable, Identifiable, Sendable {
        /// 摆着它的那条回答；还没答完的这一轮里的，是说着它的那段话
        let entry: UUID
        let at: Date
        let said: String?
        let works: [Work]

        var id: String { works[0].id }
        var items: [PreviewItem] { works.compactMap(\.item) }
    }

    struct Day: Equatable, Identifiable, Sendable {
        let id: Date
        let groups: [Group]

        var count: Int { groups.reduce(0) { $0 + $1.works.count } }
    }

    let session: SessionState?
    let days: [Day]

    var groups: [Group] { days.flatMap(\.groups) }

    static func read(_ id: UUID, from store: isolated CueStore) throws -> WorkLog {
        guard let session = try store.sessionItem(id)?.state else { return WorkLog(session: nil, days: []) }
        let previews = try store.previews(of: session.sessionID).filter { !$0.isMissing }
        let messages = try previews.isEmpty ? [] : store.chatMessages(of: session.sessionID)
        let works = SessionWorks(session: id, previews), sent = Chat.unwritten(previews, in: messages)
        var listed: Set<String> = []
        func groups(_ spoken: ChatMessage.Spoken, entry: UUID) -> [Group] {
            WorkReference.told(in: spoken.text).compactMap { told in
                let kept = works.written(told.works, in: spoken.id).filter { $0.item.map { listed.insert($0.hash).inserted } == true }
                return kept.isEmpty ? nil : Group(entry: entry, at: spoken.at, said: told.said, works: kept)
            }
        }
        let running = (Chat.running(session.pendingTools, after: messages)?.spoken ?? []).reversed().flatMap { groups($0, entry: $0.id) }
        let answered = messages.reversed().flatMap { message in
            message.spoken.reversed().flatMap { groups($0, entry: message.id) }
                + (sent[message.id].map { [Group(entry: message.id, at: message.at, said: MarkdownBlock.firstSentence(message.text), works: $0.map(Work.init))] } ?? [])
        }
        let days = Dictionary(grouping: running + answered) { Calendar.current.startOfDay(for: $0.at) }
        return WorkLog(session: session, days: days.keys.sorted(by: >).map { Day(id: $0, groups: days[$0]!) })
    }
}

extension Chat {
    /// 更新前的会话用命令发来的，没写在哪段话里：归它之后的第一条回答。
    nonisolated static func unwritten(_ previews: [PreviewItem], in messages: [ChatMessage]) -> [UUID: [PreviewItem]] {
        let unwritten = previews.filter(\.isUnwritten)
        guard !unwritten.isEmpty else { return [:] }
        let replies = messages.filter { $0.role == .known(.pi) }
        return Dictionary(grouping: unwritten) { item in (replies.first { $0.at >= item.createdAt } ?? replies.last)?.id }
            .reduce(into: [:]) { sent, group in if let reply = group.key { sent[reply] = group.value } }
    }
}
