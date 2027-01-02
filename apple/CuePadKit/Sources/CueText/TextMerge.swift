/// 同一段正文从 `base` 起被改成了两份，按行合成一份：只有一边改过的地方取改过的，两边在同一处各加的都留。
/// 两边把同一处改成了不同的字，合不到一起（`parted`），`text` 在那一处取 `mine`；要不要另留 `theirs` 由调用方定。
public struct TextMerge: Equatable, Sendable {
    /// 合不到一起的一处，两边各改成了什么；删掉了的是空的。
    public struct Clash: Equatable, Sendable {
        public let mine: String
        public let theirs: String
    }

    /// `text` 分成和 `other` 一样的、不一样的几段。英文按词比，别的按字比；两边开头一样的整段跳过去，从头一处不同起比 `limit` 个字。
    public static func runs(_ text: String, beside other: String, limit: Int = .max) -> [(text: String, differs: Bool)] {
        let same = zip(text, other).prefix { $0 == $1 }.map(\.0)
        let lead = String(same.dropLast(same.reversed().prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }.count))
        func words(_ text: String) -> [Substring] { text.dropFirst(lead.count).prefix(limit).matches(of: /[A-Za-z0-9_]+|./.dotMatchesNewlines()).map(\.output) }
        let own = words(text), new = Set(own.difference(from: words(other)).insertions.map { if case .insert(let offset, _, _) = $0 { offset } else { 0 } })
        return own.enumerated().reduce(into: lead.isEmpty ? [] : [(lead, false)]) { runs, word in
            let differs = new.contains(word.offset)
            if runs.last?.differs == differs { runs[runs.count - 1].text += word.element } else { runs.append((String(word.element), differs)) }
        }
    }

    public let text: String
    public let clashes: [Clash]
    public var parted: Bool { !clashes.isEmpty }

    public init(base: String, mine: String, theirs: String) {
        if theirs.sameBytes(as: base) { (text, clashes) = (mine, []); return }
        if mine.sameBytes(as: base) { (text, clashes) = (theirs, []); return }
        if mine == theirs { (text, clashes) = (mine, []); return }
        let old = Self.lines(base), mine = Self.lines(mine), theirs = Self.lines(theirs)
        let inMine = Self.kept(old, in: mine), inTheirs = Self.kept(old, in: theirs)
        var merged: [Substring] = [], clashes: [Clash] = []
        var from = (old: 0, mine: 0, theirs: 0)
        func settle(_ to: (old: Int, mine: Int, theirs: Int)) {
            let (lines, parted) = Self.settle(old[from.old..<to.old], mine[from.mine..<to.mine], theirs[from.theirs..<to.theirs])
            merged += lines
            clashes += parted
        }
        for index in old.indices {
            guard let my = inMine[index], let their = inTheirs[index] else { continue }
            settle((index, my, their))
            merged.append(old[index])
            from = (index + 1, my + 1, their + 1)
        }
        settle((old.count, mine.count, theirs.count))
        text = merged.joined(separator: "\n")
        self.clashes = clashes
    }

    private static func settle(_ old: ArraySlice<Substring>, _ mine: ArraySlice<Substring>, _ theirs: ArraySlice<Substring>)
        -> (ArraySlice<Substring>, clashes: [Clash])
    {
        let same = { (one: Substring, other: Substring) in one.sameBytes(as: other) }
        if theirs.elementsEqual(old, by: same) { return (mine, []) }
        if mine.elementsEqual(old, by: same) { return (theirs, []) }
        // 两边改成了看着一样的：只留一份。得在下面「各加的都留」之前，那里会把同一行接两遍
        if mine == theirs { return (mine, []) }
        if mine.starts(with: old, by: same) { return (theirs + mine.dropFirst(old.count), []) }
        if theirs.starts(with: old, by: same) { return (mine + theirs.dropFirst(old.count), []) }
        if mine.reversed().starts(with: old.reversed(), by: same) { return (mine.dropLast(old.count) + theirs, []) }
        if theirs.reversed().starts(with: old.reversed(), by: same) { return (theirs.dropLast(old.count) + mine, []) }
        if old.count > 1, old.count == mine.count, old.count == theirs.count {
            let each = zip(old, zip(mine, theirs)).map { settle([$0], [$1.0], [$1.1]) }
            return (ArraySlice(each.flatMap(\.0)), each.flatMap(\.clashes))
        }
        // 只换了写法、看着一样的不算撞：让着真改了字的那边
        if theirs == old { return (mine, []) }
        if mine == old { return (theirs, []) }
        return (mine, [Clash(mine: mine.joined(separator: "\n"), theirs: theirs.joined(separator: "\n"))])
    }

    /// `old` 换成 `new` 之后，原来 `offset`（UTF-16）处的光标该在哪：那一行还在就跟着它；被改写了就停在同一位置那一行的末尾，删掉了就停在上一行末尾。
    public static func caret(_ offset: Int, from old: String, to new: String) -> Int {
        let before = lines(old), after = lines(new), kept = kept(before, in: after)
        var line = 0, column = offset
        while line < before.count - 1, column > before[line].utf16.count {
            column -= before[line].utf16.count + 1
            line += 1
        }
        func start(_ line: Int) -> Int { after[..<line].reduce(0) { $0 + $1.utf16.count + 1 } }
        if let now = kept[line] { return start(now) + column }
        let above = kept[..<line].lastIndex { $0 != nil }, below = kept[line...].lazy.compactMap(\.self).first ?? after.count
        let same = (above.flatMap { kept[$0] } ?? -1) + line - (above ?? -1)
        let now = max(min(same, below - 1), 0)
        return start(now) + after[now].utf16.count
    }

    /// `old` 改成 `new`，改了哪几处。
    public static func changes(_ old: String, _ new: String) -> [TextChange] {
        let before = lines(old), after = lines(new)
        var changes: [TextChange] = [], from = (old: 0, new: 0)
        func close(_ to: (old: Int, new: Int)) {
            if from != to { changes.append(TextChange(line: from.new + 1, count: to.new - from.new, before: before[from.old..<to.old].map(String.init))) }
            from = (to.old + 1, to.new + 1)
        }
        for (index, now) in kept(before, in: after).enumerated() { if let now { close((index, now)) } }
        close((before.count, after.count))
        // 末尾几行没了，底下没有接上来的：算它前面那一行换过，每一处都有一行可以落脚
        if let last = changes.last, last.line > after.count { changes[changes.count - 1] = TextChange(line: after.count, count: 1, before: [String(after[after.count - 1])] + last.before) }
        return changes
    }

    /// `old` 的每一行在 `new` 里的第几行，都从 0 数；没留下的是 nil。
    public static func kept(_ old: String, in new: String) -> [Int?] { kept(lines(old), in: lines(new)) }

    /// 按字节切：按字切要先认每个字的边界，慢几倍，而且 "\r\n" 是一个字、切不开。
    public static func lines(_ text: String) -> [Substring] {
        text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Substring.init)
    }

    private static func kept(_ old: [Substring], in new: [Substring]) -> [Int?] {
        let change = new.difference(from: old) { $0.sameBytes(as: $1) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for case .remove(let offset, _, _) in change { removed.insert(offset) }
        for case .insert(let offset, _, _) in change { inserted.insert(offset) }
        var left = new.indices.lazy.filter { !inserted.contains($0) }.makeIterator()
        return old.indices.map { removed.contains($0) ? nil : left.next() }
    }
}
