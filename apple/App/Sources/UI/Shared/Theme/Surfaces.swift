import SwiftUI

extension View {
    func paper(cornerRadius: CGFloat = Radius.card, lifted: Bool = false, wash: Color? = nil) -> some View {
        modifier(PaperSurface(radius: cornerRadius, lifted: lifted, wash: wash))
    }

    func note(lifted: Bool = false) -> some View { modifier(NoteSurface(lifted: lifted)) }

    func dockedPaper() -> some View { paper(cornerRadius: Radius.field, lifted: true) }

    /// 数字滚动走这里，直接套在 `Text` 上（drawingGroup 画不了平台视图，`ThinkingWord` 带光泽层的那处因此没用）。光用
    /// `contentTransition(.numericText)` 时，系统在 CPU 上按每帧不同的缩放画这几个字，每画一次往 CoreGraphics 的字形位图缓存里添一份、
    /// 不回收（macOS 27.3 实测：三个会话流式输出时每秒约 0.5 MB）；跟一个 drawingGroup 改走 Metal 合成就不添。
    func rolling(_ transition: ContentTransition = .numericText()) -> some View { contentTransition(transition).drawingGroup() }

    func counting(_ value: Int) -> some View { rolling(.numericText(value: Double(value))).animation(Motion.nudge, value: value) }

    func rollingCount<Value: Equatable>(_ value: Value) -> some View { rolling().animation(Motion.fade, value: value) }

    func glass<S: Shape>(in shape: S, interactive: Bool = false, ink: GlassInk = .solid, shown: Bool = true) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, ink: ink, shown: shown))
    }
}

extension EnvironmentValues {
    /// 这一块没有自己的板、浮在一片静止的颜色上（手机的侧栏压在糊开的天色上，`NarrowSidebar`）：里面要垫底的几样（等你的卡、选中的行）
    /// 垫一层提亮的霜（`Palette.frost`），底下的颜色透上来；不垫纸与灰底——实色的纸贴在渐变上像贴纸，压暗的灰底在彩色上发脏。
    /// 不用真玻璃：底是静止的，玻璃折射不出东西，却每帧重新取样（模拟器 Release 上三张卡加一行，开合的主线程指令是 2.7 倍、滑动掉帧）。
    @Entry var afloat = false
}

enum Elevation: CaseIterable {
    case hover
    case lifted
    case panel

    fileprivate var radius: CGFloat {
        switch self {
        case .hover: 6
        case .lifted: 10
        case .panel: 28
        }
    }

    fileprivate var offset: CGFloat {
        switch self {
        case .hover: 2
        case .lifted: 6
        case .panel: 10
        }
    }

    /// 影子伸出底的最远处：裁剪、滑走时要让出的那一圈。
    var reach: CGFloat { radius + offset }

    fileprivate func color(_ palette: Palette) -> Color { self == .panel ? palette.panelShadow : palette.shadow }
}

private struct ElevationShadow: ViewModifier {
    let level: Elevation?
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.shadow(color: level?.color(palette) ?? .clear, radius: level?.radius ?? 0, y: level?.offset ?? 0)
    }
}

extension View {
    func elevation(_ level: Elevation?) -> some View { modifier(ElevationShadow(level: level)) }
}

enum GlassInk: Equatable {
    case clear
    case solid
    case ground
    case veil
    /// 比 `solid` 厚：标题压在滚过去的字上（iPad 的 Cue 栏、手机 Cue 页的名牌），iOS 上 solid 薄得透出底下的字形、两层字打架。
    case frosted
}

