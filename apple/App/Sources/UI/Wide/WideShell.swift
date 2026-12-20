import SwiftUI

/// 宽屏窗口的主体，Mac 的 `MainWindow` 与 iPad 的 `SplitRoot` 共用：会话条、主区的一排（`PaneRow`）、并排的分界、拖放的占位、
/// 会话条放不下时的抽屉与浮在左上的钮（`tools`）、Cue 栏。两端不同的只有栏头让出多少（`inset`）、会话条与浮着的钮长什么样、Cue 栏里放什么。
struct WideShell<Rail: View, Tools: View, Cue: View>: View {
    let focus: WideFocus
    /// 浮层盖着主区时读屏只读浮层（iPad 的页内弹层）。
    var covered = false
    let inset: (_ sizes: WideMetrics, _ index: Int) -> EdgeInsets
    @ViewBuilder let rail: (_ sizes: WideMetrics, _ width: CGFloat) -> Rail
    @ViewBuilder let tools: (WideMetrics) -> Tools
    @ViewBuilder let cue: (_ fits: Bool, _ geometry: GeometryProxy) -> Cue
    @Environment(Workspace.self) private var workspace

    var body: some View {
        GeometryReader { geometry in
            let sizes = WideMetrics(width: geometry.size.width, workspace: workspace)
            HStack(spacing: 0) {
                rail(sizes, sizes.rail)
                Spacer(minLength: 0)
            }
            // 叠在上面的几层按这一排的大小摆；HStack 里的 Spacer 高是 0，侧栏不在时主区会塌成一条线
            .frame(maxHeight: .infinity)
            .overlay { PaneRow(sizes: sizes, window: geometry.size.width, focus: focus) { inset(sizes, $0) } }
            .overlay { if !sizes.fill { ForEach(0..<sizes.widths.count - 1, id: \.self) { BesideDivider(sizes: sizes, index: $0) } } }
            .overlay { WideDropFeedback(window: geometry.size.width) }
            .overlay {
                ZStack(alignment: .topLeading) {
                    if !sizes.fill, !sizes.railFits {
                        RailDrawer(open: workspace.railDrawer, close: { workspace.railDrawer = false }) { rail(sizes, Chrome.rail) }
                    }
                    tools(sizes)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .readerHidden(covered)
            .overlay {
                CueDock(sizes: sizes, width: geometry.size.width, focus: focus) {
                    cue($0, geometry)
                }
            }
            .reportsWideFits(sizes, to: workspace)
        }
    }
}

/// 这一排里的那一页连同它的栏头。页不在这一排时照样挂着、垫在最左那块底下（`PaneRow`）。
struct PageLayer: View {
    let column: Workspace.Column
    @Environment(Workspace.self) private var workspace
    @Environment(\.headInset) private var inset
    @Environment(\.underCue) private var under
    @State private var top = PageTop()

    var body: some View {
        let page = workspace.pageRoute
        ZStack(alignment: .top) {
            RouteBody(route: page, column: column)
            if let page, page != .search, workspace.overlay == nil { head(page).padding(.trailing, under) }
        }
        .environment(top)
    }

    @ViewBuilder private func head(_ page: Route) -> some View {
        if page == .progress {
            WideColumnHead(column: column).padding(inset).frame(height: Chrome.band)
        } else {
            WideColumnHead(column: column).padding(inset).frame(height: Chrome.band).windowDragArea()
        }
    }
}

struct SessionLayer: View {
    let route: SessionRoute
    let column: Workspace.Column

    var body: some View { RouteBody(route: .session(route), column: column) }
}

/// 点开盖在页上的那一层：灵感、规则文件。
struct CoverLayer: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.underCue) private var under
    /// 盖着的那条灵感，收起时留到淡完。
    @State private var card: UUID?

    var body: some View {
        ZStack {
            if workspace.isLibraryReady, let card { CardCover(cardID: card) { if workspace.openCard == nil { self.card = nil } }.id(card) }
            LibraryCover()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cardFlightCover()
        .padding(.trailing, under)
        .zIndex(1)
        .onChange(of: workspace.openCard, initial: true) { if let open = workspace.openCard { card = open } }
    }
}

/// 墙上那张卡还在屏上时，打开是它长成这一层、关上缩回去（`CardFlight`，飞的是渲染端的一层纸）；否则与减弱动态效果时原地淡入淡出。
/// 都不动这一层的几何：前台每帧几何变化会让 AppKit 重算整窗的鼠标跟踪区。编辑器挂好、纸飞到了才露出，收起后等淡完、纸落回卡上才撤（`gone`）。
private struct CardCover: View {
    let cardID: UUID
    let gone: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var mounted = false
    @State private var ready = false
    /// 正飞过来：编辑器挂好了也等飞到再露。
    @State private var flying = false
    /// 这一次是飞来的：到了当场露出，纸在上面淡掉。
    @State private var flew = false
    @State private var shown = false
    /// 关上时正文交给了飞回去的纸：同一帧撤掉，不随盖层淡。
    @State private var handedOff = false
    @State private var settled = false
    @State private var faded = false

    private var isOpen: Bool { workspace.openCard == cardID }

    var body: some View {
        ZStack {
            if mounted {
                IdeaPane(cardID: cardID, covers: true, close: { workspace.close(.card(cardID)) }, ready: {
                    ready = true
                    reveal()
                }, handedOff: handedOff)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .debugSettling(isOpen ? !settled : !faded)
        .task {
            await NextFrame.wait()
            if isOpen { await open() }
        }
        .onChange(of: isOpen) {
            if !isOpen { collapse() } else if mounted { Task { await open() } }
        }
    }

    private func open() async {
        flew = workspace.cardFlight.depart(cardID, flies: !reduceMotion)
        flying = flew
        if !mounted {
            // 起飞先上屏，挂编辑器的那次重排排在后面，不压住起飞的头几帧
            if flew { await NextFrame.wait() }
            mounted = true
        }
        guard flew else { return reveal() }
        guard await workspace.cardFlight.arrived(cardID) else { return }
        flying = false
        reveal()
    }

    private func reveal() {
        guard isOpen, ready, !flying, !shown else { return }
        #if os(macOS)
        workspace.presses.opened(cardID)
        #endif
        handedOff = false
        guard flew else { return withAnimation(Motion.fade) { shown = true } completion: { settled = true } }
        withTransaction(Transaction(animation: nil)) { shown = true }
        workspace.cardFlight.land(cardID)
        Task {
            try? await Task.sleep(for: .seconds(Motion.Fade.duration))
            settled = true
        }
    }

    private func collapse() {
        // 放到旁边并排的不缩回墙上：它在旁边那一块接着开着
        let landing = workspace.cardFlight.home(cardID, flies: !reduceMotion && !workspace.panes.contains(.card(cardID)))
        if landing != nil { withTransaction(Transaction(animation: nil)) { handedOff = true } }
        withAnimation(Motion.fade) { shown = false } completion: { if landing == nil { finish() } }
        guard let landing else { return }
        Task {
            await landing.value
            finish()
        }
    }

    private func finish() {
        guard !isOpen else { return }
        faded = true
        #if os(macOS)
        workspace.finishClosingCard()
        #endif
        gone()
    }
}

private struct LibraryCover: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        ZStack {
            if workspace.isLibraryReady, let file = workspace.openLibraryFile {
                RouteBody(route: .libraryFile(file), column: workspace.pageHost)
                    .overlay(alignment: .top) { LibraryFileHead(file: file) }
                    .id(file).transition(.opacity)
            }
        }
        .animation(Motion.fade, value: workspace.openLibraryFile)
    }
}
