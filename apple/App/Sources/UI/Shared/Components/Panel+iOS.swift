#if os(iOS)
import SwiftUI
import UIKit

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

    func watchesTouches(_ pressed: @escaping (CGPoint) -> Void) -> some View {
        background { TouchWatch { point, _ in pressed(point) } }
    }
}

/// 挂在页里、控件上的气泡画不出控件那么大的框（输入框还把它裁掉），所以不各画各的。一次只开一个：手指落在开着的那个外面就先关它，再点出下一个。
@Observable
final class PanelHost {
    struct Shown {
        let token: UUID
        let identity: AnyHashable
        let source: BubbleSource
        let width: BubblePlacement.Width
        let content: PanelContent
        let close: ClosePanel
    }

    private(set) var shown: Shown?
    @ObservationIgnored fileprivate var typeSize = DynamicTypeSize.large

    static let largestType = DynamicTypeSize.accessibility1

    func show(_ entry: Shown) { shown = entry }

    func present(token: UUID, key: AnyHashable, source: BubbleSource, width: BubblePlacement.Width, close: ClosePanel, content: PanelContent) {
        show(Shown(token: token, identity: [AnyHashable(token), key], source: source, width: width, content: content, close: close))
    }

    func view(_ content: some View, token: UUID, close: ClosePanel, environment: EnvironmentValues) -> AnyView {
        AnyView(
            content.environment(\.closePanel, close.of(token))
                .environment(\.dynamicTypeSize, min(typeSize, Self.largestType))
                .environment(\.self, environment))
    }

    func hide(_ token: UUID) {
        if shown?.token == token { shown = nil }
    }

}

extension View {
    func panelHost() -> some View { modifier(PanelHostModifier()) }

    func bubble(_ shown: Binding<BubbleSwitch>, width: BubblePlacement.Width = .fitting, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(ControlBubble(isPresented: shown.open, width: width, panel: content))
    }
}

private struct PanelHostModifier: ViewModifier {
    @State private var host = PanelHost()
    @State private var modals = ModalHost()
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        let covered = modals.modal != nil
        content
            .onChange(of: typeSize, initial: true) { host.typeSize = typeSize }
            // 没有气泡时也藏：空着的一层报「不藏」，旁白会把它当成铺满整页的一个元素，底下的全聚焦不到
            .overlay { BubbleLayer(shown: host.shown).readerHidden(covered || host.shown == nil) }
            .modifier(ModalLayers(host: modals))
            .environment(host)
    }
}

private struct BubbleSlot<Panel: View>: ViewModifier {
    let key: AnyHashable?
    let source: BubbleSource
    let width: BubblePlacement.Width
    let close: ClosePanel
    @ViewBuilder let panel: () -> Panel
    @Environment(PanelHost.self) private var host: PanelHost?
    @Environment(\.self) private var environment
    @State private var token = UUID()
    @State private var shown = PanelContent()

    func body(content: Content) -> some View {
        content
            .feeds(shown, while: key != nil && host != nil, view)
            .onChange(of: Mode(key: key, source: source, width: width), initial: true) { _, mode in
                guard let host else { return }
                guard let key = mode.key else { return host.hide(token) }
                shown.view = view()
                host.present(token: token, key: key, source: mode.source, width: mode.width, close: close, content: shown)
            }
            .onDisappear { host?.hide(token) }
    }

    private func view() -> AnyView { host?.view(panel(), token: token, close: close, environment: environment) ?? AnyView(EmptyView()) }

    private struct Mode: Equatable {
        let key: AnyHashable?
        let source: BubbleSource
        let width: BubblePlacement.Width
    }
}

/// 量的框记在不触发重算的盒子里：控件随滚动、键盘挪动不重算这一层。
/// 系统导航栏里的项用不了它（栏里的项建好之后系统不再跑它上面的 `onChange`）：栏里的问号由钮自己量框交出气泡（`BarHelpButton`）。
private struct ControlBubble<Panel: View>: ViewModifier {
    @Binding var isPresented: Bool
    let width: BubblePlacement.Width
    @ViewBuilder let panel: () -> Panel
    @State private var measured = Measured()
    @Environment(\.bubbleInset) private var inset

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { measured.frame = $0 }
            .panel(isPresented: $isPresented, style: .bubble(isPresented ? measured.frame.map { .control($0, inset: inset) } ?? .unanchored : .unanchored, width: width), content: panel)
    }

    private final class Measured {
        var frame: CGRect?
    }
}

