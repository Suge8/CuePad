#if os(iOS)
import CueStore
import SwiftUI

/// 看板的总览：四列并排放不下时的排法（手机竖着拿、iPad 上窄的窗口）。从上往下是该看的次序：等你的（`WaitCards`）；
/// 在跑的一行一件；待办与今天做完的各收成一块，点进那一列（`LanePage`）。等你的与在跑的放不下时就地展开（`Overflow`），没有单独的页。
/// 否决过：页顶一个大数说有几件等你，那一行右边全空；四列排成四行、每行横滑一条卡，四行一样重，最急的等你排在第三；
/// 在跑的单独开一页，同样几件换成卡再画一遍，只多看到两行字。
struct BoardOverview: View {
    let board: TaskBoard
    @Environment(\.boardBlank) private var blank
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    @State private var open = false

    /// 字与卡外的数、标题同一条左缘；卡从外面一档起
    static let margin = Spacing.block
    private static let gap = Spacing.part
    private static let widest: CGFloat = 720

    var body: some View {
        ScrollView {
            if !blank {
                VStack(alignment: .leading, spacing: Self.gap) {
                    waiting
                    if !board.advancing.isEmpty { running }
                    HStack(spacing: Spacing.item) {
                        BoardTile(column: .todo, board: board)
                        BoardTile(column: .done, board: board)
                    }
                    .padding(.horizontal, Self.margin)
                }
                .padding(.top, Spacing.item).padding(.bottom, Self.gap)
                .frame(maxWidth: Self.widest).frame(maxWidth: .infinity)
            }
        }
        .boardLane(.advancing)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
        .boardStage()
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            if let off = board.unreachable(at: workspace.services.speech) {
                DottedLines(off).font(Typography.secondary).foregroundStyle(palette.ink3).padding(.horizontal, Spacing.tight).transition(.opacity)
            }
            if board.ready.isEmpty {
                CalmSea().padding(.horizontal, -Self.margin).transition(.opacity)
                if !board.later.isEmpty { LaterStack(held: board.later).padding(.horizontal, Spacing.tight) }
            } else {
                WaitCards(ready: board.ready, later: board.later).transition(.opacity)
            }
        }
        .padding(.horizontal, Self.margin)
    }

    private var running: some View {
        let lines = workspace.byAttention(board.advancing).flatMap(\.work), shown = Overflow.shown(lines.count, open: open)
        return VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(TaskBoard.Column.advancing.title).font(Typography.heading)
                BoardCount(column: .advancing, count: board.count(.advancing)).font(Typography.bodyBold)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TaskBoard.Column.advancing.title).accessibilityValue("\(board.count(.advancing))")
            .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(lines.prefix(shown)) { work in
                    BoardTaskCard(item: work.item, look: .line, opened: .constant(nil))
                        .boardFlight(work.id, flies: false).benchSpot(work.item.id)
                        .boardDraggable(.task(work.item.id), flight: work.id, session: work.agent?.state.sessionID)
                        .zIndex(workspace.lineup.movers.contains(work.id) ? 1 : 0)
                }
            }
            .padding(.horizontal, -BoardLine.bleed)
            if Overflow.hides(lines.count) { OverflowButton(hidden: lines.count - shown, open: $open) {}.padding(.vertical, Spacing.item) }
        }
        .padding(.horizontal, Self.margin + Spacing.tight)
        .boardArea(.advancing, on: board)
    }
}

/// 没有等你的事：一道平的、停着的浪横过整屏，散进页里。
private struct CalmSea: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Text("没有等你的事").font(Typography.wait).foregroundStyle(palette.ink)
            .padding(.horizontal, BoardOverview.margin + Spacing.tight)
            .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
            .calmWave(depth: 150, shore: 104)
    }
}

private struct BoardCount: View {
    let column: TaskBoard.Column
    let count: Int
    @Environment(\.palette) private var palette

    var body: some View { Text(count, format: .number).counting(count).foregroundStyle(column.countInk(palette)) }
}

