import SwiftUI

/// 一段正文的字与每个字的位置。`Paragraphs` 排成几个 `Text` 都行，按顺序给。
struct Passage {
    struct Glyph {
        let at: Int
        let rect: CGRect
    }

    struct Line {
        let glyphs: [Glyph]
        let rect: CGRect
        /// 这一行最后一个字之后
        let end: Int
    }

    let text: NSString
    private(set) var lines: [Line] = []

    init(_ styled: AttributedString, _ layouts: [(layout: Text.Layout, origin: CGPoint)]) {
        text = String(styled.characters) as NSString
        let starts = Paragraphs.starts(styled)
        var paragraph = -1
        for (layout, origin) in layouts {
            for (line, index, _, _) in layout.numbered(after: &paragraph) where index < starts.count {
                let start = starts[index], contentsEnd = index + 1 < starts.count ? starts[index + 1] - 1 : text.length
                let glyphs = line.flatMap { run in
                    run.compactMap { slice in
                        slice.characterIndices.first.map { Glyph(at: min(start + $0.offset, contentsEnd), rect: slice.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)) }
                    }
                }.sorted { $0.at < $1.at }
                guard let last = glyphs.last else { continue }
                let end = last.at < contentsEnd ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: last.at)) : contentsEnd
                lines.append(Line(glyphs: glyphs, rect: line.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y), end: end))
            }
        }
    }

    func index(near point: CGPoint) -> Int {
        guard let line = lines.first(where: { point.y < $0.rect.maxY }) ?? lines.last else { return 0 }
        return line.glyphs.first { point.x < $0.rect.midX }?.at ?? line.end
    }

    func character(at point: CGPoint) -> NSRange? {
        guard let line = lines.first(where: { point.y < $0.rect.maxY }), let glyph = line.glyphs.last(where: { $0.rect.minX <= point.x }), glyph.at < text.length else { return nil }
        return text.rangeOfComposedCharacterSequence(at: glyph.at)
    }

    func caret(at index: Int) -> CGRect {
        guard let line = lines.first(where: { index < $0.end }) ?? lines.last else { return .zero }
        let x = line.glyphs.first { $0.at >= index }?.rect.minX ?? line.rect.maxX
        return CGRect(x: x - 1, y: line.rect.minY, width: 2, height: line.rect.height)
    }

    func bounds(of range: NSRange) -> CGRect { rects(in: range).reduce(.null) { $0.union($1) } }

    func rects(in range: NSRange) -> [CGRect] {
        lines.compactMap { line in
            let picked = line.glyphs.filter { NSLocationInRange($0.at, range) }
            guard let first = picked.first else { return nil }
            let all = picked.reduce(first.rect) { $0.union($1.rect) }
            return CGRect(x: all.minX, y: line.rect.minY, width: all.width, height: line.rect.height)
        }
    }
}
