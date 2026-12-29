#if os(iOS)
import CueStore
import SwiftUI

/// 看板的总览：四列并排放不下时的排法（手机竖着拿、iPad 上窄的窗口）。从上往下是该看的次序：等你的一张张大卡横着翻；
/// 在跑的一行一件；待办与今天做完的各收成一块。在跑的露几行按这一屏剩多高排，让底下两块露在第一屏里；整列点开看（`LanePage`）。
/// 否决过页顶一个大数说有几件等你：那一行右边全空。否决过四列排成四行、每行横滑一条卡：四行一样重，最急的等你排在第三，每行只露一张半。
struct BoardOverview: View {
    let board: TaskBoard
    @Environment(\.boardBlank) private var blank
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    /// 整页、在跑的那几行、头一行各排出来多高：别的占剩下的给在跑的排，一行多高跟着字号走（大字号下名字与状态各占一行）
    @State private var whole: CGFloat = 0
    @State private var rows: CGFloat = 0
    @State private var row = BoardLine.height

    /// 字与卡外的数、标题同一条左缘；卡从外面一档起
    static let margin = Spacing.block
    private static let gap = Spacing.part
    private static let widest: CGFloat = 720
    private static let fewest = 3

    var body: some View {
        GeometryReader { room in
            ScrollView {
                if !blank {
                    let lines = workspace.byAttention(board.advancing).flatMap(\.work)
                    let shown = max(Self.fewest, Int((room.size.height - (whole - rows)) / row))
                    VStack(alignment: .leading, spacing: Self.gap) {
                        if !board.held.isEmpty {
                            VStack(alignment: .leading, spacing: Spacing.group) {
                                if let off = board.unreachable(at: workspace.services.speech) {
                                    DottedLines(off).font(Typography.secondary).foregroundStyle(palette.ink3).padding(.horizontal, Self.margin + Spacing.tight).transition(.opacity)
                                }
                                if !board.ready.isEmpty { WaitShelf(held: board.ready).transition(.opacity) }
                                if !board.later.isEmpty { LaterStack(held: board.later).padding(.horizontal, Self.margin + Spacing.tight).zIndex(1).transition(Motion.surface(from: .top)) }
                            }
                        }
                        if !lines.isEmpty { running(lines, shown: shown) }
                        HStack(spacing: Spacing.item) {
                            BoardTile(column: .todo, board: board, face: face)
                            BoardTile(column: .done, board: board, face: face)
                        }
                        .padding(.horizontal, Self.margin)
                    }
                    .padding(.top, Spacing.item)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { whole = $0 }
                    .padding(.bottom, Self.gap)
                    .frame(maxWidth: Self.widest).frame(maxWidth: .infinity)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .boardLane(.advancing)
            .boardLift(board.draggables(.advancing) + board.draggables(.waiting), on: board, face: face)
            .boardStage()
        }
        .animation(Motion.nudge, value: whole - rows)
    }

    private func running(_ lines: [TaskBoard.Work], shown: Int) -> some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    Text(TaskBoard.Column.advancing.title).font(Typography.heading)
                    BoardCount(column: .advancing, count: board.count(.advancing)).font(Typography.bodyBold)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TaskBoard.Column.advancing.title).accessibilityValue("\(board.count(.advancing))")
                .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Spacing.item)
                if lines.count > shown { BoardWhole(column: .advancing) }
            }
            VStack(spacing: 0) {
                ForEach(lines.prefix(shown)) { work in
                    BoardTaskCard(item: work.item, look: .line, opened: .constant(nil))
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if work.id == lines.first?.id { row = $0 } }
                        .boardFlight(work.id, flies: false).benchSpot(work.item.id)
                        .boardDraggable(.task(work.item.id), flight: work.id, session: work.agent?.state.sessionID)
                        .zIndex(workspace.lineup.movers.contains(work.id) ? 1 : 0)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rows = $0 }
            .padding(.horizontal, -BoardLine.bleed)
        }
        .padding(.horizontal, Self.margin + Spacing.tight)
        .boardArea(.advancing, on: board, face: face)
    }

    private func face(_ flight: TaskBoard.Flight) -> AnyView? {
        if let work = board.advancing.first(where: { $0.id == flight }) {
            return AnyView(BoardTaskCard(item: work.item, look: .line, opened: .constant(nil)).paper())
        }
        return board.held.first { $0.id == flight }.map { AnyView(BoardWaitCard(held: $0, great: true)) }
    }
}