private struct BubbleLayer: View {
    let shown: PanelHost.Shown?
    @State private var drag: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var leaving: Animation?
    /// 旁白的焦点。气泡长成时自己要过来：正在打字时弹出模态的一层，系统把它送给输入框，不进气泡。
    /// 长成之前读屏树里还没有气泡里的东西，要了也落空（iOS 27 模拟器旁白实测）
    @AccessibilityFocusState private var reading: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.palette) private var palette

    var body: some View {
        let source = shown?.source ?? .unanchored
        GeometryReader { proxy in
            let container = proxy.frame(in: .global)
            let placement = BubblePlacement(source: source, container: container, insets: Self.insets, width: shown?.width ?? .fitting)
            BubbleStage {
                if let shown {
                    BubbleFrame(placement: placement) {
                        PanelBody(content: shown.content)
                    } area: {
                        // 量在底下这块上、不量在气泡外面：外面套一层量尺寸的，`BubbleStage` 就读不到气泡的摆法，气泡铺满整个窗口
                        TouchWatch { point, area in
                            guard !area.bounds.contains(area.convert(point, from: nil)) else { return }
                            if shown.source.origin?.retreat() == true { leaving = Motion.fading(Motion.travel, reduceMotion: reduceMotion) }
                            shown.close()
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityFocused($reading)
                    .accessibilityAction(.escape) { shown.close() }
                    .offset(y: drag)
                    .environment(\.bubbleDrag, source.sheet ? BubbleDrag(bubble: shown.identity, changed: dragged, ended: released) : nil)
                    .id(shown.identity)
                    .transition(
                        placement.sheet
                            ? Motion.spatial(
                                source.origin.map {
                                    AnyTransition(SheetGrow(
                                        origin: $0, left: container.minX + placement.minX, radius: placement.radius, reach: Elevation.panel.reach,
                                        standIn: Growth.standIn(palette, reduceTransparency: reduceTransparency)))
                                } ?? .move(edge: .bottom),
                                reduceMotion: reduceMotion)
                            : placement.transition(reduceMotion: reduceMotion))
                }
            }
        }
        .modifier(KeyboardHold())
        .ignoresSafeArea(.container, edges: source.sheet ? .bottom : [])
        .allowsHitTesting(shown != nil)
        .transaction(value: shown?.identity) { transaction in
            if shown != nil { transaction.addAnimationCompletion { reading = true } }
        }
        .animation(leaving ?? Motion.fading(source.origin == nil ? Motion.nudge : Motion.travel, reduceMotion: reduceMotion), value: shown?.identity)
        .onChange(of: shown == nil) {
            leaving = nil
            if shown != nil { drag = 0 }
        }
    }

    private func dragged(_ translation: CGFloat) {
        drag = translation > 0 ? translation : -pow(-translation, 0.6)
    }

    /// 松手时的速度接进弹簧（`Motion.nudge(velocity:)` 要的是每秒走完全程的几成）：收起走的是纸自己那么高的一段（`.move(edge: .bottom)` 或 `SheetGrow` 往下收），弹回走的是拖出的那段。
    private func released(_ translation: CGFloat, predicted: CGFloat, velocity: CGFloat) {
        if max(translation, predicted) > Self.dismissDrag {
            if !reduceMotion, height > 0 { leaving = Motion.nudge(velocity: velocity / height) }
            shown?.close()
            return
        }
        guard drag != 0 else { return }
        withAnimation(Motion.spatial(Motion.nudge(velocity: velocity / -drag), reduceMotion: reduceMotion)) { drag = 0 }
    }

    private static var dismissDrag: CGFloat { 140 }

    private static var insets: EdgeInsets { EdgeInsets(top: Spacing.item, leading: BubblePlacement.margin, bottom: Spacing.item, trailing: BubblePlacement.margin) }
}

/// 纸从被点的那一行长出（`SheetOrigin`）：起点把纸往上挪到它离顶一个圆角处对着那一行、只露出那一行那么大一块，长开时挪回原位、露出的那块长成整张纸，
/// 字一路按纸的大小排好、只平移不缩放（`Motion.surface`）；收回那一行反着走一遍；那一行已不在屏上、或下拉收起时整张往下收。
/// 字与玻璃同 `Growth` 的口径：外形先是纸色的实底，长过 `textFrom` 才淡出纸上的内容。纸上的标题按终位排、比那一行低一截，
/// 跟着外形一起淡入、底下又不垫实底的话，开合的头几帧它半透着压在下一行的字上，同一个标题叠两份（录屏可见）。
/// 不是从一行点开的纸照旧整张从底边升起（`.move(edge: .bottom)`）：这里逐帧重算，收一次的指令数多三成多，没有那一行时不必付。
/// 露出的那块在不动时也留着一圈影子那么宽，不裁掉纸的影子。
nonisolated private struct SheetGrow: Transition {
    let origin: SheetOrigin
    let left: CGFloat
    let radius: CGFloat
    let reach: CGFloat
    let standIn: Color

    nonisolated func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(SheetGrowth(
            origin: origin, leaving: phase == .didDisappear, open: phase.isIdentity ? 1 : 0, left: left, radius: radius, reach: reach, standIn: standIn))
    }
}

