import CueStore
import Foundation

extension Chat {
    /// 一轮（到下一句你的话之前，`RoundEnds`）只留最新那条回复，同一份回答的前稿先归进各自的定稿（`versioned`）。
    /// 它前面的回复连同子代理交回、压缩这些收成一条经过（`ChatEntry.Role.trace`），发给你看的文件不收，并成一排、最近发的在前。
    /// 一轮只有一条回复的原样不动。只看对话记录，不看是哪家 Agent：各家的会话文件都先读成同一种记录（`HistoryCheckpoint`）。
    /// `shown`：不收的那几条。你正看着的对话里已经摆出来的都在里面（`ChatDerived`），看着的东西不从眼前收走。
    /// `folded`：收起来、并起来的那些。
    static func traced(_ entries: [ChatEntry], keeping shown: Set<UUID>) -> (items: [ChatEntry], folded: Set<UUID>) {
        let entries = versioned(entries, keeping: shown)
        var items: [ChatEntry] = [], folded = Set(entries.lazy.flatMap(\.versions).map(\.id)), start = entries.startIndex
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
                    items.append(ChatEntry(id: trace[0].id, role: .trace(trace), text: ""))
                    if let first = sent.first {
                        items.append(ChatEntry(id: first.id, role: .preview, text: first.text, previews: sent.reversed().flatMap(\.previews)))
                    }
                }
                if !gone.contains(entry.id) { items.append(entry) }
            }
        }
        return (items, folded)
    }

    /// 没有谁叫、它自己又写的一条（`ChatMessage.unprompted`）同上一条是一份回答：上一条是前稿，归进这一条。
    /// 只认有没有谁叫，不比字像不像：改写之后可能一句都不一样，子代理交回之后各答各的几条，头一句也可能一字不差。
    /// 两条之间隔着压缩、发给你的文件还是一份；隔着读不出的一截、没写完的提示就不是。
    private static func versioned(_ entries: [ChatEntry], keeping shown: Set<UUID>) -> [ChatEntry] {
        var items: [ChatEntry] = [], before: Int?
        for var entry in entries {
            if entry.unprompted, let index = before, !shown.contains(items[index].id) {
                var version = items.remove(at: index)
                entry.versions = version.versions
                version.versions = []
                entry.versions.append(version)
            }
            items.append(entry)
            switch entry.role {
            case .pi: before = items.index(before: items.endIndex)
            case .preview: break
            case .notice(let notice) where notice.changesContext: break
            default: before = nil
            }
        }
        return items
    }
}

private nonisolated extension ChatEntry.Role {
    /// 一轮里不收进经过的：你的话，和你点名叫来的那几位。
    var staysOut: Bool { if case .call = self { true } else { speaker == .you } }
}