private struct PaperSurface: ViewModifier {
    let radius: CGFloat
    let lifted: Bool
    let wash: Color?
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .environment(\.rowSurface, wash ?? palette.paper)
            // 影子只挂在底那块形状上：挂在整块内容上时，里面的字、图与按钮要先离屏合成一遍再糊影子，转场与按压的每帧都重算。
            // 平放的纸只用描边：每张卡一个模糊阴影，侧栏开合时整面墙每帧都要重画这些阴影
            .background {
                Group { if let wash { shape.fill(wash) } else { shape.fill(palette.paperFill) } }
                    .elevation(lifted && !palette.dark ? .lifted : nil)
            }
            .overlay(shape.strokeBorder(palette.hair))
            // 上沿一线高光：纸边像被光擦过，与玻璃同一种光。只画上沿一条实色细线：渐变描边由 CPU 按整张卡的面积铺渐变，
            // 卡片一变宽（侧栏开合、拉窗口）整面墙每张都要重画，大库里开合侧栏的第一帧因此卡上百毫秒
            // 淡底上不画：白的一线在暖黄上像一道裂缝
            .overlay(alignment: .top) { if wash == nil { palette.sheen.frame(height: 1).padding(.horizontal, radius).padding(.top, 1) } }
    }
}

private struct NoteSurface: ViewModifier {
    let lifted: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card), fill = palette.note
        content
            .environment(\.rowSurface, fill)
            .background { shape.fill(fill).elevation(lifted && !palette.dark ? .lifted : nil) }
            .overlay(shape.strokeBorder(palette.hair))
    }
}

extension Palette {
    var paperFill: LinearGradient {
        LinearGradient(colors: [paperLit, paper], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35))
    }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let ink: GlassInk
    let shown: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.palette) private var palette
    @Environment(\.growth) private var growth
    @State private var center: CGPoint?

    func body(content: Content) -> some View {
        if let growth {
            grown(content.environment(\.growth, nil), growth)
        } else {
            surface(content, in: shape)
        }
    }

    /// 长开中的浮层（`Growth`）。起点按窗口坐标给，换成相对自己中心的。
    private func grown(_ content: some View, _ growth: Growth) -> some View {
        let from = growth.source.flatMap { source in center.map { source.offsetBy(dx: -$0.x, dy: -$0.y) } }
        let grow = GrowShape(base: shape, progress: growth.clamped, from: from)
        return Group {
            #if os(macOS)
            // Mac 的玻璃是一块平台视图：形状每帧一变它的框也跟着变，落定那一帧闪出一块旧框（录屏逐帧可见），每帧还要 AppKit 重算整窗的鼠标跟踪区。
            // 所以玻璃按终位画好不动、整块裁在长着的外形里；外形伸出终位的那部分（从远处的钮长过来时）先用同色的实底垫着，长成就撤
            surface(content.opacity(growth.textOpacity), in: shape)
                .clipShape(grow.clipping)
                .background { if growth.progress < 1 { grow.fill(Growth.standIn(palette, reduceTransparency: reduceTransparency)) } }
            #else
            surface(content.opacity(growth.textOpacity).clipShape(grow.clipping), in: grow)
            #endif
        }
        .opacity(growth.glassOpacity)
        .onGeometryChange(for: CGPoint.self) { CGPoint(x: $0.frame(in: .global).midX, y: $0.frame(in: .global).midY) } action: { center = $0 }
    }

    @ViewBuilder private func surface<T: Shape>(_ content: some View, in shape: T) -> some View {
        if reduceTransparency {
            content
                .background(shown ? palette.paper : .clear, in: shape)
                .overlay(shape.stroke(shown ? palette.hair : .clear))
        } else {
            switch ink {
            case .clear: content.glassEffect(glass, in: shape)
            case .solid: solid(content, in: shape)
            case .veil: veil(content, in: shape)
            case .frosted: frosted(content, in: shape)
            case .ground: content.background(fill(palette.desk), in: shape).glassEffect(glass, in: shape)
            }
        }
    }

    private func fill(_ color: Color) -> Color { shown ? color : .clear }

    /// iOS 只在玻璃里垫一层 `inkWell`：背后的内容照样从玻璃里透出来（通透），字仍够 4.5:1。
    /// Mac 里外各垫一层九成实的：Mac 的玻璃会在它下面那层上再压暗、提亮一档，只垫在里面整块发灰；下面那层让浮在桌面上的（Cue 条、菜单栏面板）不透出壁纸的颜色。
    @ViewBuilder private func solid<T: Shape>(_ content: some View, in shape: T) -> some View {
        #if os(iOS)
        content.background(fill(palette.inkWell), in: shape).glassEffect(glass, in: shape)
        #else
        content.background(fill(palette.solidGlass), in: shape).glassEffect(glass, in: shape).background(fill(palette.solidGlass), in: shape)
        #endif
    }

    /// iOS 26 的小块玻璃（矮于约 65 点）按背后的明暗在浅、深两种外观间翻，翻成深的时里面的字被系统换成白字，压在这层霜上读不出：
    /// 手机 Cue 页的名牌压在夜里的天上，拉开收回侧栏、开场弹过提示之后就翻（模拟器实测）。27 不翻。
    /// 所以 26 上玻璃下面再垫一层同样的霜，让它取样到的是浅色；27 不垫：多一层，底下的字透过来的那一点也没了，名牌比原来实。
    @ViewBuilder private func frosted<T: Shape>(_ content: some View, in shape: T) -> some View {
        #if os(iOS)
        let frosted = content.background(fill(palette.frostedGlass), in: shape).glassEffect(glass, in: shape)
        if #available(iOS 27, *) { frosted } else { frosted.background(fill(palette.frostedGlass), in: shape) }
        #else
        solid(content, in: shape)
        #endif
    }

    @ViewBuilder private func veil<T: Shape>(_ content: some View, in shape: T) -> some View {
        #if os(iOS)
        solid(content, in: shape)
        #else
        content.glassEffect(glass, in: shape).background { shape.fill(fill(palette.veilGlass)).elevation(shown ? .panel : nil) }
        #endif
    }

    /// 全 App 自绘玻璃都是 `.regular`：内容一直滚到顶栏、回复框后面，玻璃是唯一的遮挡，栏后面不再垫模糊或渐变带。
    /// 否决了 `.clear`（加淡色 tint 也一样）：我们玻璃后面是文字，它几乎不糊开背后的字，栏上的标题、标签与问题卡和背后的字叠在一起读不出
    /// （系统规范也只把 clear 用在照片、视频这类背景上）；系统自己的返回钮与工具栏圆钮也是 regular，两种并排会不一致。
    private var glass: Glass {
        guard shown else { return .identity }
        guard ink != .clear else { return .regular.interactive(interactive) }
        return .regular.tint(palette.glassTint).interactive(interactive)
    }
}

