import SwiftUI

nonisolated enum Glyph {
    static let mark = Font.system(size: 9, weight: .bold)
    static let chevronSize: CGFloat = 11
    static func at(_ size: CGFloat) -> Font { .system(size: size, weight: .semibold) }
    static func project(_ size: CGFloat) -> Font { .system(size: size, weight: .medium) }
    static let small = Font.system(size: 12, weight: .semibold)
    static let rowSize: CGFloat = 13
    static let row = Font.system(size: rowSize, weight: .medium)
    static let controlSize: CGFloat = 15
    static let control = Font.system(size: controlSize)
    static let controlBold = Font.system(size: 15, weight: .semibold)
    static let largeSize: CGFloat = 20
    static let large = Font.system(size: largeSize)
    static let projectIdentity: CGFloat = 24
    static let hero = Font.system(size: 56)

    /// 会话条里的记号跟着正文的大小走：Mac 正文 14、触屏 17，同一个数搬到触屏上图形都显小（手机侧栏被说"字号层级怪，没有 Mac 好看"）。
    /// `railMark` 是行首行尾的状态记号，`railProject` 是项目图标，`railCard` 是等你的卡里第二行的小图标，`railTool` 是底下那排钮。
    #if os(iOS)
    static let railMark: CGFloat = 14
    static let railProject: CGFloat = 16
    static let railCard: CGFloat = 13
    static let railTool = Font.system(size: 18)
    #else
    static let railMark: CGFloat = 12
    static let railProject: CGFloat = 13
    static let railCard: CGFloat = 11
    static let railTool = control
    #endif
}
