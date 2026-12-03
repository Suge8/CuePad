#if DEBUG && os(macOS)
import CueStore
import CueText
import Foundation

extension SyncBench {
    /// 随机长跑（`sync-bench.py soak`）：脚本随机发这几条，记下谁在哪张卡上写过什么，收尾时按两端的库比对（_sync_soak.py）。
    /// 改、扔、删挑默认项目里随机的一张（不挑冲突副本，一张都没有记 `skipped`）；正文一律是 `同步测量 <标记>`，脚本靠标记认出是哪一端哪一次写的。
    /// - `write <标记>`：建卡，记 `wrote id= tag=`。
    /// - `edit <标记>`：改正文，记 `edited id= tag=`；`trash`、`purge`：扔进回收站、彻底删，记 `trashed id=`、`purged id=`。
    /// - `attach <标记> <文件>`：存文件、建带它的卡，记 `wrote id= tag= key=`。
    enum Soak {
        static func command(_ words: [String], _ workspace: Workspace) async -> Bool {
            let store = workspace.services.store
            let tag = words.dropFirst().first ?? ""
            do {
                switch words.first {
                case "write":
                    let card = try await store.createCard(body: "同步测量 \(tag)")
                    mark("wrote", ["id": card.id.uuidString.lowercased(), "tag": tag])
                case "attach":
                    guard words.count > 2 else { mark("bench-error", ["what": "attach 要标记与文件"]); return true }
                    let file = URL(filePath: words[2])
                    let key = try await Task.detached { try store.files.store(fileAt: file) }.value
                    let card = try await store.createCard(body: "同步测量 \(tag)\n\(CueFormat.markup(key: key, name: file.lastPathComponent))")
                    mark("wrote", ["id": card.id.uuidString.lowercased(), "tag": tag, "key": key])
                case "edit", "trash", "purge":
                    guard let card = try await store.cards(in: Project.defaultID).filter({ $0.conflictOf == nil }).randomElement() else {
                        mark("skipped")
                        return true
                    }
                    let id = card.id.uuidString.lowercased()
                    switch words.first {
                    case "edit":
                        try await store.updateCard(card.id) { $0.body = "同步测量 \(tag)" }
                        mark("edited", ["id": id, "tag": tag])
                    case "trash":
                        _ = try await store.trashCard(card.id)
                        mark("trashed", ["id": id])
                    default:
                        try await store.purgeCard(card.id)
                        mark("purged", ["id": id])
                    }
                default:
                    return false
                }
            } catch {
                mark("bench-error", ["what": "\(words.first ?? "")：\(error.localizedDescription)"])
            }
            return true
        }
    }
}
#endif
