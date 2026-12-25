import SwiftUI

/// 正文里的一个代码块。
nonisolated enum CodeBlockKey: AttributedStringKey {
    typealias Value = Bool
    static let name = "cuepad.codeBlock"
}

/// 正文里每个代码块底下垫的一整块，四边比字宽出一圈。字的底色（`backgroundColor`）只垫有字的地方，一行一条、空行断开；
/// Mac 上代码另成一个视图又会把一条回答的选择单元切开。
/// Mac 整串一个 `Text`，由画字的那一层在画字之前垫（`GroundedText`、出字时 `SettledLines`）；iOS 一段一个 `Text`，同一块的几段排在一起、垫在它们底下（`Paragraphs`）。
/// 否决：在外面照 `Text.LayoutKey` 报的位置垫。它报的位置按窗口记，滚动时每帧都变，屏上每条带代码的回答每帧跟着重排一遍底：
/// 600 条的长对话往上翻，主线程指令 21–24G → 76–170G。
nonisolated struct CodeGround {
    private let codes: [NSRange]
    private let starts: [Int]
    private let fill: Color

    static let bleed = EdgeInsets(top: Spacing.item, leading: Spacing.item, bottom: Spacing.item, trailing: Spacing.item)

    /// 没有代码块的是 nil。
    @MainActor init?(under text: AttributedString, fill: Color) {
        codes = text.runs[CodeBlockKey.self].compactMap { code, range in code == true ? NSRange(range, in: text) : nil }
        guard !codes.isEmpty else { return nil }
        starts = Paragraphs.starts(text)
        self.fill = fill
    }

    func draw(_ layout: Text.Layout, in context: GraphicsContext) {
        var paragraph = -1
        let lines = layout.numbered(after: &paragraph).filter { $0.paragraph < starts.count }
            .map { (at: starts[$0.paragraph] + $0.low, rect: $0.line.typographicBounds.rect) }
        let width = lines.map(\.rect.maxX).max() ?? 0
        for code in codes {
            let block = lines.reduce(CGRect.null) { NSLocationInRange($1.at, code) ? $0.union($1.rect) : $0 }
            guard !block.isNull else { continue }
            let ground = CGRect(x: 0, y: block.minY, width: width, height: block.height).insetBy(dx: -Self.bleed.leading, dy: -Self.bleed.top)
            context.fill(ChatBlock.shape.path(in: ground), with: .color(fill))
        }
    }
}

nonisolated struct GroundedText: TextRenderer {
    let ground: CodeGround
    var displayPadding: EdgeInsets { CodeGround.bleed }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        ground.draw(layout, in: context)
        for line in layout { context.draw(line) }
    }
}
