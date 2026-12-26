import CueStore
import Foundation

extension Chat {
    /// 一轮（到下一句你的话之前，`RoundEnds`）只留最新那条回复。它前面的回复连同子代理交回、压缩这些收成一条经过（`ChatEntry.Role.trace`），
    /// 发给你看的文件不收，并成一排、最近发的在前。一轮只有一条回复的原样不动。
    /// 只看对话记录，不看是哪家 Agent：各家的会话文件都先读成同一种记录（`HistoryCheckpoint`），子代理交回之后 Agent 自己又说的一段，
    /// 不管那一家写不写"交回"这一行，都是同一轮里的又一条回复。
    /// `shown`：不收的那几条。你正看着的对话里已经摆出来的都在里面（`ChatDerived`），看着的东西不从眼前收走。
    /// `folded`：收起来、并起来的那些。
    static func traced(_ entries: [ChatEntry], keeping shown: Set<UUID>) -> (items: [ChatEntry], folded: Set<UUID>) {
        var items: [ChatEntry] = [], folded: Set<UUID> = [], start = entries.startIndex
        while start < entries.endIndex {
            let end = entries[start...].dropFirst().firstIndex { $0.role.speaker == .you } ?? entries.endIndex
            let round = entries[start..<end], last = round.lastIndex { $0.role == .pi } ?? start
            let past = round[..<last].filter { !$0.role.staysOut && !shown.contains($0.id) }
            let trace = past.filter { $0.role != .preview }, sent = past.filter { $0.role == .preview }
            start = end
            guard trace.contains(where: { $0.role == .pi }) else {
                items += round
                continue
            }
            let gone = Set(past.map(\.id))
            folded.formUnion(gone)
            for entry in round {
                if entry.id == past[0].id {
                    items.append(ChatEntry(id: trace[0].id, role: .trace(trace), text: "", took: nil))
                    if let first = sent.first {
                        items.append(ChatEntry(id: first.id, role: .preview, text: first.text, took: nil, previews: sent.reversed().flatMap(\.previews)))
                    }
                }
                if !gone.contains(entry.id) { items.append(entry) }
            }
        }
        return (items, folded)
    }
}

private nonisolated extension ChatEntry.Role {
    /// 一轮里不收进经过的：你的话，和你点名叫来的那几位。
    var staysOut: Bool { if case .call = self { true } else { speaker == .you } }
}
