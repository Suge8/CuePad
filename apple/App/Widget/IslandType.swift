import SwiftUI

/// 收起时与锁屏那张卡都不随动态字体放大：系统给收起的一侧 52pt 上下，锁屏那张封顶 160pt 高，放大了排不下，被裁掉的是最后几行。
nonisolated enum IslandType {
    /// 系统把收起时的内容裁在 28pt 高以内，再大一点脚就被切掉
    static let face: CGFloat = 28
    static let disc: CGFloat = 22
    static let narrow: CGFloat = 26

    static let word = Font.system(size: 16, weight: .medium)
    static let question = Font.system(size: 20, weight: .medium)
    static let row = Font.system(size: 15)
    static let button = Font.system(size: 14.5, weight: .medium)
    static let buttonHeight: CGFloat = 30
    static let time = Font.system(size: 14.5, weight: .medium, design: .rounded)
    /// 放得下 "59:59" 与 "23小时"
    static let timeWidth: CGFloat = 50

    static let posterCount = Font.system(size: 40, weight: .semibold, design: .rounded)
    static let posterWord = Font.system(size: 17, weight: .medium)
    static let posterQuestion = Font.system(size: 21, weight: .semibold)
    static let posterRow = Font.system(size: 15, weight: .medium)
}
