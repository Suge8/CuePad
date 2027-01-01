import SwiftUI

/// 宽屏主区的一排（Mac 的 `MainWindow`、iPad 的 `SplitRoot` 共用）。每一块一个托管视图，按它是什么认（`WideMetrics.Piece`），不按排第几：
/// 换了位置、挤宽挤窄都还是那一个视图，位置与宽只是给它的数，页不重摆，焦点、滚动、选区留在原处。
/// 页那一块一直挂着：不在这一排时垫在最左那块底下藏着，里面一页都不露，回来不用重排。从右头走掉的块滑出去之前照旧画着；
/// 被原地换下的块留在原格、垫在新块底下，新块盖在上面淡入（`WideColumnSlide.Arrival`），这一排落定才藏起（`Workspace.leaving`）。
/// 兄弟视图的先后只看块是什么、与位置无关（`Item.id`）：换位时系统不用挪视图。垫着的块例外，排在最底下、先换下的更靠下。
struct PaneRow: View {
    let sizes: WideMetrics
    let focus: WideFocus
    /// 第 `index` 块栏头两侧让出多少。
    let inset: (_ index: Int) -> EdgeInsets
    @Environment(Workspace.self) private var workspace

    private struct Item: Identifiable {
        let pane: WideNavigation.Pane?
        /// 在这一排第几块；挂着的页、正滑走的块照它最后会在的那一格算，垫着的块是它垫的那一格。
        let index: Int
        let placed: Bool
        /// 摆在第 `index` 格上（否则是从右头滑走的块）。
        var inSlot = true
        /// 认这一块的名字，也是兄弟视图的先后（小的在下）：页垫底；会话右边挂着的在最上，预览铺满时从会话上面长开、收回时盖着会话滑回去。
        /// 挂着的按它是谁的认：换成另一个会话的是另一块，网页不沿用。
        var id: String {
            switch pane {
            case .page?, nil: "0"
            case .session(let route)?: "1\(route.page)"
            case .card(let id)?: "2\(id)"
            case .works(let owner)?: "3\(owner)"
            case .preview(let owner)?: "4\(owner)"
            }
        }
    }

    private var items: [Item] {
        let panes = workspace.panes
        var items = panes.indices.map { Item(pane: panes[$0], index: $0, placed: true) }
        let placed = Set(items.map(\.id))
        let left = workspace.leaving.map { Item(pane: $0.pane, index: $0.under ?? panes.count, placed: false, inSlot: $0.under != nil) }.filter { !placed.contains($0.id) }
        if !(items + left).contains(where: { $0.pane?.page != nil }) { items.append(Item(pane: nil, index: 0, placed: false)) }
        return left.filter(\.inSlot) + (items + left.filter { !$0.inSlot }).sorted { $0.id < $1.id }
    }

    /// 原地换块时新旧两块的胶囊互相交接（`CapsuleSpan`）：新块认它换下的那一块，垫在底下的旧块认换下它的那一块。
    private func handoff(_ item: Item) -> CapsuleHandoff? {
        if item.placed { return workspace.leaving.last { $0.under == item.index }.map { .replaces($0.pane) } }
        // 不在这一排的还有挂着的页（`pane` 为 nil）与从右头滑走的（`inSlot` 为否），都不是被换下的
        let panes = workspace.panes
        return item.pane != nil && item.inSlot && panes.indices.contains(item.index) ? .replacedBy(panes[item.index]) : nil
    }

    private func arrival(_ item: Item, before: WideMetrics) -> WideColumnSlide.Arrival {
        if before.widths.count < sizes.widths.count, item.index == sizes.widths.count - 1 { return .slides(from: sizes.window, before: before.shape) }
        return item.placed && workspace.leaving.contains { $0.under == item.index } ? .covers : .waits
    }

    var body: some View {
        let before = focus.before(sizes), window = sizes.window
        ZStack(alignment: .topLeading) {
            ForEach(items) { item in
                let leading = item.index == 0
                let origin = item.inSlot ? sizes.origin(item.index) : window
                let left = item.inSlot ? nil : item.pane.flatMap { before?.spans[WideMetrics.Piece($0)] }
                let width = left?.width ?? sizes.width(item.index)
                WideColumnHost(
                    slot: item.placed ? .pane(Workspace.Column(index: item.index)) : nil, focus: focus, origin: origin, width: width, top: sizes.margin, shape: sizes.shape,
                    hidden: !item.placed || (leading ? sizes.fill : origin >= window), rounds: item.inSlot ? sizes.rounds(item.index) : (true, true),
                    arrival: before.map { arrival(item, before: $0) }
                ) {
                    PaneColumn(pane: item.pane, index: item.index, placed: item.placed)
                        .environment(\.headInset, inset(item.index))
                        .environment(\.capsuleHandoff, handoff(item))
                        .environment(\.paneCapsules, focus.capsules)
                        #if os(macOS)
                        .pageActive(!(leading && sizes.fill))
                        #endif
                }
                .frame(width: width)
                .padding(.leading, origin).padding(.vertical, sizes.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                #if os(iOS)
                // 一直伸到窗口下缘，横条、键盘盖住的那一截由块里的页自己让（同 `CueDock`）：回复框停在它们上方，对话在横条后面透出来，同手机。
                // 不在外面让键盘：块变高是另一个托管视图里的事，带不过键盘的动画，收键盘、发出时回复框连同对话一帧落到底
                .ignoresSafeArea([.container, .keyboard], edges: .bottom)
                #endif
            }
        }
        // 滑走的块摆在窗口右缘外，这一排算下来比窗口宽：框死成窗口的宽、靠左，不然外面按居中摆，整排跟着左移半个块
        .frame(width: window, alignment: .leading)
    }
}

/// 一块里画什么。点开盖在页上的那一层（`CoverLayer`）跟着页那一块；页不在这一排时盖在最左那块上。
private struct PaneColumn: View {
    let pane: WideNavigation.Pane?
    let index: Int
    let placed: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let column = Workspace.Column(index: index)
        ZStack(alignment: .top) {
            switch pane {
            case .session(let route)?: SessionLayer(route: route, column: column)
            case .card(let id)?: IdeaPane(cardID: id) { workspace.closeColumn(column) }
            case .works(let owner)?: WorksPane(session: owner)
            case .preview(let owner)?:
                if let preview = workspace.livePreviews[owner] { LivePreviewPane(preview: preview) }
            case .page?, nil: PageLayer(route: pane?.page, column: column)
            }
            if placed, column == workspace.pageHost { CoverLayer() }
        }
        .ignoresSafeArea(.container, edges: .top)
    }
}
