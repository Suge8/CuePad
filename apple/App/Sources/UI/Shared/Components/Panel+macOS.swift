#if os(macOS)
import AppKit
import SwiftUI

extension View {
    func presentPanel<Item: Identifiable>(
        item: Binding<Item?>, style: PanelStyle, close: ClosePanel, @ViewBuilder content: @escaping (Item) -> some View
    ) -> some View {
        let shown = item.wrappedValue
        return modifier(WindowPanel(key: shown.map { AnyHashable($0.id) }, retained: false, style: style, close: close) { if let shown { content(shown) } })
    }

    func keptPanel(isPresented: Binding<Bool>, mounted: Bool, from: CGRect?, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(WindowPanel(
            key: isPresented.wrappedValue ? AnyHashable(true) : nil, retained: mounted, style: .bare(from: from),
            close: ClosePanel { isPresented.wrappedValue = false }, panel: content))
    }

    func bubble(_ shown: Binding<BubbleSwitch>, width: BubblePlacement.Width = .fitting, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(ControlBubble(isPresented: shown.open, width: width, panel: content))
    }
}

extension View {
    func grownInPlace(isPresented: Binding<Bool>, close: @escaping @MainActor () -> Void) -> some View {
        modifier(InPlacePanel(isPresented: isPresented, close: close))
    }
}

private struct InPlacePanel: ViewModifier {
    @Binding var isPresented: Bool
    let close: @MainActor () -> Void
    @Environment(PanelHost.self) private var host
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .background { AreaMark { [host, token] in host.areas[token] = Weak(value: $0) } }
            .onChange(of: isPresented, initial: true) { _, open in
                host.show(token, style: .bubble(.unanchored), content: PanelContent(), close: ClosePanel(run: close), open: open, inPlace: true)
            }
            .onDisappear { host.hide(token) }
    }
}

extension View {
    func panelHost() -> some View { modifier(PanelHostModifier()) }
}

@Observable
final class PanelHost {
    struct Shown: Identifiable {
        let id: UUID
        let style: PanelStyle
        let content: PanelContent
        let close: ClosePanel
        var open = true
        var inPlace = false
        var modal: Bool { style.modal }
    }

    private(set) var shown: [Shown] = []
    @ObservationIgnored fileprivate weak var window: NSWindow?
    /// 模态浮层弹出前的焦点，收起后交还（同系统 sheet）；弹出时先让窗口交出焦点，打字不会落进下面的编辑器。
    @ObservationIgnored private var responders: [UUID: Weak<NSResponder>] = [:]
    @ObservationIgnored fileprivate var areas: [UUID: Weak<NSView>] = [:]
    @ObservationIgnored private var monitor: Any?

    func show(_ id: UUID, style: PanelStyle, content: PanelContent, close: ClosePanel, open: Bool = true, inPlace: Bool = false) {
        var entry = Shown(id: id, style: style, content: content, close: close)
        entry.open = open
        entry.inPlace = inPlace
        if let index = shown.firstIndex(where: { $0.id == id }) {
            if shown[index].open == open { shown[index] = entry } else if open { opened(entry) } else { closed(entry) }
            return
        }
        if open { opened(entry) } else { shown.append(entry) }
    }