private struct BoardCount: View {
    let column: TaskBoard.Column
    let count: Int
    @Environment(\.palette) private var palette

    var body: some View { Text(count, format: .number).counting(count).foregroundStyle(column.countInk(palette)) }
}

/// 看整列。
private struct BoardWhole: View {
    let column: TaskBoard.Column
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Button { workspace.push(.lane(column)) } label: {
            HStack(spacing: Spacing.tight) {
                Text("全部")
                Chevron(.forward)
            }
            .font(Typography.secondary).foregroundStyle(palette.ink3)
            .contentShape(.rect.inset(by: -Spacing.group))
        }
        .buttonStyle(PressStyle(.inline))
    }
}

/// 等你的那几张，横着一张张翻：一张几乎占满一屏宽，露出下一张的一条边。只有一张时占满。
private struct WaitShelf: View {
    let held: [TaskBoard.Held]
    @ScaledMetric(relativeTo: .title) private var height: CGFloat = 148

    private static let share = 0.88
    private static let widest: CGFloat = 400

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: Spacing.item) {
                ForEach(held) { item in
                    BoardWaitCard(held: item, great: true)
                        .frame(height: height)
                        .containerRelativeFrame(.horizontal) { [alone = held.count == 1] width, _ in alone ? width : min((width * Self.share).rounded(), Self.widest) }
                        .boardFlight(item.id, flies: false).benchSpot(item.id)
                        .boardDraggable(.task(item.item.id), flight: item.id, session: item.session.sessionID)
                }
            }
            .scrollTargetLayout()
        }
        .safeAreaPadding(.horizontal, BoardOverview.margin)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.never)
        .scrollClipDisabled()
        .boardLane(.waiting)
        .frame(height: height)
    }
}

/// 总览底下收着的一列：几件、是什么，底是点开那一页顶上的那片（待办是天与纸飞机，做完的是最近一周的浪）。拖着的卡放到它上面就进那一列。
private struct BoardTile: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    let face: (TaskBoard.Flight) -> AnyView?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.boardMoves) private var moves
    @ScaledMetric(relativeTo: .title2) private var height: CGFloat = 116

    var body: some View {
        let count = board.count(column), title = column == .done ? String(localized: "今天完成") : column.title
        let words = BoardTileWords(count: count, title: title)
        Button { workspace.push(.lane(column)) } label: {
            Group { if column == .todo { words.skyShaded() } else { words } }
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
        .boardArea(column, on: board, face: face)
    }

    @ViewBuilder private func picture(_ size: CGSize) -> some View {
        if column == .todo {
            let period = CueSky.period(dark: palette.dark)
            GrainSky(period: period, size: size, horizon: 0.62)
            PaperFleet(board: board, period: period, size: size, seats: Self.seats)
        } else {
            let tide = CGSize(width: size.width, height: size.height * 0.6)
            DoneTide.hills(board.doneDays.last(7), size: tide).offset(y: size.height - tide.height)
        }
    }

    private static let seats = [Fleet.Seat(x: 0.24, y: 0.76, near: 0.7), Fleet.Seat(x: 0.76, y: 0.78, near: 0.7), Fleet.Seat(x: 0.5, y: 0.66, near: 0.5)]
}

private struct BoardTileWords: View {
    let count: Int
    let title: String
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Text(count, format: .number).counting(count).font(Typography.heading)
            Text(title).font(Typography.body)
        }
        .foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, Spacing.panel).padding(.top, Spacing.group)
    }
}
#endif
