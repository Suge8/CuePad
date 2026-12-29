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
                BoardColumn(column: item, board: board, earlier: $showsEarlier, headLead: scoped && item == .todo ? max(0, Chrome.control + Spacing.item - BoardWidths.margin(room: room)) : 0)
                    .frame(width: BoardWidths.column(item, room: room))
            }
        }
        .frame(minWidth: room)
        #if os(macOS)
        // Mac 的列头那一排就是标题栏那一排：列与列之间空着的那截按住拖窗口。垫在滚动区的内容里：要横滑时按下归滚动区，垫在它后面的接不到（HID 实测）
        .background(alignment: .top) { Color.clear.frame(height: Chrome.band).windowDragArea() }
        #endif
    }
}

/// 四列各多宽。定三副样子：最窄时一样宽（再窄就横滑）；常用的窗口里先让中间两列放得下一行标题；宽窗口里等你的最宽（右边还有一列时间与项目），
/// 进行中次之，两头最窄。之间按这一块多宽匀着走，拖窗口时不跳；比最宽那副还宽时整块居中，卡不再拉长。
/// 否决过中间两列永远一样宽、按固定比例一直拉大：进行中的字短，右边空着一大块；从一样宽换到那个比例时四列一起跳。
enum BoardWidths {
    #if os(macOS)
    private static let narrowest: CGFloat = 148
    #else
    private static let narrowest: CGFloat = 176
    #endif
    static let gap = BoardCardMetrics.columnGap - 2 * BoardCardMetrics.inset

    /// 是最窄时的几倍：最窄、常用、最宽
    private static func looks(_ column: TaskBoard.Column) -> [CGFloat] {
        switch column {
        case .todo, .done: [1, 1.08, 1.6]
        case .advancing: [1, 1.46, 1.9]
        case .waiting: [1, 1.53, 2.35]
        }
    }

    private static func total(_ look: Int) -> CGFloat { TaskBoard.Column.allCases.reduce(0) { $0 + looks($1)[look] } * narrowest }

    static func column(_ column: TaskBoard.Column, room: CGFloat) -> CGFloat {
        let free = room - gap * CGFloat(TaskBoard.Column.allCases.count - 1), looks = looks(column)
        let from = free < total(1) ? 0 : 1, along = min(max((free - total(from)) / (total(from + 1) - total(from)), 0), 1)
        return (narrowest * (looks[from] + (looks[from + 1] - looks[from]) * along)).rounded(.down)
    }

    /// 整块居中时一边空多少
    static func margin(room: CGFloat) -> CGFloat {
        max(0, room - TaskBoard.Column.allCases.reduce(gap * CGFloat(TaskBoard.Column.allCases.count - 1)) { $0 + column($1, room: room) }) / 2
    }
}
