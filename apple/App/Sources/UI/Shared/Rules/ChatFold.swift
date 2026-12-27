import CueStore
import Foundation

extension Chat {
    /// 一轮（到下一句你的话之前，`RoundEnds`）只留最后那条回复，它前面的都归它：先前的回复、子代理交回、压缩进它的过程（`ChatEntry.past`），
    /// 发给你看的文件排在它的回答上面，并成一排、最近发的在前。不分先前那几条是重写过的还是各答各的：最后一条都是结果。
    /// 只看对话记录，不看是哪家 Agent：各家的会话文件都先读成同一种记录（`HistoryCheckpoint`）。
    /// `shown`：不收的那几条。你正看着的对话里已经摆出来的都在里面（`ChatDerived`），看着的东西不从眼前收走；它们前面收着的归它们，先后不乱。
    /// `folded`：归进回复里的那些。
    static func folded(_ entries: [ChatEntry], keeping shown: Set<UUID>) -> (items: [ChatEntry], folded: Set<UUID>) {
        var items: [ChatEntry] = [], folded: Set<UUID> = [], start = entries.startIndex
        while start < entries.endIndex {
            let round = entries[start..<(entries[start...].dropFirst().firstIndex { $0.role.speaker == .you } ?? entries.endIndex)]
            let last = round.lastIndex { $0.role == .pi } ?? start
            var past: [ChatEntry] = []
            for index in round.indices {
                var entry = round[index]
                if index < last, !entry.role.staysOut, !shown.contains(entry.id) {
                    past.append(entry)
                    continue
                }
                if entry.role == .pi {
                    entry.past = past.filter { $0.role != .preview }
                    entry.previews = past.reversed().flatMap(\.previews)
                    folded.formUnion(past.lazy.map(\.id))
                    past = []
                }
                items.append(entry)
            }
            start = round.endIndex
        }
        return (items, folded)
    }
}

private nonisolated extension ChatEntry.Role {
    /// 一轮里不收的：你的话，和你点名叫来的那几位。
    var staysOut: Bool { if case .call = self { true } else { speaker == .you } }
}
