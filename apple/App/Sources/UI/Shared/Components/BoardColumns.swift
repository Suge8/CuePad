import CueStore
import SwiftUI

struct BoardColumns: View {
    let board: TaskBoard
    /// 卡离两头多远：四列放不下要横滑时，列一直滑到纸边才被裁掉
    let leading: CGFloat
    let trailing: CGFloat
    /// 项目范围那颗钮（`ProjectScopeSlot`）排在最左一列上面，与它的列头合用这一列的宽：单独给钮留一条的话，钮底下整条是空的，
    /// iPad 横屏还把等你那一列挤到只露半列。
    var scoped = false
    @State private var showsEarlier = DebugHooks.showsDone

    var body: some View {
        GeometryReader { proxy in
            let leading = leading - BoardCardMetrics.inset, trailing = trailing - BoardCardMetrics.inset
            ScrollView(.horizontal) { columns(proxy.size.width - leading - trailing) }
                .safeAreaPadding(.leading, leading).safeAreaPadding(.trailing, trailing)
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.never)
                .boardStage()
        }
    }

    private func columns(_ room: CGFloat) -> some View {
        HStack(alignment: .top, spacing: BoardWidths.gap) {
            ForEach(TaskBoard.Column.allCases, id: \.self) { item in
                BoardColumn(column: item, board: board, earlier: $showsEarlier, headLead: scoped && item == .todo ? Chrome.control + Spacing.item : 0)
                    .frame(width: BoardWidths.column(item, room: room))
            }
        }
        #if os(macOS)
        // Mac 的列头那一排就是标题栏那一排：列与列之间空着的那截按住拖窗口。垫在滚动区的内容里：要横滑时按下归滚动区，垫在它后面的接不到（HID 实测）
        .background(alignment: .top) { Color.clear.frame(height: Chrome.band).windowDragArea() }
        #endif
    }
}

enum BoardWidths {
    #if os(macOS)
    static let minColumn: CGFloat = 148
    #else
    static let minColumn: CGFloat = 176
    #endif
    static let gap = BoardCardMetrics.columnGap - 2 * BoardCardMetrics.inset

    static func column(_ column: TaskBoard.Column, room: CGFloat) -> CGFloat {
        let all = TaskBoard.Column.allCases
        let free = room - gap * CGFloat(all.count - 1), shares = all.reduce(0) { $0 + $1.share }
        guard free * (all.map(\.share).min() ?? 1) / shares >= minColumn else { return max(minColumn, free / CGFloat(all.count)) }
        return (free * column.share / shares).rounded(.down)
    }
}
