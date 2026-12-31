#if os(iOS)
import SwiftUI

extension View {
    func presentPanel<Item: Identifiable>(
        item: Binding<Item?>, style: PanelStyle, close: ClosePanel, @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        Group {
            switch style {
            case .fullScreen:
                self.fullScreenCover(item: item) { content($0).modalPage(close.of($0.id)) }
            case .bubble(let source, let width):
                let shown = item.wrappedValue
                self.modifier(BubbleSlot(key: shown.map { AnyHashable($0.id) }, source: source, width: width, close: close) { if let shown { content(shown) } })
            case .sheet, .bare:
                self.sheet(item: item) { content($0).modalPage(close.of($0.id)) }
            }
        }
    }

    fileprivate func modalPage(_ close: ClosePanel) -> some View {
        panelHost()
            .environment(\.closePanel, close)
            .environment(\.headerHost, .navigationBar)
            .environment(\.headerGivesWay, false)
            .environment(\.headerGrown, false)
            .pageActive(true, inherits: false)
            .environment(\.pagePrefetch, false)
    }
}

/// 挂在页里、控件上的气泡画不出控件那么大的框（输入框还把它裁掉），所以不各画各的。一次只开一个：手指落在开着的那个外面就先关它，再点出下一个。
@Observable
final class PanelHost {
    struct Shown {
        let token: UUID
        let identity: AnyHashable
        var source: BubbleSource
        /// 位置只量过一次的（按下处、栏里的问号），窗口换了宽窄后重新给一个；跟着控件的自己会变，没有
        let remeasured: (() -> BubbleSource)?
        let width: BubblePlacement.Width
        let content: PanelContent
        let close: ClosePanel
    }

    private(set) var shown: Shown?

    func show(_ entry: Shown) { shown = entry }

    func present(
        token: UUID, key: AnyHashable, source: BubbleSource, remeasured: (() -> BubbleSource)? = nil, width: BubblePlacement.Width, close: ClosePanel, content: PanelContent
    ) {
        show(Shown(token: token, identity: [AnyHashable(token), key], source: source, remeasured: remeasured, width: width, content: content, close: close))
    }

    /// 转屏、分屏。底下的先排到新位置再量
    fileprivate func resized() async {
        guard let token = shown?.token, shown?.remeasured != nil else { return }
        await NextFrame.drawn()
        if shown?.token == token, let source = shown?.remeasured?() { shown?.source = source }
    }

    func hide(_ token: UUID) {
        if shown?.token == token { shown = nil }
    }
}

extension View {
    func panelHost() -> some View { modifier(PanelHostModifier()) }
}

private struct PanelHostModifier: ViewModifier {
    @State private var host = PanelHost()
    @State private var modals = ModalHost()

    func body(content: Content) -> some View {
        content
            .overlay { ModalScrim(host: modals) }
            // 气泡从开着的面板里点出来、常伸到面板外面：盖在「点外面就收」的上面，伸出去的那截也是它自己的。
            // 没有气泡时也藏：空着的一层报「不藏」，旁白会把它当成铺满整页的一个元素，底下的全聚焦不到
            .overlay { BubbleLayer(shown: host.shown).readerHidden(host.shown == nil) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in Task { await host.resized() } }
            .environment(modals)
            .environment(host)
            .debugExposesModals(modals)
    }
}

private struct BubbleSlot<Panel: View>: ViewModifier {
    let key: AnyHashable?
    let source: BubbleSource
    let width: BubblePlacement.Width
    let close: ClosePanel
    @ViewBuilder let panel: () -> Panel
    @Environment(PanelHost.self) private var host: PanelHost?
    @State private var token = UUID()
    @State private var shown = PanelContent()

    func body(content: Content) -> some View {
        content
            .feeds(shown, while: key != nil && host != nil, view)
            .onChange(of: Mode(key: key, source: source, width: width), initial: true) { _, mode in
                guard let host else { return }
                guard let key = mode.key else { return host.hide(token) }
                shown.view = view()
                let pressed = if case .press = mode.source { true } else { false }
                host.present(token: token, key: key, source: mode.source, remeasured: pressed ? { .unanchored } : nil, width: mode.width, close: close, content: shown)
            }
            .onDisappear { host?.hide(token) }
    }

    private func view() -> AnyView { AnyView(panel().environment(\.closePanel, close.of(token))) }

    private struct Mode: Equatable {
        let key: AnyHashable?
        let source: BubbleSource
        let width: BubblePlacement.Width
    }
}

private struct BubbleLayer: View {
    let shown: PanelHost.Shown?
    /// 旁白的焦点。气泡长成时自己要过来：正在打字时弹出模态的一层，系统把它送给输入框，不进气泡。
    /// 长成之前读屏树里还没有气泡里的东西，要了也落空（iOS 27 模拟器旁白实测）
    @AccessibilityFocusState private var reading: Bool

    var body: some View {
        GeometryReader { proxy in
            let placement = BubblePlacement(source: shown?.source ?? .unanchored, container: proxy.frame(in: .global), insets: Self.insets, width: shown?.width ?? .fitting)
            BubbleStage {
                if let shown {
                    BubbleFrame(placement: placement) {
                        PanelBody(content: shown.content).dynamicTypeSize(...Self.largestType)
                    } area: {
                        TouchWatch { _, inside in if !inside { shown.close() } }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityFocused($reading)
                    .accessibilityAction(.escape) { shown.close() }
                    .id(shown.identity)
                    .transition(placement.transition)
                }
            }
        }
        .modifier(KeyboardHold())
        .allowsHitTesting(shown != nil)
        .transaction(value: shown?.identity) { transaction in
            if shown != nil { transaction.addAnimationCompletion { reading = true } }
        }
        .animation(Motion.nudge ?? Motion.fade, value: shown?.identity)
    }

    private static let largestType = DynamicTypeSize.accessibility1

    private static var insets: EdgeInsets { EdgeInsets(top: Spacing.item, leading: BubblePlacement.margin, bottom: Spacing.item, trailing: BubblePlacement.margin) }
}
#endif

