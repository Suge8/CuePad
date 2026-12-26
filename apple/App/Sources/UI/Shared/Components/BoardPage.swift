import CueStore
import SwiftUI

/// 看板一页横着怎么分，三端同一份，只看这一页多宽：左边一截是走过的时间（`BoardTrail`），它的右沿是"此刻"；字从"此刻"右边起，左缘只有这一条线。
nonisolated struct BoardMetrics: Equatable {
    /// "此刻"离页的左沿多远：航迹都走到这里，各行的头也停在这里
    let now: CGFloat
    let lead: CGFloat
    /// 字那一列多宽
    let text: CGFloat
    /// 窄的（手机竖着拿、窄窗口）：一行只写名字与多久，要你定的一次展开一件
    let compact: Bool

    init(width: CGFloat) {
        compact = width < 560
        now = (compact ? width * 0.18 : min(340, width * 0.25)).rounded()
        lead = now + (compact ? 28 : 44)
        text = max(0, min(720, width - lead - (compact ? 16 : 32)))
    }

    /// 等你的那颗球、在跑的头
    var planet: CGFloat { compact ? 34 : 46 }
    var head: CGFloat { compact ? 14 : 16 }
    var scale: TrailScale { TrailScale(length: (now / DotField.cell).rounded(.down) * DotField.cell) }

    #if os(macOS)
    static let row: CGFloat = 36
    #else
    static let row: CGFloat = 44
    #endif
}

extension EnvironmentValues {
    @Entry var boardMetrics = BoardMetrics(width: 0)
}

/// 进展那一页，三端同一份：读共用的那次读取（`SessionFeed.board`）、按项目范围筛。
struct BoardScreen: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @State private var shown: TaskBoard?

    var body: some View {
        let scope = workspace.scopedProject
        BoardPage(board: (shown ?? services.sessionFeed.board).only(scope))
            // 换范围是整块换内容：让位的动画与数字滚动都不跟着走（跟着走时每帧重排、数字每帧在 CPU 上重画，掉帧半秒）。
            // `animation = nil` 挡不住里层的 `.animation(_:value:)`，只有 `disablesAnimations` 挡得住
            .transaction(value: scope) { $0.disablesAnimations = true }
            .showingBoard($shown)
    }
}

/// 看板：从上往下是该看的次序——要你定的，在跑的（按项目收拢），今天做完的，待办；左边挂着每条会话走过的时间。
/// 它没有自己的纸，直接待在天上：字的那一截天糊开、蒙一层雾（`BoardVeil`），航迹那一截是清的天。页头浮着，内容从它底下过去。
/// 否决过四列并排（待办与做完的占掉一半宽，一屏二十张一样重的卡，看不出先看哪张）、一块实色的纸（深色下是夜空里挖了一个黑洞）。
private struct BoardPage: View {
    let board: TaskBoard
    @State private var opened: PreviewOpening?

    var body: some View {
        GeometryReader { room in
            let metrics = BoardMetrics(width: room.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !board.isBlank {
                        BoardHeadline(board: board)
                        BoardWaiting(board: board)
                        BoardRunning(board: board)
                        BoardDone(board: board, opened: $opened)
                        BoardTodo(board: board)
                    }
                }
                .frame(width: metrics.text, alignment: .leading)
                .padding(.leading, metrics.lead)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Spacing.section)
                .coordinateSpace(.named(BoardMoves.rows))
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
            .underGlass()
            .modifier(BoardScroll())
            .boardStage(board)
            .background { if !metrics.compact, !board.isBlank { BoardAxis(metrics: metrics) } }
            .environment(\.boardMetrics, metrics)
            .overlay { if board.isBlank { BoardBlank().transition(.opacity.animation(Motion.fade)) } }
        }
        .environment(\.afloat, true)
        .previewPresenter($opened, reply: .cue)
    }
}

/// 拖着一件停在页的上沿、下沿时，页自己往那边滚（`BoardMoves.pull`），手指底下是哪一段跟着重算。
private struct BoardScroll: ViewModifier {
    @State private var position = ScrollPosition()
    @State private var span = Span()
    @Environment(\.boardMoves) private var moves

    private final class Span { var reach: Reach? }

    /// 从内容的起点算，不是滚动视图的偏移量：`scrollTo(point:)` 认的是前者，顶上让给页头的那段不算在内。照偏移量给的话一步都滚不动（实测）
    nonisolated private struct Reach: Equatable {
        let at: CGPoint
        /// 最远能滚到哪：`containerSize` 已经扣掉上下让出的
        let end: CGFloat
        let head: CGFloat

        init(_ scroll: ScrollGeometry) {
            at = CGPoint(x: scroll.contentOffset.x + scroll.contentInsets.leading, y: scroll.contentOffset.y + scroll.contentInsets.top)
            end = max(scroll.contentSize.height - scroll.containerSize.height, 0)
            head = scroll.contentInsets.top
        }
    }

    private static let step: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BoardMoves.space)) } action: { moves?.page = $0 }
            .onScrollGeometryChange(for: Reach.self, of: Reach.init) { old, now in
                // 停在底下时页变短，整页被推回来
                if now.end < min(old.at.y, old.end) { moves?.stirred = .now }
                span.reach = now
                moves?.head = now.head
            }
            .task(id: moves?.pull) {
                guard let edge = moves?.pull else { return }
                while (try? await Task.sleep(for: .milliseconds(16))) != nil {
                    guard let reach = span.reach else { continue }
                    let next = min(max(reach.at.y + (edge == .bottom ? Self.step : -Self.step), 0), reach.end)
                    guard next != reach.at.y else { continue }
                    position.scrollTo(point: CGPoint(x: reach.at.x, y: next))
                    moves?.reaim()
                }
            }
    }
}