/// 按压反馈只有这几类（`PressStyle` 按种类、列表的行 `RowStyle`、系统的主按钮）。调用处只说按的是哪一种（`Press`），两端写法相同；
/// 每种在各平台长什么样只在 `PressFeedback` 定，行的底只在 `RowMetrics` 定。
/// Mac 照原生控件（访达、邮件、备忘录的按钮、列表与卡片都这样）：按下的那一刻变淡（卡片压暗一层），松开即复原，
/// 不缩放、不回弹、不震动——缩放与回弹是触屏的习惯，在指针下显得软、慢；触控板的震动在 macOS 只给对齐这类反馈，点按钮不震。
/// Mac 悬停：指针一进来就有回应（同 macOS 26 工具栏玻璃钮的悬停，与 Linear、Raycast、Arc），淡入淡出 `Motion.fade`、不挪位置不缩放；iPad 的指针用系统给按钮的悬停效果。
/// 指针照 HIG 与访达、邮件：按钮、行、卡片都是箭头，手形只给打开网页的链接（`pointerStyle(.link)`）——手形在 Mac 上读作"这是网页链接"。
enum Press {
    case button
    case control
    case card
    case wide
    case inline
    case mark
}

struct PressStyle: ButtonStyle {
    let kind: Press

    init(_ kind: Press = .control) { self.kind = kind }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressFeedback(pressed: configuration.isPressed, kind: kind))
    }
}

struct PressFeedback: ViewModifier {
    let pressed: Bool
    var kind = Press.control
    @Environment(\.isEnabled) private var isEnabled

    #if os(macOS)
    @Environment(\.palette) private var palette
    @State private var hovering = false
    private static let dimmed = 0.6
    private static let shade = 0.05
    static func cardHover(_ palette: Palette) -> Double { shade / 2 * (palette.dark ? 1 : -1) }