/// 按长开了几成逐帧重算，不让 SwiftUI 只插起点与终点两个位移：纸开出来那一帧还没读到任务（只有底下一截），下一帧才长到原高、顶边上移一大截，
/// 插两个端点的话起点还是按矮的那张算的，纸整张飘到那一行上面去；收回时那一行的位置也是每帧现读（`SheetOrigin.retreat`）。
nonisolated private struct SheetGrowth: ViewModifier, Animatable {
    let origin: SheetOrigin
    let leaving: Bool
    var open: CGFloat
    let left: CGFloat
    let radius: CGFloat
    let reach: CGFloat
    let standIn: Color

    nonisolated var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }

    nonisolated func body(content: Content) -> some View {
        let row = leaving ? origin.to : origin.from
        let outline = SheetOutline(row: row.map { CGRect(x: $0.minX - left, y: radius, width: $0.width, height: $0.height) }, open: open, radius: radius, reach: reach)
        // 没有那一行（整张往下收）时外形就是整张纸，不垫实底、不淡
        let growth = Growth(progress: row == nil ? 1 : open, source: nil)
        // 实底垫在内容底下，字露出时已不透：半透的字压在纸上，不压在底下那页的行上。字露出之前实底也半透，贴着那一行时不把它盖成一块白；
        // 玻璃是透的，实底在最后同长出玻璃那么一段里淡掉，不在长成那一帧从纸色跳成透出底下的玻璃（`BubbleGrow` 说的那一跳）
        let paper = min(growth.clamped / Growth.textFrom, (1 - growth.clamped) / Growth.glassFrom, 1)
        return content
            .opacity(growth.textOpacity)
            .background { outline.fill(standIn).opacity(paper) }
            .mask { outline }
            .visualEffect { [row, open, radius] effect, proxy in
                let own = proxy.frame(in: .global)
                return effect.offset(y: (1 - open) * (row.map { $0.minY - radius - own.minY } ?? own.height))
            }
    }
}

nonisolated private struct SheetOutline: Shape {
    let row: CGRect?
    let open: CGFloat
    let radius: CGFloat
    let reach: CGFloat

    func path(in rect: CGRect) -> Path {
        let full = rect.insetBy(dx: -reach, dy: -reach)
        guard let row else { return Path(full) }
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * open }
        let frame = CGRect(x: mix(row.minX, full.minX), y: mix(row.minY, full.minY), width: mix(row.width, full.width), height: mix(row.height, full.height))
        return Path(roundedRect: frame, cornerRadius: mix(Radius.card, radius + reach), style: .continuous)
    }
}

struct SheetGrabber: View {
    @Environment(\.bubbleDrag) private var drag
    @Environment(\.palette) private var palette

    var body: some View {
        Capsule().fill(palette.track).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity).frame(height: 18, alignment: .bottom)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { drag?.changed($0.translation.height) }
                    .onEnded { drag?.ended($0.translation.height, $0.predictedEndTranslation.height, $0.velocity.height) })
            .readerHidden(true)
    }
}

private struct TouchWatch: UIViewRepresentable {
    let down: (CGPoint, UIView) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.down = down }

    final class Probe: UIView {
        var down: (CGPoint, UIView) -> Void = { _, _ in }
        private lazy var watch = Watch(probe: self)

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            watch.view?.removeGestureRecognizer(watch)
            window?.addGestureRecognizer(watch)
        }
    }

    final class Watch: UIGestureRecognizer, UIGestureRecognizerDelegate {
        private weak var probe: Probe?

        init(probe: Probe) {
            self.probe = probe
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let probe, let touch = touches.first { probe.down(touch.location(in: nil), probe) }
            state = .failed
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif

