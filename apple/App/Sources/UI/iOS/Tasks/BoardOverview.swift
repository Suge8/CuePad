#if os(iOS)
import CueStore
import SwiftUI

/// 看板的总览：四列并排放不下时的排法（手机竖着拿、iPad 上窄的窗口）。先答两件事：什么在等你定、正在做什么。等你的竖着排开，最先等的那件最大；
/// 在跑的一件两行；这一屏还有余地就接着列今天做完的几件，没有余地时它与待办收成底下一张小列表（`BoardFolds`）。整列点开看（`LanePage`）。
/// 左边只有两条线：卡的边，字的边。
/// 否决过：四列排成四行、每行横滑一条卡（四行一样重，最急的排在第三，每行只露一张半）；页顶一个大数、等你的横着翻
/// （大数那一行右边全空、翻过去才知道还有什么，在跑的被挤得露不全）。
struct BoardOverview: View {
    let board: TaskBoard
    @Environment(\.boardBlank) private var blank
    @Environment(\.palette) private var palette
    @Environment(Workspace.self) private var workspace
    /// 两样固定的（等你的、最底下一行）与头一件各排出来多高：别的占剩下的排在跑的与做完的，一件多高跟着字号走
    @State private var held: CGFloat = 0
    @State private var foot: CGFloat = 0
    @State private var row = BoardLine.height
    @State private var doneRow = BoardLine.doneHeight
    @State private var head: CGFloat = 44

    private static let gap = Spacing.part
    private static let widest: CGFloat = 720
    private static let fewest = 3
    /// 等你的最多排几件，再多的收成一行：在跑的要露得出来
    private static let most = 3

    var body: some View {
        GeometryReader { room in
            ScrollView {
                if !blank {
                    let lines = workspace.byAttention(board.advancing).flatMap(\.work)
                    let fits = fits(lines.count, in: room.size.height)
                    VStack(alignment: .leading, spacing: Self.gap) {
                        if !board.held.isEmpty { waiting.measured($held) }
                        if !lines.isEmpty {
                            section(.advancing, folds: lines.count > fits.running) {
                                ForEach(lines.prefix(fits.running)) { work in
                                    line(work.item, .advancing).measured($row)
                                        .boardFlight(work.id, flies: false).benchSpot(work.item.id)
                                        .boardDraggable(.task(work.item.id), flight: work.id, session: work.agent?.state.sessionID)
                                }
                            }
                        }
                        if fits.done > 0 { section(.done, folds: true) { ForEach(board.done.prefix(fits.done)) { line($0, .done).measured($doneRow) } } }
                        BoardFolds(board: board, listsDone: fits.done > 0, face: face).measured($foot)
                    }
                    .padding(.horizontal, Spacing.block)
                    .padding(.top, Spacing.item).padding(.bottom, Self.gap)
                    .frame(maxWidth: Self.widest).frame(maxWidth: .infinity)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .boardLane(.advancing)
            .boardLift(board.draggables(.advancing) + board.draggables(.waiting), on: board, face: face)
            .boardStage()
        }
        .animation(Motion.nudge, value: held + foot + row + doneRow + head)
    }

    /// 在跑的、今天做完的各露几件：在跑的先占，剩下的够一个标题带一件才列做完的；列出来了，又没有待办，底下那张小列表就不用留位置
    private func fits(_ running: Int, in room: CGFloat) -> (running: Int, done: Int) {
        var left = room - Spacing.item - Self.gap
        if !board.held.isEmpty { left -= held + Self.gap }
        let shown = min(running, max(Self.fewest, Int((left - head - Self.gap - foot) / row)))
        if running > 0 { left -= head + CGFloat(shown) * row + Self.gap }
        if !board.todo.isEmpty { left -= Self.gap + foot }
        return (shown, min(board.done.count, max(0, Int((left - head) / doneRow))))
    }

    private func line(_ item: TaskBoard.Item, _ column: TaskBoard.Column) -> some View {
        BoardTaskCard(item: item, column: column, project: glyph(item.task.projectID), line: true, opened: .constant(nil))
    }

    private var waiting: some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            if let off = board.unreachable(at: workspace.services.speech) {
                DottedLines(off).font(Typography.secondary).foregroundStyle(palette.ink3).padding(.horizontal, Spacing.block).transition(.opacity)
            }
            ForEach(board.held.prefix(Self.most)) { item in
                wait(item)
                    .boardFlight(item.id, flies: false).benchSpot(item.id)
                    .boardDraggable(.task(item.item.id), flight: item.id, session: item.session.sessionID)
            }
            if board.held.count > Self.most {
                Button { workspace.push(.lane(.waiting)) } label: {
                    HStack(spacing: Spacing.tight) {
                        Text("还有 \(board.held.count - Self.most) 件等你")
                        Chevron(.forward)
                    }
                    .font(Typography.secondary).foregroundStyle(palette.ink2)
                    .contentShape(.rect.inset(by: -Spacing.group))
                }
                .buttonStyle(PressStyle(.inline))
                .padding(.leading, Spacing.block)
            }
        }
        .boardLane(.waiting)
    }

