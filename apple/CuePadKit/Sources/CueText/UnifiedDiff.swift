import Foundation

/// 认不出文件抬头的（只贴了几段 `@@`）整份算一个没有路径的文件；`diff --git` 之后、第一段之前的 index、mode 等行不画。
/// 一对 `--- `/`+++ ` 只在段外才是文件抬头（`diff --git` 之后第一段之前、第一个文件之前，或上一段按 `@@` 的行数已经走完——
/// 不带 `diff --git` 的多文件 `diff -u`）：段里删去的一行以 "-- " 开头、接着加的一行以 "++ " 开头时，带上前缀也是这样一对，仍是改动。
public struct UnifiedDiff: Sendable {
    public struct Line: Sendable, Identifiable {
        public enum Kind: Sendable { case file(added: Int, removed: Int), hunk, context, added, removed, note }
        public let id: Int
        public let kind: Kind
        public let text: String
        public var old: Int?
        /// 一段的开头（`hunk`）带着它从新的第几行起
        public var new: Int?
    }

    public let lines: [Line]
    public let widest: Int

    public init(_ source: String) {
        var lines: [Line] = []
        var file: Int?, added = 0, removed = 0, old = 0, new = 0
        var oldLeft = 0, newLeft = 0
        func add(_ kind: Line.Kind, _ text: String, old: Int? = nil, new: Int? = nil) {
            lines.append(Line(id: lines.count, kind: kind, text: text, old: old, new: new))
        }
        func closeFile() {
            if let file { lines[file] = Line(id: file, kind: .file(added: added, removed: removed), text: lines[file].text) }
            added = 0
            removed = 0
        }
        // 按字节切：按字切时 "\r\n" 是一个字，切不开
        let rows = source.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { String(Substring($0.last == UInt8(ascii: "\r") ? $0.dropLast() : $0)) }
        var index = 0
        func startFile(_ path: String) {
            closeFile()
            file = lines.count
            add(.file(added: 0, removed: 0), path)
        }
        while index < rows.count {
            let line = rows[index]
            index += 1
            let inHeader = file.map { $0 == lines.count - 1 } ?? false
            if line.hasPrefix("diff --git ") {
                startFile(Self.path(fromGit: line))
            } else if line.hasPrefix("--- "), index < rows.count, rows[index].hasPrefix("+++ "), file == nil || inHeader || oldLeft <= 0 && newLeft <= 0 {
                let from = Self.path(line.dropFirst(4)), to = Self.path(rows[index].dropFirst(4))
                index += 1
                let shown = to == "/dev/null" ? from : to
                if inHeader, let file { lines[file] = Line(id: file, kind: lines[file].kind, text: shown) } else { startFile(shown) }
            } else if line.hasPrefix("@@") {
                if file == nil { startFile("") }
                (old, oldLeft, new, newLeft) = Self.ranges(line)
                let context = line.split(separator: "@@", maxSplits: 2, omittingEmptySubsequences: false)
                add(.hunk, context.count > 2 ? context[2].trimmingCharacters(in: .whitespaces) : "", new: new)
            } else if file == nil || inHeader {
                continue
            } else if line.hasPrefix("+") {
                add(.added, String(line.dropFirst()), new: new)
                new += 1
                newLeft -= 1
                added += 1
            } else if line.hasPrefix("-") {
                add(.removed, String(line.dropFirst()), old: old)
                old += 1
                oldLeft -= 1
                removed += 1
            } else if line.hasPrefix("\\") {
                add(.note, line.dropFirst().trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix(" ") || line.isEmpty {
                add(.context, String(line.dropFirst()), old: old, new: new)
                old += 1
                new += 1
                oldLeft -= 1
                newLeft -= 1
            }
        }
        closeFile()
        if let last = lines.last, case .context = last.kind, last.text.isEmpty { lines.removeLast() }
        self.lines = lines
        widest = lines.lazy.map { Self.cells($0.text) }.max() ?? 0
    }

    /// 各份改了哪几处
    public var changes: [String: [TextChange]] {
        var changes: [String: [TextChange]] = [:], path = "", line = 1, added = 0, removed: [String] = []
        func close() {
            if added > 0 || !removed.isEmpty { changes[path, default: []].append(TextChange(line: line - added, count: added, before: removed)) }
            (added, removed) = (0, [])
        }
        for row in lines {
            switch row.kind {
            case .added: (line, added) = (line + 1, added + 1)
            case .removed: removed.append(row.text)
            case .note: break
            case .context:
                close()
                line += 1
            case .hunk:
                close()
                line = row.new ?? 1
            case .file:
                close()
                path = row.text
            }
        }
        close()
        return changes
    }

    private static func path(fromGit line: String) -> String {
        guard let b = line.range(of: " b/", options: .backwards) else { return String(line.dropFirst("diff --git ".count)) }
        return String(line[b.upperBound...])
    }

    private static func path(_ text: Substring) -> String {
        let name = text.split(separator: "\t").first.map(String.init) ?? String(text)
        return name.hasPrefix("a/") || name.hasPrefix("b/") ? String(name.dropFirst(2)) : name
    }

    private static func ranges(_ line: String) -> (Int, Int, Int, Int) {
        func range(_ marker: Character) -> (Int, Int) {
            guard let at = line.firstIndex(of: marker) else { return (1, 1) }
            let spec = line[line.index(after: at)...].prefix { $0.isNumber || $0 == "," }.split(separator: ",", omittingEmptySubsequences: false)
            let start = spec.first.flatMap { Int($0) } ?? 1, count = spec.count > 1 ? Int(spec[1]) ?? 1 : 1
            // 这一边一行都没有的，写的是它前面那一行
            return (count == 0 ? start + 1 : start, count)
        }
        let (old, new) = (range("-"), range("+"))
        return (old.0, old.1, new.0, new.1)
    }

    private static func cells(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.properties.isEmojiPresentation || $1.value >= 0x1100 && $1.properties.generalCategory == .otherLetter ? 2 : 1) }
    }
}