/// 总览底下收着的一列：几件、是什么，底是点开那一页顶上的那片（待办是天与纸飞机），做完的是今天那几件的成果图（`DonePrints`）。拖着的卡放到它上面就进那一列。
private struct BoardTile: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.boardMoves) private var moves
    @ScaledMetric(relativeTo: .title2) private var height: CGFloat = 116

    var body: some View {
        let count = board.count(column), title = column == .done ? String(localized: "今天完成") : column.title
        let words = BoardTileWords(count: count, title: title, finished: column == .done)
        Button { workspace.push(.lane(column)) } label: {
            Group { if column == .todo { words.skyInked() } else { words } }
                .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
                .background { GeometryReader { box in picture(box.size) } }
                .overlay { if moves?.over == column { palette.selection.transition(.opacity) } }
                .clipShape(.rect(cornerRadius: Radius.sheet))
                .background { if column == .done { Color.clear.paper(cornerRadius: Radius.sheet) } }
                .contentShape(.rect(cornerRadius: Radius.sheet))
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityLabel(title).accessibilityValue("\(count)")
        .animation(Motion.fade, value: moves?.over == column)
        .boardArea(column, on: board)
    }

    @ViewBuilder private func picture(_ size: CGSize) -> some View {
        if column == .todo {
            let period = CueSky.period(dark: palette.dark)
            GrainSky(period: period, size: size, horizon: 0.62)
            PaperFleet(board: board, period: period, size: size, seats: Self.seats)
        } else {
            DonePrints(items: board.fresh, size: size)
        }
    }

    private static let seats = [Fleet.Seat(x: 0.30, y: 0.74, near: 1), Fleet.Seat(x: 0.76, y: 0.80, near: 0.75), Fleet.Seat(x: 0.60, y: 0.60, near: 0.5)]
}

/// 今天做完的，像洗出来的几张照片摊在桌上：有图的在前，没图的那张印着它项目的图标；一件都没有时是一张还没印的相纸。
private struct DonePrints: View {
    let items: [TaskBoard.Item]
    let size: CGSize
    @Environment(\.palette) private var palette

    var body: some View {
        let shown = Array((items.filter { $0.shot != nil } + items.filter { $0.shot == nil }).prefix(Self.seats.count))
        ZStack {
            if shown.isEmpty {
                photo(nil, at: Self.seats[0])
            }
            ForEach(Array(shown.enumerated()).reversed(), id: \.element.id) { index, item in photo(item, at: Self.seats[index]) }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false).readerHidden(true)
    }

    private func photo(_ item: TaskBoard.Item?, at seat: Seat) -> some View {
        let width = size.width * 0.5
        return Group {
            if let shot = item?.shot {
                BoardShot(shot: shot, group: "today", shape: .wall) { _ in }
            } else {
                palette.fill.aspectRatio(DeliverableTile.wall, contentMode: .fit).overlay {
                    if let project = item?.project { Image(ProjectGlyph.icon(project)).font(Glyph.project(28)).foregroundStyle(palette.projectMark(project.color)) }
                }
            }
        }
        .frame(width: width)
        .clipShape(.rect(cornerRadius: Radius.chip)).padding(Spacing.tight)
        .paper(cornerRadius: Radius.chip + Spacing.tight)
        .rotationEffect(.degrees(seat.turn))
        .position(x: size.width * seat.x, y: size.height * seat.y)
    }

    private struct Seat {
        let x, y: CGFloat
        let turn: Double
    }

    /// 最前面的那张在中间，后面的往两边歪；底下出了卡的边
    private static let seats = [Seat(x: 0.5, y: 0.78, turn: -3), Seat(x: 0.84, y: 0.84, turn: 9), Seat(x: 0.17, y: 0.88, turn: -11)]
}

private struct BoardTileWords: View {
    let count: Int
    let title: String
    let finished: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Text(count, format: .number).counting(count).font(Typography.heading).foregroundStyle(finished ? palette.finished : palette.ink)
            Text(title).font(Typography.body)
        }
        .foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, Spacing.panel).padding(.top, Spacing.group)
    }
}
#endif