    private func opened(_ entry: Shown) {
        let id = entry.id
        // 气泡不动焦点（同系统 popover）：输入栏聚焦时交出焦点，它要收起再重排，开一次多约 800M 指令、点击回合多十几毫秒（实测）
        if entry.modal, let window {
            responders[id] = Weak(value: window.firstResponder)
            window.makeFirstResponder(nil)
        }
        withAnimation(entry.style.arrival) {
            if let index = shown.firstIndex(where: { $0.id == id }) { shown[index] = entry } else { shown.append(entry) }
        }
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
            }
        }
    }

    /// 长开的浮层（`.bare`）先原路收回、收完才撤走：当场撤走，收回的那段没地方画。收回途中又打开就接着长回去，不撤。
    func hide(_ id: UUID) {
        guard let index = shown.firstIndex(where: { $0.id == id }) else { return }
        let style = shown[index].style
        if case .bare = style {
            withAnimation(style.departure) { shown[index].open = false } completion: { [weak self] in
                self?.shown.removeAll { $0.id == id && !$0.open }
            }
        } else {
            withAnimation(style.departure) { _ = shown.remove(at: index) }
        }
        areas[id] = nil
        released(id)
    }

    /// 收起只改开合，样式留着开时那份：长开的浮层原路收回到打开它的地方，不朝关它的那一下（点在外面）收
    private func closed(_ entry: Shown) {
        guard let index = shown.firstIndex(where: { $0.id == entry.id }) else { return }
        withAnimation(shown[index].style.departure) { shown[index].open = false }
        released(entry.id)
    }

    private func released(_ id: UUID) {
        // 弹出前焦点在输入框里才交还；不在输入框时（点了按钮弹出的）让窗口自己当第一响应者，同弹出前——交还给 SwiftUI 的宿主视图
        // 会让它挑页面上第一个输入框接焦点，按空格就打进了那个输入框
        if let responder = responders.removeValue(forKey: id)?.value, let window { window.makeFirstResponder(responder is NSText ? responder : nil) }
        if !shown.contains(where: \.open), let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// 这个事件由浮层接下（不再交给窗口）则为真。关法只有一套：Esc 或在最上面那一层外面按下鼠标（左右键、本窗口任意处，含工具栏），关它。
    /// 这一下交不交给下面同系统：模态的接下（sheet 外点不穿透）；气泡照常落到下面（点另一条任务就是换成它的气泡）。
    /// 模态的开着时：带 ⌘ 的组合键不交给窗口（下面那层的快捷键都在窗口里），先走主菜单——拷贝、粘贴、全选这些编辑命令由主菜单发给浮层里的
    /// 输入框；主菜单不接的再只问焦点所在的视图（浮层里编辑器的 ⌘↩），不问整个窗口。
    /// 不用停用（`disabled`）下面那层来做模态：停用整窗开、关各多 20～25ms。
    private func takes(_ event: NSEvent) -> Bool {
        guard let top = shown.last(where: \.open), let window, event.window === window else { return false }
        if event.type == .keyDown {
            if event.keyCode == Self.escape {
                top.close()
                return true
            }
            guard shown.contains(where: { $0.modal && $0.open }), event.modifierFlags.contains(.command) else { return false }
            if NSApp.mainMenu?.performKeyEquivalent(with: event) != true { _ = (window.firstResponder as? NSView)?.performKeyEquivalent(with: event) }
            return true
        }
        if areas[top.id]?.contains(event) == true { return false }
        top.close()
        return top.modal
    }

    private static let escape: UInt16 = 53

    func covers(_ layer: UUID?) -> Bool {
        let floor = layer.flatMap { id in shown.firstIndex { $0.id == id } } ?? -1
        return shown.indices.contains { $0 > floor && shown[$0].modal && shown[$0].open }
    }
}

extension View {
    /// 盖上时交出 SwiftUI 的焦点：浮层弹出时窗口交出了第一响应者，焦点状态却还是真，SwiftUI 会照它把焦点要回下面的输入框
    /// （会话页的回复框盖在全屏页下面还接着 ⌘F 与打字，实测）。浮层收起时焦点由 `PanelHost.released` 交还。
    /// 盖着时要焦点的地方（出现时的自动聚焦、焦点请求）先看 `panelCovered`，不设。
    func yieldsFocusWhenCovered(_ focus: FocusState<Bool>.Binding) -> some View {
        modifier(YieldsFocusWhenCovered(focus: focus))
    }
}

private struct YieldsFocusWhenCovered: ViewModifier {
    let focus: FocusState<Bool>.Binding
    @Environment(\.panelCovered) private var covered

    func body(content: Content) -> some View {
        content.onChange(of: covered) { if covered { focus.wrappedValue = false } }
    }
}

private extension PanelStyle {
    var arrival: Animation {
        switch self {
        case .fullScreen: Motion.fade
        case .sheet, .bare, .bubble: Motion.nudge
        }
    }

    var departure: Animation {
        switch self {
        case .fullScreen, .sheet: Motion.fade
        case .bare, .bubble: Motion.nudge
        }
    }
}

private struct Weak<Object: AnyObject> {
    weak var value: Object?
}

extension Weak<NSView> {
    func contains(_ event: NSEvent) -> Bool {
        guard let value else { return false }
        return value.bounds.contains(value.convert(event.locationInWindow, from: nil))
    }
}

private struct AreaMark: NSViewRepresentable {
    let mark: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = Inert()
        mark(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class Inert: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct WindowPanel<Panel: View>: ViewModifier {
    let key: AnyHashable?
    let retained: Bool
    let style: PanelStyle
    let close: ClosePanel
    @ViewBuilder let panel: () -> Panel
    @Environment(PanelHost.self) private var host
    @State private var token = UUID()
    @State private var shown = PanelContent()

    func body(content: Content) -> some View {
        content
            .feeds(shown, while: key != nil || retained, view)
            .onChange(of: Mode(key: key, retained: retained, style: style), initial: true) { _, mode in
                if mode.key != nil || mode.retained {
                    shown.view = view()
                    host.show(token, style: style, content: shown, close: close, open: mode.key != nil)
                } else {
                    host.hide(token)
                }
            }
            .onDisappear { host.hide(token) }
    }
}

private extension WindowPanel {
    func view() -> AnyView { AnyView(panel().environment(\.closePanel, close.of(token))) }
}

private struct Mode: Equatable {
    let key: AnyHashable?
    let retained: Bool
    let style: PanelStyle
}

private struct ControlBubble<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let width: BubblePlacement.Width
    @ViewBuilder let panel: () -> Panel
    @State private var frame: CGRect?
    @Environment(\.bubbleInset) private var inset

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .panel(isPresented: $isPresented, style: .bubble(frame.map { .control($0, inset: inset) } ?? .unanchored, width: width), content: panel)
    }
}

