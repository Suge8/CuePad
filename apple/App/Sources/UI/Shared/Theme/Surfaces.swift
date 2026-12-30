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
    /// drawingGroup 把自己的框按像素取整，再拿它去量里面的字：少了零点几点，正好放得下的字就被截成「…」。框里多留一点，外面再收回来。
    /// iOS 26 上不跟：长按抬起的卡里只要有 drawingGroup，菜单出来前整张卡会空几帧、像闪一下（26.5 实测，27.0 没有）；那里的字形缓存也不涨。
    @ViewBuilder func rolling(_ transition: ContentTransition = .numericText()) -> some View {
        if #available(iOS 27, *) {
            Slack { contentTransition(transition) }.drawingGroup().padding(.trailing, -Slack.room)
        } else {
            contentTransition(transition)
        }
    }

    func counting(_ value: Int) -> some View { rolling(.numericText(value: Double(value))).animation(Motion.nudge, value: value) }

    func rollingCount<Value: Equatable>(_ value: Value) -> some View { rolling().animation(Motion.fade, value: value) }

    func glass<S: Shape>(in shape: S, interactive: Bool = false, depth: GlassDepth? = nil, drawn: Bool = true) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive, depth: depth, drawn: drawn))
    }
}

private struct Slack: Layout {
    static let room: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width.map { max(0, $0 - Self.room) }, height: proposal.height))
        return CGSize(width: size.width + Self.room, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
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

extension EnvironmentValues {
    /// 自己没说厚薄的玻璃照它。整处都厚的在外面给一次：Mac 弹在幕上的（弹窗、新会话），直接浮在桌面上的（菜单栏面板、Cue 条）
    @Entry var glassDepth = GlassDepth.thin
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
            // 淡底上不画：白的一线在有色的底上像一道裂缝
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

/// 玻璃里外各垫一层的纸色。系统导航栏里的内容标着「底下是材质」，纯色按加亮叠上去，深色下比旁边亮一截：它不是写在玻璃上的字，照本色画。
private struct GlassLining<S: Shape>: View {
    let shape: S
    let depth: GlassDepth
    let drawn: Bool
    @Environment(\.palette) private var palette

    var body: some View { shape.fill(drawn ? palette.glassLining(depth, coats: 2) : .clear).environment(\.backgroundMaterial, nil) }
}

private struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let depth: GlassDepth?
    /// 这一块此刻没有自己的玻璃（提问时的回复框坐在纸上）：原地化开，不换视图，框里的字与焦点都在。
    /// 不给它调透明度：玻璃容器里的玻璃由容器一起画，透明度管不到
    let drawn: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.palette) private var palette
    @Environment(\.growth) private var growth
    @Environment(\.glassDepth) private var around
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
                .background { if growth.progress < 1 { grow.fill(Growth.standIn(palette)) } }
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
                .background(drawn ? palette.paper : .clear, in: shape)
                .overlay(shape.stroke(drawn ? palette.hair : .clear))
        } else {
            lined(content, in: shape)
        }
    }

    /// 玻璃里、玻璃下各垫一层半透的亮纸色，不染色：给玻璃染色（`tint`）在白纸上整块发灰，要压住就得垫到九成实，那就不透了（曾有五种配方，挨着摆时有的透、有的是块白板）。
    /// 系统的小块玻璃（矮于约 65 点）照它背后的明暗自己翻深浅，不看界面的外观：翻了里面的字被换成另一种颜色，压在我们的纸色上读不出（26.5 模拟器：浅色下夜里的天滚到名牌底下）。
    /// 下面那层让它看到的一直是界面自己的颜色，外观只有一个来源；不按系统版本分：27.0 模拟器上没见它翻，新版本翻不翻由不得我们。
    private func lined<T: Shape>(_ content: some View, in shape: T) -> some View {
        let lining = GlassLining(shape: shape, depth: depth ?? around, drawn: drawn)
        return content.background { lining }.glassEffect(drawn ? .regular.interactive(interactive) : .identity, in: shape).background { lining }
    }
}

