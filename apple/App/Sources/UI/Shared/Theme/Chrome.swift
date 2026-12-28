import SwiftUI

enum Chrome {
    #if os(macOS)
    /// 窗口最顶那一排的高：系统按统一工具栏定，红绿灯在它的中线上；三栏的栏头都排在这一排。
    static let band: CGFloat = 52
    /// 会话条每一行行首图标那一列的左沿离窗口左边：红绿灯的左沿（实测 19.5，落在 4 点格上），窗口左边从红绿灯到最底下一行同一条线。
    static let lead: CGFloat = 20
    /// 开合钮（`SidebarToggle`，一颗 `ControlSize.compact` 的无底图标钮）的左沿离窗口左边：红绿灯的右沿（19.5 + 三颗连同间隔 59.5）再隔一档（`Spacing.item`），落在 4 点格上。
    static let toggle: CGFloat = 88
    static func headLead(rail: CGFloat) -> CGFloat { rail > 0 ? Spacing.page : toggle + ControlSize.compact.height + Spacing.item }
    #else
    /// 纸顶上放栏头的那一排：胶囊上下各离纸边一截；与 Cue 那一栏的页头一样高，两处的字在一条线上。
    static let band: CGFloat = FloatingHeaderLayout.root
    static let lead: CGFloat = Spacing.inset
    static func headLead(rail: CGFloat) -> CGFloat { rail > 0 ? Spacing.page : lead + 2 * (control + Spacing.item) }
    #endif
    static var control: CGFloat { ControlSize.regular.height }
    static let rail: CGFloat = 256
    #if os(iOS)
    static let icon: CGFloat = 24
    static let railGap: CGFloat = 10
    #else
    static let icon: CGFloat = 20
    static let railGap: CGFloat = 8
    #endif
    #if os(iOS)
    /// 比别处的列表矮一档：行与行之间另有一档空，合起来一行仍有 44 接手指
    static let row: CGFloat = 42
    #else
    static let row = RowMetrics.height
    #endif
    /// 会话条里字与图形的两条竖线离行的两头多远：项目图标在它那一列里居中，两边各空出来的一截。标题、卡里的字、行尾的数都落在这两条线上
    static var railEdge: CGFloat { (icon - Glyph.railProject) / 2 }
    static let groupHeader: CGFloat = 28
    static let pad = Spacing.tight
    static let groupGap = Spacing.group
    static let fade = Spacing.block
    static var gutter: CGFloat { lead - RowMetrics.bleed }
}
