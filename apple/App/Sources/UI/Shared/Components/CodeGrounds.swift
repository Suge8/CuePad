import SwiftUI

/// 正文里的一个代码块。
nonisolated enum CodeBlockKey: AttributedStringKey {
    typealias Value = Bool
    static let name = "cuepad.codeBlock"
}

/// 正文里每个代码块底下垫一整块，四边比字宽出一圈。字的底色（`backgroundColor`）只垫有字的地方，一行一条、空行断开；
/// 代码另成一个视图又会把一条回答的选择单元切开、代码上写不了批注。
struct CodeGrounds: ViewModifier {
    let text: AttributedString
    /// 字还在来：先把垫底的那层备好，代码出现时不重建出字中的 `Text`。
    let growing: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let codes = text.runs[CodeBlockKey.self].compactMap { code, range in code == true ? NSRange(range, in: text) : nil }
        if codes.isEmpty, !growing {
            content
        } else {
            content.backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                if !codes.isEmpty {
                    GeometryReader { proxy in
                        let passage = Passage(text, layouts.map { ($0.layout, proxy[$0.origin]) })
                        ForEach(codes, id: \.location) { code in
                            let lines = passage.bounds(of: code)
                            if !lines.isNull {
                                ChatBlock.shape.fill(palette.fill)
                                    .frame(width: proxy.size.width + 2 * Spacing.item, height: lines.height + 2 * Spacing.item)
                                    .offset(x: -Spacing.item, y: lines.minY - Spacing.item)
                            }
                        }
                    }
                }
            }
        }
    }
}