private struct PanelHostModifier: ViewModifier {
    @State private var host = PanelHost()

    func body(content: Content) -> some View {
        content
            .environment(\.panelCovered, host.covers(nil))
            .environment(\.escapeTaken, host.shown.contains(where: \.open))
            .overlay { PanelLayer() }
            .background { WindowReader(host: host) }
            .environment(host)
    }
}

private struct WindowReader: NSViewRepresentable {
    let host: PanelHost

    func makeNSView(context: Context) -> Probe { Probe(host: host) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        private let host: PanelHost

        init(host: PanelHost) {
            self.host = host
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            host.window = window
        }
    }
}

/// 不带底的浮层（搜索、新建输入框）摆在上方约五分之一处、横向居中；底是内容自己的玻璃，开合时它从触发处长开、原路收回（`Growth`）。
/// 进度是自己的状态，不靠插入撤走的转场：转场的插值只到转场挂的那一层，经环境交给里面那块玻璃的进度只有起止两帧（实测）。
private struct BareStage<Content: View>: View {
    let from: CGRect?
    @ViewBuilder let content: Content
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pageActive) private var active
    @State private var grown = false

    var body: some View {
        GeometryReader { proxy in
            content
                .frame(maxWidth: .infinity)
                .padding(.top, proxy.size.height * WideMetrics.inputTop)
                .padding(workspace.wideSizes?.mainInsets ?? EdgeInsets())
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
        .modifier(Growing(progress: grown || reduceMotion ? 1 : 0, source: from))
        // 插入时先按没长开画一帧再长；留着不撤的（搜索）与收完才撤走的（`PanelHost.hide`）开合都走这一段
        .onChange(of: active, initial: true) {
            withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { grown = active }
        }
    }
}

private struct PanelLayer: View {
    @Environment(PanelHost.self) private var host
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let margin = Spacing.page

    var body: some View {
        ZStack {
            ForEach(host.shown) { shown in
                if shown.modal { modal(shown) }
            }
            bubbles
        }
    }

    /// 幕与浮窗各自进出（并排放进 `ForEach`，不套一层）：留着不撤的那一份（搜索）开合只改 `open`，不留的整份插入、撤走，两种走同一段。
    @ViewBuilder private func modal(_ shown: PanelHost.Shown) -> some View {
        let risen = shown.open || shown.style != .sheet || reduceMotion
        let bare: CGRect?? = if case .bare(let from) = shown.style { .some(from) } else { nil }
        if shown.open {
            palette.backdrop.ignoresSafeArea().accessibilityHidden(true).transition(.opacity)
        }
        Group {
            if let bare {
                BareStage(from: bare) { PanelBody(content: shown.content).background { area(shown.id) } }
            } else {
                PanelBody(content: shown.content)
                    .background { area(shown.id) }
                    .clipShape(.rect(cornerRadius: Radius.field))
                    .rowContainer(.rect(cornerRadius: Radius.field))
                    .glass(in: .rect(cornerRadius: Radius.field))
            }
        }
            .accessibilityAddTraits(.isModal)
            .padding(Self.margin)
            .opacity(shown.open || bare != nil && !reduceMotion ? 1 : 0)
            .offset(y: risen ? 0 : Motion.Surface.shift)
            .allowsHitTesting(shown.open)
            .disabled(!shown.open)
            .accessibilityHidden(!shown.open)
            .environment(\.pageActive, shown.open)
            .environment(\.pagePrefetch, !shown.open)
            .environment(\.panelCovered, host.covers(shown.id))
            .transition(transition(shown.style))
    }

    private func transition(_ style: PanelStyle) -> AnyTransition {
        switch style {
        case .sheet: Motion.surface(from: .bottom, reduceMotion: reduceMotion)
        case .bare: Motion.spatial(.identity, reduceMotion: reduceMotion)
        case .fullScreen, .bubble: .opacity
        }
    }

    private var bubbles: some View {
        GeometryReader { proxy in
            BubbleStage {
                ForEach(host.shown) { shown in
                    if !shown.inPlace, case .bubble(let source, let width) = shown.style {
                        let placement = BubblePlacement(source: source, container: proxy.frame(in: .global), insets: Self.bubbleInsets, width: width)
                        BubbleFrame(placement: placement) { PanelBody(content: shown.content).environment(\.panelCovered, host.covers(shown.id)) } area: { area(shown.id) }
                            .transition(placement.transition(reduceMotion: reduceMotion))
                    }
                }
            }
        }
        .ignoresSafeArea()
    }

    private static let bubbleInsets = EdgeInsets(
        top: Chrome.band, leading: BubblePlacement.margin, bottom: BubblePlacement.margin, trailing: BubblePlacement.margin)

    private func area(_ id: UUID) -> some View {
        AreaMark { [host] in host.areas[id] = Weak(value: $0) }
    }
}
#endif
