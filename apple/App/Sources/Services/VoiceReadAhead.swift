import CueText
import Foundation

/// Cue 还在写的回答，写完一句先交去念一句；落库后只补还没念的。草稿只增不改：换了一轮，或开头对不上，就是另一段。
struct VoiceReadAhead {
    private var round: Date?
    private var seen = ""
    private var handed = 0
    private var dropped = false

    /// `done`：这一段写完了（转去做事，或这一轮收尾），没有句号的尾巴也念
    mutating func next(_ draft: String, round: Date, done: Bool) -> String? {
        if self.round != round || !draft.hasPrefix(seen) { self = Self() }
        (self.round, seen) = (round, draft)
        // 代码块的头尾要整段看才认得出，留到落库后一起
        guard !dropped, !draft.contains("```") else { return nil }
        let left = draft.dropFirst(handed)
        guard let end = done ? left.endIndex : Self.sentenceEnd(in: left), end > left.startIndex else { return nil }
        handed += left.distance(from: left.startIndex, to: end)
        let text = Self.speakable(String(left[..<end]))
        return text.isEmpty ? nil : text
    }

    /// 你插话了：正在写、正在念的这一段没念的不再念
    mutating func drop() { dropped = !seen.isEmpty }

    func rest(of text: String) -> String {
        let read = String(seen.prefix(handed)).trimmingCharacters(in: .whitespacesAndNewlines)
        let written = seen.trimmingCharacters(in: .whitespacesAndNewlines)
        if dropped, !written.isEmpty, text.hasPrefix(written) { return "" }
        guard !read.isEmpty, text.hasPrefix(read) else { return Self.speakable(text) }
        return Self.speakable(String(text.dropFirst(read.count)))
    }

    private static func sentenceEnd(in text: Substring) -> Substring.Index? {
        var end: Substring.Index?
        for index in text.indices {
            let next = text.index(after: index)
            switch text[index] {
            case "。", "！", "？", "；", "\n": end = next
            // 版本号、文件名里也有点：后面跟着空白才是句号
            case ".", "!", "?", ";": if next < text.endIndex, text[next].isWhitespace { end = next }
            case "”", "」", "）", "\"", ")": if end == index { end = next }
            default: break
            }
        }
        return end
    }

    /// 念得出口的字：去掉标记，代码、表格不念
    static func speakable(_ text: String) -> String {
        MarkdownBlock.parse(CueFormat.plainText(text)).compactMap { block in
            switch block.content {
            case .paragraph(let text), .heading(_, let text), .quote(let text): text.inlinePlain
            case .code, .table, .rule, .works: nil
            }
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
