#if os(iOS)
import SwiftUI

/// 都不随动态字体放大：系统给收起的一侧 52pt 上下，展开的岛与锁屏那张封顶 160pt 高，放大了排不下，被裁掉的是最后几行。
/// 字每次用时现取：圆体要到之后，下一次画就换上（`RoundedFace`）。
enum IslandType {
    /// 系统把收起时的内容裁在 28pt 高以内，再大一点脚就被切掉
    static let face: CGFloat = 28
    static let disc: CGFloat = 22
    static let narrow: CGFloat = 26

    static var word: Font { RoundedFace.fixed(17) }
    /// 要你定的那句：一行放得下就写得大，两档都放不下的写两行
    static let lines: [CGFloat] = [24, 22]
    static var lineTwo: Font { RoundedFace.fixed(20) }
    static let lineSpacing: CGFloat = 2
    static var row: Font { RoundedFace.fixed(15) }
    static var time: Font { RoundedFace.fixed(14.5) }
    static var button: Font { RoundedFace.fixed(15) }
    static let buttonHeight: CGFloat = 30
    /// 放得下 "59:59" 与 "23 小时"：系统的计时字量不出自己多宽，不定宽就占满一整行
    static let timeWidth: CGFloat = 50
    static var count: Font { RoundedFace.fixed(42, bold: true) }
}

extension View {
    /// 小组件里的字都带着中文排版语言：标点按半宽排、再补半格。圆体-简的标点只有全宽，补完多出半个字（“部署，  还是”）；换成英文的排版语言，标点照字形自己的宽。
    /// 换了以后系统也不再按中文的词折行，会折行的字用 `Text(wholeWords:)`
    func roundedPunctuation() -> some View { typesettingLanguage(Locale.Language(identifier: "en")) }
}
#endif
