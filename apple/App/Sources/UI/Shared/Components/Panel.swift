import SwiftUI

struct ClosePanel: Equatable {
    nonisolated(unsafe) let id: AnyHashable?
    let run: @MainActor () -> Void

    init(id: AnyHashable? = nil, run: @escaping @MainActor () -> Void) {
        self.id = id
        self.run = run
    }

    func callAsFunction() { run() }
    func of(_ id: AnyHashable) -> ClosePanel { ClosePanel(id: id, run: run) }
    nonisolated static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension EnvironmentValues {
    @Entry var closePanel = ClosePanel {}
    /// 这一处在哪一层浮层里（窗口本身是 nil）；一层的 ID 开合不变，盖没盖着由 `PanelCovered` 向浮层宿主问。
    @Entry var panelLayer: UUID?
}

/// 这一处被上面一层模态浮层盖着（Mac 的窗口内浮层；iOS 的浮层是系统的 sheet 与 `ModalHost`，盖不到页里的输入框，总为假）。
/// 开合在窗口根上，按值写进环境的话整窗的按钮、文字都跟着重算：⌘K 面板开、关的点击回合里大半是这个（主线程指令 181 → 113、116 → 53）。
/// 所以经 Observation 向宿主问，只叫醒在视图体里读它的。
@propertyWrapper struct PanelCovered: DynamicProperty {
    #if os(macOS)
    @Environment(PanelHost.self) private var host: PanelHost?
    @Environment(\.panelLayer) private var layer

    var wrappedValue: Bool { host?.covers(layer) == true }
    #else
    var wrappedValue: Bool { false }
    #endif
}

/// 窗口里有浮出开着、Esc 归它（Mac 是 `PanelHost` 的按键监听，手机与 iPad 是 `ModalScrim`）。同 `PanelCovered`，经 Observation 问宿主、不走环境。
@propertyWrapper struct EscapeTaken: DynamicProperty {
    #if os(macOS)
    @Environment(PanelHost.self) private var host: PanelHost?

    var wrappedValue: Bool { host?.shown.contains(where: \.open) == true }
    #else
    @Environment(ModalHost.self) private var host: ModalHost?

    var wrappedValue: Bool { host?.modal != nil }
    #endif
}

/// 会盖住整页的几种，各开着没有：浮出、浮着的输入、搜索、点开盖上来的那一页、抽屉、手机的侧栏。哪一样变了，底下就可能刚露出来，不管那一层是点掉的、按 Esc 收的还是自己没了。
/// 不并成一个"盖没盖着"：宽窄互换时抽屉的开关留在那儿，并起来就一直是真，别的一层撤走时看不出来。
/// 系统的菜单与 sheet 不在内，它们没有一处"开着"可问（`PressPoint.repeated`）。换页、回到前台看 `PageActive`。
@propertyWrapper struct PageCovers: DynamicProperty {
    @Environment(Workspace.self) private var workspace
    @Environment(PanelHost.self) private var panels: PanelHost?
    #if os(iOS)
    @Environment(ModalHost.self) private var modals: ModalHost?
    #endif

    var wrappedValue: [Bool] {
        #if os(macOS)
        let floating = [panels?.shown.contains(where: \.open) == true]
        #else
        let floating = [panels?.shown != nil, modals?.modal != nil, workspace.newSession != nil, workspace.newTask != nil, workspace.outbox != nil]
        #endif
        return floating + [workspace.searching, workspace.overlay != nil, workspace.railDrawer, workspace.cueDrawer, workspace.sidebarOpen]
    }
}

enum PanelStyle: Equatable {
    case sheet
    case bare(from: CGRect?)
    case fullScreen
    case bubble(BubbleSource, width: BubblePlacement.Width = .fitting)

    var modal: Bool {
        switch self {
        case .sheet, .bare, .fullScreen: true
        case .bubble: false
        }
    }
}

extension View {
    /// 调用处只给状态与内容，平台只换呈现。AppKit 的窗口 sheet 开、关都把主线程关在约 300ms 的嵌套动画循环里，关的那一段整窗不出帧，所以 Mac 上窗口内的浮层都只走这里。内容用环境里的 `closePanel` 关自己。
    func panel(isPresented: Binding<Bool>, style: PanelStyle = .sheet, @ViewBuilder content: @escaping () -> some View) -> some View {
        panel(item: Binding { isPresented.wrappedValue ? Shown() : nil } set: { isPresented.wrappedValue = $0 != nil }, style: style) { _ in content() }
    }

