import SwiftUI

/// 正文里的一个代码块。
nonisolated enum CodeBlockKey: AttributedStringKey {
    typealias Value = Bool
    static let name = "cuepad.codeBlock"
}

/// 从上往下一行行摆的字，每个代码块底下垫一整块：四边比字宽出一圈，和最长的一行一样宽，代码里的空行不断开。
/// 底摆在哪由排版定，字怎么画、怎么选都不碰，滚动时什么都不重算。否决过的：
/// - 字的底色（`backgroundColor`）：只垫有字的地方，一行一条、空行断开。
/// - 在外面照 `Text.LayoutKey` 报的位置垫：它按窗口记，滚动时每帧都变，屏上每条带代码的回答每帧跟着重排：600 条的长对话往上翻，主线程指令 24G → 114G。
/// - 由画字的那一层垫（`TextRenderer`）：Mac 上整段字画进一张贴图，高过 8192 点整条是空白；底比字宽要报 `displayPadding`，画的折行就和选字的对不上，拖过的与选中的不是同几个字。
struct GroundedColumn<Rows: View>: View {
    /// 每个代码块占哪几行
    let codes: [Range<Int>]
    let spacing: CGFloat
    /// 末行不量，占满给的宽和剩下的高
    var fills = false
    /// 出字中的那几段摆在哪，告诉逐帧画它们的那一层
    var lines: RevealLines?
    @ViewBuilder let rows: Rows
    @Environment(\.palette) private var palette

    var body: some View {
        GroundedLayout(codes: codes, spacing: spacing, fills: fills, lines: lines) {
            ForEach(codes, id: \.lowerBound) { _ in ChatBlock.shape.fill(palette.fill) }
            rows
        }
        #if os(iOS)
        .accessibilityElement(children: .combine)
        #endif
    }
}

/// 子视图先是各块的底，再是各行。给的高没到的底不垫、只到一半的垫到那里：出字时一截截露出来（`UnveiledRuns`）。
private struct GroundedLayout: Layout {
    let codes: [Range<Int>]
    let spacing: CGFloat
    let fills: Bool
    let lines: RevealLines?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = frames(of: subviews, in: proposal)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = frames(of: subviews, in: proposal)
        var growing: [Int: CGFloat] = [:]
        for (row, frame) in zip(subviews.dropFirst(codes.count), rows) {
            row.place(at: CGPoint(x: bounds.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(width: proposal.width, height: nil))
            if let start = row[RevealStart.self] { growing[start] = frame.minY }
        }
        lines?.place(growing)
        let shown = proposal.height ?? .infinity
        for (ground, code) in zip(subviews, codes) {
            let top = rows[code.lowerBound].minY, bottom = min(rows[code.upperBound - 1].maxY, shown)
            guard top < shown else {
                ground.place(at: bounds.origin, proposal: .zero)
                continue
            }
            let frame = CGRect(x: bounds.minX, y: bounds.minY + top, width: bounds.width, height: bottom - top).insetBy(dx: -Spacing.item, dy: -Spacing.item)
            ground.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(of subviews: Subviews, in proposal: ProposedViewSize) -> [CGRect] {
        var y: CGFloat = 0
        return subviews.indices.dropFirst(codes.count).map { index in
            let size = fills && index == subviews.count - 1
                ? CGSize(width: proposal.width ?? 0, height: max(0, (proposal.height ?? 0) - y))
                : subviews[index].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            defer { y += size.height + spacing }
            return CGRect(origin: CGPoint(x: 0, y: y), size: size)
        }
    }
}

#if os(macOS)
/// Mac 上字整串一个 `Text`（能跨段拖选），不知道代码排在哪：底下照同样的排法把字再排一份、不画，只为把底垫对地方。
/// 最后一截不用排，剩下的高都是它的（一条回答常常就一个长代码块）。不出字又还在长的（减弱动态效果时）长的总是它，前面的没变就什么都不重算（`==`）。
struct CodeGrounds: View, Equatable {
    /// 最后一截（最后一个代码块，或它后面的字）之前的字
    private let head: AttributedString
    private let endsInCode: Bool
    private let lineSpacing: CGFloat

    /// 没有代码块的是 nil。
    init?(under text: AttributedString, lineSpacing: CGFloat) {
        guard let last = text.runs[CodeBlockKey.self].last(where: { $0.0 == true })?.1 else { return nil }
        endsInCode = last.upperBound == text.endIndex
        head = AttributedString(text[..<(endsInCode ? last.lowerBound : text.characters.index(after: last.upperBound))])
        self.lineSpacing = lineSpacing
    }

    var body: some View {
        let pieces = pieces, codes = pieces.indices.filter { pieces[$0].code } + (endsInCode ? [pieces.count] : [])
        GroundedColumn(codes: codes.map { $0..<$0 + 1 }, spacing: lineSpacing, fills: true) {
            ForEach(pieces.indices, id: \.self) { Text(pieces[$0].text).lineSpacing(lineSpacing).textRenderer(Undrawn()).hidden() }
            Color.clear
        }
    }

    /// 一个代码块一截，两块之间的字一截；截与截之间隔的那个换行去掉。
    private var pieces: [(text: AttributedString, code: Bool)] {
        var pieces: [(text: AttributedString, code: Bool)] = [], start = head.startIndex
        func cut(before next: AttributedString.Index, code: Bool) {
            pieces.append((Paragraphs.row(head, start..<head.characters.index(before: next)), code))
            start = next
        }
        for (code, range) in head.runs[CodeBlockKey.self] where code == true {
            if range.lowerBound > start { cut(before: range.lowerBound, code: false) }
            cut(before: head.characters.index(after: range.upperBound), code: true)
        }
        if start < head.endIndex { cut(before: head.endIndex, code: false) }
        return pieces
    }
}

/// `Text` 有两套折行：能选字的、自己画字的（`TextRenderer`）是一套，别的是另一套，行内代码长的段落在少数宽度下差一两行（Xcode 27 实测）。
/// 不画的那一份挂上它，和看得见、能选字的那一份折在同样的地方。
nonisolated private struct Undrawn: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {}
}
#endif
