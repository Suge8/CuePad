import Foundation

extension String {
    /// 一段回答留开头与结尾、截掉中间：结论在开头，要他定的多半在结尾。截在代码块里的，两半各补上围栏：不补，后半段整个被当成代码。
    public func clippedReply(_ limit: Int) -> String {
        guard count > limit else { return self }
        let cut = "\n…\n", kept = limit - cut.count - 8
        let head = String(prefix(limit / 2)), tail = String(suffix(kept - limit / 2))
        return head + (head.endsInCode ? "\n```" : "") + cut + (dropLast(tail.count).endsInCode ? "```\n" : "") + tail
    }
}

private extension StringProtocol {
    /// 到这里为止开着的代码块还没收。
    var endsInCode: Bool {
        var fence: (mark: Character, count: Int)?
        for raw in split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                let count = line.prefix { $0 == open.mark }.count
                if count >= open.count, line.dropFirst(count).allSatisfy(\.isWhitespace) { fence = nil }
            } else { fence = MarkdownBlock.openingFence(line) }
        }
        return fence != nil
    }
}