    /// 原生控件的高亮没有过渡：按下、松开都在那一帧到位，外层的动画（列表挪位、开合）也不带它；悬停的进出淡一下。
    /// 每种只挂自己要的那一个效果：亮度滤镜挂在每颗按钮上，按钮里的字都要另画一遍。
    func body(content: Content) -> some View {
        let active = pressed && isEnabled
        let lit = hovering && isEnabled
        Group {
            if kind == .card {
                content.brightness(active ? Self.shade * (palette.dark ? 1 : -1) : lit ? Self.cardHover(palette) : 0)
            } else {
                content
                    .overlay {
                        if lit, kind != .mark {
                            HoverShape().fill(palette.fill).padding(kind == .inline ? HoverShape.inlineOutset : EdgeInsets())
                                .allowsHitTesting(false).transition(.opacity)
                        }
                    }
                    .opacity(active ? Self.dimmed : 1)
            }
        }
        .environment(\.buttonHovered, lit)
        .onHover { hovering = $0 }
        .presetHover($hovering)
        .animation(Motion.fade, value: lit)
        .animation(nil, value: active)
    }
    #else
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat {
        switch kind {
        case .button: 0.9
        case .control, .mark: 0.95
        case .card: 0.97
        case .wide: 0.98
        case .inline: 1
        }
    }

    func body(content: Content) -> some View {
        let active = pressed && isEnabled
        let card = kind == .card
        content
            .scaleEffect(active && !reduceMotion ? scale : 1)
            .brightness(active && card ? -0.02 : 0)
            .opacity(active && (reduceMotion || !card) ? (kind == .inline ? Self.inlineDimmed : 0.9) : 1)
            .animation(active ? Motion.press : Motion.release, value: active)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.55), trigger: active) { _, now in now && kind != .inline }
    }

    private static let inlineDimmed = 0.5
    #endif
}

extension EnvironmentValues {
    /// 所在的按钮上指针正停着（Mac）；触屏上一直是 false
    @Entry var buttonHovered = false
}

#if os(macOS)

extension View {
    /// 调试预设（`-CuePadHover`，`DriveArgs.hoverPoints`）：这块盖住其中一点时画成指针停着的样子——后台截图里指针进不来；
    /// 给了 `hoverSeconds` 时停那么久后移开。按钮、行与卡、提示条的悬停都经它，平时什么都不挂。
    @ViewBuilder func presetHover(_ hovering: Binding<Bool>) -> some View {
        let points = DebugHooks.args.driveOpts.hoverPoints
        if !points.isEmpty {
            onGeometryChange(for: Bool.self) { frame in points.contains { frame.frame(in: .global).contains($0) } } action: { hovering.wrappedValue = $0 }
                .task {
                    guard let seconds = DebugHooks.args.driveOpts.hoverSeconds, (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                    hovering.wrappedValue = false
                }
        } else {
            self
        }
    }
}

nonisolated private struct HoverShape: Shape {
    static let inlineOutset = EdgeInsets(top: -2, leading: -6, bottom: -2, trailing: -6)

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: rect, cornerRadius: min(min(rect.width, rect.height) / 2, Radius.card), style: .continuous)
    }
}
#endif

extension View {
    func toggledOn(_ on: Bool) -> some View { modifier(ToggledOn(on: on)) }

    /// 所在的按钮整块不铺悬停底（`Press.mark`）时，标签里的这一块自己垫上同一种底（`lit`：`buttonHovered`）
    @ViewBuilder func hoverFill(_ lit: Bool) -> some View {
        #if os(macOS)
        modifier(HoverFill(lit: lit))
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct HoverFill: ViewModifier {
    let lit: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .overlay { if lit { HoverShape().fill(palette.fill).padding(HoverShape.inlineOutset).transition(.opacity) } }
            .animation(Motion.fade, value: lit)
    }
}
#endif

private struct ToggledOn: ViewModifier {
    let on: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.background(on ? palette.selection : .clear, in: .capsule).animation(Motion.fade, value: on)
    }
}
