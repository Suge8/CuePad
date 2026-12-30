#if os(iOS)
import UIKit

/// 代码上色：一趟扫过去，只分注释、字符串、关键字、数、类型五样，关键字一张表认遍常见语言，不按语言各写语法。
nonisolated struct CodeInk {
    enum Kind: Sendable { case comment, string, keyword, number, type }

    private let line: [UInt16]?
    private let block: (open: [UInt16], close: [UInt16])?

    /// 看名字认；纯文本、日志这类不上色
    init?(_ path: String) {
        let name = (path as NSString).lastPathComponent.lowercased(), suffix = (name as NSString).pathExtension
        let marks: (String?, (String, String)?)
        switch suffix.isEmpty ? name.trimmingCharacters(in: ["."]) : suffix {
        case "swift", "js", "mjs", "cjs", "ts", "tsx", "jsx", "go", "rs", "c", "h", "cc", "cpp", "hpp", "m", "mm", "java", "kt", "dart", "cs", "php", "metal", "proto", "gradle", "groovy", "zig":
            marks = ("//", ("/*", "*/"))
        case "py", "sh", "zsh", "bash", "fish", "rb", "yml", "yaml", "toml", "ini", "conf", "env", "r", "pl", "makefile", "dockerfile", "gitignore", "gitattributes", "editorconfig", "tf":
            marks = ("#", nil)
        case "xcconfig": marks = ("//", nil)
        case "sql", "lua", "hs", "ckdb": marks = ("--", ("/*", "*/"))
        case "css", "scss", "less": marks = (nil, ("/*", "*/"))
        case "html", "xml", "svg", "plist", "vue", "svelte", "entitlements": marks = (nil, ("<!--", "-->"))
        case "json", "jsonl", "xcstrings", "resolved": marks = (nil, nil)
        default: return nil
        }
        line = marks.0.map { Array($0.utf16) }
        block = marks.1.map { (Array($0.0.utf16), Array($0.1.utf16)) }
    }

    func runs(_ text: String) -> [(range: NSRange, kind: Kind)] {
        let units = Array(text.utf16), end = units.count
        var runs: [(range: NSRange, kind: Kind)] = [], at = 0
        func has(_ mark: [UInt16], _ index: Int) -> Bool { index + mark.count <= end && mark.indices.allSatisfy { units[index + $0] == mark[$0] } }
        func until(_ mark: [UInt16], _ start: Int) -> Int? { (start..<max(start, end)).first { has(mark, $0) }.map { $0 + mark.count } }
        /// 同一行里收得住的才算字符串：英文的撇号、Rust 的生命周期不是
        func closed(_ quote: UInt16, _ start: Int) -> Int? {
            var index = start
            while index < end, units[index] != Self.newline || quote == Self.tick {
                if units[index] == Self.backslash { index += 2; continue }
                if units[index] == quote { return index + 1 }
                index += 1
            }
            return nil
        }
        while at < end {
            let unit = units[at], start = at
            if let line, unit == line[0], has(line, at) {
                while at < end, units[at] != Self.newline { at += 1 }
                runs.append((NSRange(location: start, length: at - start), .comment))
            } else if let block, unit == block.open[0], has(block.open, at) {
                at = until(block.close, at + block.open.count) ?? end
                runs.append((NSRange(location: start, length: at - start), .comment))
            } else if unit == Self.quote || unit == Self.apostrophe || unit == Self.tick {
                let triple = [unit, unit, unit]
                guard let close = has(triple, at) ? until(triple, at + 3) ?? end : closed(unit, at + 1) else { at += 1; continue }
                at = min(close, end)
                runs.append((NSRange(location: start, length: at - start), .string))
            } else if Self.isWord(unit) || unit == Self.at || unit == Self.hash {
                at += 1
                while at < end, Self.isWord(units[at]) { at += 1 }
                if let kind = Self.kind(units[start..<at]) { runs.append((NSRange(location: start, length: at - start), kind)) }
            } else {
                at += 1
            }
        }
        return runs
    }

    private static func kind(_ word: ArraySlice<UInt16>) -> Kind? {
        let first = word.first!
        if first == at || first == hash { return word.count > 1 ? .keyword : nil }
        if isDigit(first) { return .number }
        if word.count <= 12, keywords.contains(String(decoding: word, as: UTF16.self)) { return .keyword }
        return (65...90).contains(first) && word.contains { (97...122).contains($0) } ? .type : nil
    }

    private static let newline = UInt16(10), quote = UInt16(34), hash = UInt16(35), apostrophe = UInt16(39), at = UInt16(64), backslash = UInt16(92), tick = UInt16(96)
    private static func isDigit(_ unit: UInt16) -> Bool { (48...57).contains(unit) }
    private static func isWord(_ unit: UInt16) -> Bool { (97...122).contains(unit) || (65...90).contains(unit) || isDigit(unit) || unit == 95 }

    private static let keywords = Set(
        """
        abstract actor and as async await bool break case catch class const constructor continue def default defer del do echo elif else end enum esac except export extends \
        extension extern false fi final finally fn for from func function global go guard if impl implements import in init inout int interface internal is lambda let local \
        loop match mod mut namespace new nil none nonisolated not null or override package pass private protected protocol pub public raise readonly ref return select self \
        sending some static struct super switch then this throw throws trait true try type typealias typeof undefined union unsafe unset use using var virtual void weak \
        when where while with yield Self None True False
        """.split(separator: " ").map(String.init))
}
#endif