/// 按压反馈只有这几类（`PressStyle` 按种类、列表的行 `RowStyle`、系统的主按钮）。调用处只说按的是哪一种（`Press`），两端写法相同；
/// 每种在各平台长什么样只在 `PressFeedback` 定，行的底只在 `RowMetrics` 定。
/// Mac 照原生控件（访达、邮件、备忘录的按钮、列表与卡片都这样）：按下的那一刻变淡（卡片压暗一层），松开即复原，
/// 不缩放、不回弹、不震动——缩放与回弹是触屏的习惯，在指针下显得软、慢；触控板的震动在 macOS 只给对齐这类反馈，点按钮不震。
/// Mac 悬停：指针一进来就有回应（同 macOS 26 工具栏玻璃钮的悬停，与 Linear、Raycast、Arc），淡入淡出 `Motion.fade`、不挪位置不缩放；iPad 的指针用系统的悬停效果。
/// 指针照 HIG 与访达、邮件：按钮、行、卡片都是箭头，手形只给打开网页的链接（`pointerStyle(.link)`）——手形在 Mac 上读作"这是网页链接"。
/// 悬停底的形状不归种类管：标签里画出按钮那一处说（`pressFace`），没说的是裸字。`mark` 的悬停由它所在的那一行回应，自己不垫底。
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
                    .overlayPreferenceValue(FacedKey.self) { faced in if lit, !faced, kind != .mark { HoverBed.words } }
                    .transformPreference(FacedKey.self) { $0 = false }
                    .opacity(active ? Self.dimmed : 1)
            }
        }
        .environment(\.buttonHovered, lit && kind != .card)
        .onHover { hovering = $0 }
        .presetHover($hovering)
        .animation(Motion.fade, value: lit)
        .animation(nil, value: active)
    }
    #else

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
            .environment(\.inButton, !card)
            .scaleEffect(active && !Motion.reduced ? scale : 1)
            .brightness(active && card ? -0.02 : 0)
            .opacity(active && (Motion.reduced || !card) ? (kind == .inline ? Self.inlineDimmed : 0.9) : 1)
            .animation(active ? Motion.press : Motion.release, value: active)
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.55), trigger: active) { _, now in now && kind != .inline }
    }

    private static let inlineDimmed = 0.5
    #endif
}

extension EnvironmentValues {
    /// 所在的按钮上指针正停着（Mac）；触屏上一直是 false，整张卡（`Press.card`）是自己压暗一层，不往里传
    @Entry var buttonHovered = false
    #if os(iOS)
    /// 这块标签在按钮里：iPad 的悬停由系统画，只告诉它哪些该画。同一块标签单独摆着（只有一个 Agent 时的名字）、画在整张卡里、在有行底的行里都不算
    @Entry var inButton = false
    #endif
}

extension View {
    func toggledOn(_ on: Bool) -> some View { modifier(ToggledOn(on: on)) }

    /// 按钮看得见的形状，挂在画出它的那一处（底、图标的格、一行字的框），全 App 只在这里说一次：Mac 悬停垫的底、iPad 指针吸上去的都是它。
    /// 点得到的不跟着变圆：一直是这一处的整个框，四角也算；要比看得见的大时，外面照旧补 `frame` 与 `contentShape(.interaction, .rect)`，只管点按、不盖掉这里的形状（盖在菜单钮里就画成方的）。
    func pressFace(_ shape: some Shape) -> some View { modifier(PressFace(shape: shape)) }

    /// 裸字的悬停底，比字宽出一圈。按钮里没有 `pressFace` 时整块标签自己就垫它；只有标签里的一段字看得出能点（`Press.mark`）时挂在那一段上，`lit` 由外面给。
    @ViewBuilder func pressWords(lit: Bool) -> some View {
        #if os(macOS)
        overlay { if lit { HoverBed.words } }.animation(Motion.fade, value: lit)
        #else
        self
        #endif
    }
}

private struct PressFace<S: Shape>: ViewModifier {
    let shape: S

    #if os(macOS)
    @Environment(\.buttonHovered) private var lit

    func body(content: Content) -> some View {
        content
            .contentShape(.rect)
            .overlay { if lit { HoverBed(shape: shape) } }
            .animation(Motion.fade, value: lit)
            .preference(key: FacedKey.self, value: true)
    }
    #else
    @Environment(\.inButton) private var inButton

    /// SwiftUI 的按钮在 iPad 上自己不带指针效果（系统样式的也不带），在说形状的这一处开；高亮还是整块浮起由系统按大小定，停用时不给。
    /// 不开在按钮外层：那里为了好点补过一圈 `contentShape(.rect)`，系统就照那一圈画。
    func body(content: Content) -> some View { content.contentShape(.rect).contentShape(.hoverEffect, shape).hoverEffect(isEnabled: inButton) }
    #endif
}

#if os(macOS)
/// 按钮里说过自己的形状没有
private struct FacedKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct HoverBed<S: Shape>: View {
    let shape: S
    var outset = EdgeInsets()
    @Environment(\.palette) private var palette

    var body: some View {
        shape.fill(palette.fill).padding(outset).allowsHitTesting(false).transition(.opacity)
    }
}

extension HoverBed where S == RoundedRectangle {
    static var words: Self {
        HoverBed(shape: RoundedRectangle(cornerRadius: Radius.block), outset: EdgeInsets(top: -2, leading: -6, bottom: -2, trailing: -6))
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