    /// 一段：标题是什么、几件，还有没露出来的就点标题看整列（`folds`）
    private func section(_ column: TaskBoard.Column, folds: Bool, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BoardHead(column: column, count: board.count(column), folds: folds)
                .padding(.horizontal, Spacing.block)
                .measured($head)
            rows()
        }
        .boardArea(column, on: board, face: face)
    }

    private func face(_ flight: TaskBoard.Flight) -> AnyView? {
        if let work = board.advancing.first(where: { $0.id == flight }) {
            return AnyView(line(work.item, .advancing).paper())
        }
        return board.held.first { $0.id == flight }.map { AnyView(wait($0)) }
    }

    private func wait(_ held: TaskBoard.Held) -> some View {
        BoardWaitCard(held: held, project: glyph(held.project), place: .overview(lead: held.id == board.held.first?.id))
    }

    /// 只看一个项目时不写是哪个项目
    private func glyph(_ project: UUID) -> Project? { workspace.scopedProject == nil ? workspace.catalog?.project(project) : nil }
}

private extension View {
    func measured(_ height: Binding<CGFloat>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
    }
}

private extension TaskBoard.Column {
    var headline: String { self == .done ? String(localized: "今天完成") : title }
}

private struct BoardHead: View {
    let column: TaskBoard.Column
    let count: Int
    let folds: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private static let height: CGFloat = 32

    var body: some View {
        Button { workspace.push(.lane(column)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text(column.headline).foregroundStyle(palette.ink3)
                Text(count, format: .number).counting(count).foregroundStyle(column.countInk(palette))
                Spacer(minLength: Spacing.item)
                if folds { Chevron(.forward).foregroundStyle(palette.ink3) }
            }
            .font(Typography.meta).lineLimit(1)
            .frame(minHeight: Self.height, alignment: .center).contentShape(.rect.inset(by: (Self.height - ControlSize.target) / 2))
        }
        .buttonStyle(PressStyle(.inline))
        .allowsHitTesting(folds)
        .accessibilityLabel(column.headline).accessibilityValue("\(count)").accessibilityAddTraits(.isHeader)
    }
}

/// 总览底下收着的两列，一列一行，合成一张小列表：是什么、排在最前的是哪件、几件，点开看整列；拖着一张卡时也是落点。
/// 没有待办时不占一行，拖起一张卡才出来接。
private struct BoardFolds: View {
    let board: TaskBoard
    /// 今天做完的已经在上面列着了
    let listsDone: Bool
    let face: (TaskBoard.Flight) -> AnyView?
    @Environment(\.boardMoves) private var moves

    var body: some View {
        let todo = !board.todo.isEmpty || moves?.held != nil
        if todo || !listsDone {
            VStack(spacing: 0) {
                if todo { BoardFold(column: .todo, board: board, face: face) }
                if todo, !listsDone { BoardRule().padding(.leading, BoardFold.text).padding(.trailing, Spacing.block) }
                if !listsDone { BoardFold(column: .done, board: board, face: face) }
            }
            .paper(cornerRadius: Radius.sheet)
        }
    }
}

private struct BoardFold: View {
    let column: TaskBoard.Column
    let board: TaskBoard
    let face: (TaskBoard.Flight) -> AnyView?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.boardMoves) private var moves

    /// 字从哪起：图标那一格之后
    static let text = Spacing.block + BoardLine.gutter
    private static let height: CGFloat = 52

    var body: some View {
        let count = board.count(column), title = column.headline, first = (column == .todo ? board.todo : board.done).first
        Button { workspace.push(.lane(column)) } label: {
            HStack(spacing: 0) {
                Image(column == .todo ? .task : .done).font(Glyph.control).foregroundStyle(column == .todo ? palette.ink3 : palette.replied).frame(width: BoardLine.gutter, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    Text(title).font(Typography.body).foregroundStyle(palette.ink).layoutPriority(1)
                    if let first { Text(verbatim: first.name(at: workspace.services.speech).title.textGlyphs).foregroundStyle(palette.ink3) }
                    Spacer(minLength: 0)
                    Text(count, format: .number).counting(count).foregroundStyle(palette.ink2)
                }
                Chevron(.forward).foregroundStyle(palette.ink3).padding(.leading, Spacing.item)
            }
            .font(Typography.secondary).lineLimit(1)
            .padding(.horizontal, Spacing.block).frame(minHeight: Self.height)
            .background { if moves?.over == column { RoundedRectangle(cornerRadius: Radius.sheet).fill(palette.selection).transition(.opacity) } }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.inline))
        .accessibilityLabel(title).accessibilityValue("\(count)")
        .animation(Motion.fade, value: moves?.over == column)
        .boardArea(column, on: board, face: face)
    }
}
#endif