    func panel<Item: Identifiable>(
        item: Binding<Item?>, style: PanelStyle = .sheet, @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        presentPanel(item: item, style: style, close: ClosePanel { item.wrappedValue = nil }, content: content)
    }
}

private struct Shown: Identifiable { let id = true }

extension View {
    /// 从这个控件长出的气泡，开着时一直跟着它。
    /// 系统导航栏里的项用不了它（栏里的项建好之后系统不再跑它上面的 `onChange`）：栏里的问号由钮自己量框交出气泡（`BarHelpButton`）。
    func bubble(_ shown: Binding<BubbleSwitch>, width: BubblePlacement.Width = .fitting, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(ControlBubble(isPresented: shown.open, width: width, panel: content))
    }
}

private struct ControlBubble<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let width: BubblePlacement.Width
    @ViewBuilder let panel: () -> Panel
    @State private var spot = ControlSpot()
    @Environment(\.bubbleInset) private var inset

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spot.frame = $0 }
            .panel(isPresented: $isPresented, style: .bubble(source, width: width), content: panel)
    }

    private var source: BubbleSource { (isPresented ? spot.frame : nil).map { .control($0, inset: inset) } ?? .unanchored }
}

/// 开着时才读它：关着的控件随滚动、键盘挪动，不重算那一层。
@Observable
private final class ControlSpot {
    var frame: CGRect?
}

/// 浮层画在窗口那一层，不在源视图下面：会话、Cue 那一栏各在自己的托管视图里，偏好值传不到窗口那一层。
/// 开着时源视图挂 `feeds`，每次重算经平台视图的更新把新内容写进盒子，开着的浮层随源的状态变（不用再把源的值抄进自己的盒子）；
/// 收起后盒子留着最后一份，退场动画画的就是它。
@Observable
final class PanelContent {
    var view: AnyView

    init(_ view: AnyView = AnyView(EmptyView())) { self.view = view }
}

struct PanelBody: View {
    let content: PanelContent

    var body: some View { content.view }
}

extension View {
    func feeds(_ content: PanelContent, while on: Bool, _ view: @escaping () -> AnyView) -> some View {
        background { if on { PanelFeed(content: content, view: view()) } }
    }
}

#if os(macOS)
private struct PanelFeed: NSViewRepresentable {
    let content: PanelContent
    let view: AnyView

    func makeNSView(context: Context) -> Inert { Inert() }
    func updateNSView(_ inert: Inert, context: Context) { content.view = view }

    final class Inert: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#else
private struct PanelFeed: UIViewRepresentable {
    let content: PanelContent
    let view: AnyView

    func makeUIView(context: Context) -> UIView {
        let inert = UIView()
        inert.isUserInteractionEnabled = false
        return inert
    }

    func updateUIView(_ inert: UIView, context: Context) { content.view = view }
}
#endif

/// 调用处挂 `transition(.identity)`：收起那一下就撤，不然它跟着收起的动画淡完之前还接点按。
/// Esc 同一时刻只有一个出处、先收最上面那层：窗口里有浮出开着（抽屉里长开的名牌、抽屉里弹的气泡与浮层，`escapeTaken`）时抽屉不挂自己的 Esc，
/// 收给那一层（Mac 是 `PanelHost` 的按键监听，手机与 iPad 是 `ModalScrim`）；浮出收了才挂回来，再按一下收抽屉。两个同键的快捷键谁先响由系统定，不留给运气。
struct DrawerCatcher: View {
    let close: () -> Void
    @EscapeTaken private var escapeTaken

    var body: some View {
        Color.clear.contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in close() })
            .overlay {
                if !escapeTaken { Button("关闭", action: close).keyboardShortcut(.escape, modifiers: []).opacity(0).readerHidden(true) }
            }
            .ignoresSafeArea()
            .onChange(of: escapeTaken, initial: true) { DebugHooks.drawerEscape(hung: !escapeTaken) }
    }
}

struct DrawerSlide: ViewModifier {
    let open: Bool
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .visualEffect { [shown, room = Elevation.panel.reach] effect, proxy in
                effect.offset(x: shown ? 0 : -(proxy.size.width + room))
            }
            .allowsHitTesting(open)
            .onChange(of: open, initial: true) { _, open in
                withAnimation(Motion.nudge) { shown = open }
            }
    }
}
