import SwiftUI

enum ControlSize {
    case inline, compact, regular

    var height: CGFloat {
        #if os(iOS)
        switch self {
        case .inline: 32
        case .compact: 36
        case .regular: 44
        }
        #else
        switch self {
        case .inline: 24
        case .compact: 28
        case .regular: 36
        }
        #endif
    }

    #if os(iOS)
    static let target: CGFloat = 44
    #else
    static let target: CGFloat = 28
    #endif

    var font: Font {
        switch self {
        case .inline: Typography.meta
        #if os(iOS)
        case .compact: Typography.secondary
        #else
        case .compact: Typography.meta
        #endif
        case .regular: Typography.secondary
        }
    }

    var verticalPadding: CGFloat {
        #if os(macOS)
        self == .inline ? 2 : 6
        #else
        6
        #endif
    }

    var padding: CGFloat {
        switch self {
        case .inline: 8
        case .compact: 12
        case .regular: 16
        }
    }
}

enum ControlMetrics {
    static var height: CGFloat { ControlSize.regular.height }
    static let stroke: CGFloat = 1
    static let disabledOpacity = 0.45
}

struct ControlButtonStyle: ButtonStyle {
    enum Kind {
        case primary, secondary, quiet, glass, round, icon, circular
    }
    var kind = Kind.secondary
    var size = ControlSize.regular

    func makeBody(configuration: Configuration) -> some View {
        let surface = configuration.label.modifier(ControlSurface(kind: kind, size: size, destructive: configuration.role == .destructive))
        let feedback = PressFeedback(pressed: configuration.isPressed, kind: kind.round ? .button : .control)
        #if os(iOS)
        // 圆钮随手指鼓起、透光是玻璃自己给的，再叠一层缩小就打架
        if kind == .circular { surface.environment(\.inButton, true) } else { surface.modifier(feedback) }
        #else
        surface.modifier(feedback)
        #endif
    }
}

/// 点开菜单的钮，样子归按钮样式画。iPad 上系统菜单的点按由一颗 UIKit 按钮接管，标签里开的指针效果（`pressFace`）够不着，
/// 在外面照胶囊开：这些钮看得见的就是整块，方的画出来是圆。
struct ButtonMenu: MenuStyle {
    func makeBody(configuration: Configuration) -> some View {
        Menu(configuration).menuStyle(.button)
            #if os(iOS)
            .contentShape(.hoverEffect, .capsule).hoverEffect()
            #endif
    }
}

extension ControlButtonStyle.Kind {
    fileprivate var round: Bool {
        switch self {
        case .round, .icon, .circular: true
        case .primary, .secondary, .quiet, .glass: false
        }
    }
}

extension View {
    /// 浮在内容上的玻璃圆钮（页顶那一排、预览、窄屏侧栏那一排；挂在一排上管里面所有的钮与菜单）：三端同一种，只画图标，字号封顶同页顶那一排。
    /// 大小只有一种：`ControlMetrics.height` 见方（iOS 上同系统导航栏里的圆钮）；一排里相邻两颗隔 `Spacing.item` 以内时放进同一个 `GlassEffectContainer`，玻璃彼此取样、开合时相融。
    /// 不用系统的 `.glass` 按钮样式：它的玻璃垫不进衬色，和旁边的标题一块透、一块白；菜单钮在导航栏里还会被系统换成原生的。
    func glassCircle() -> some View {
        labelStyle(.iconOnly).menuStyle(ButtonMenu()).buttonStyle(ControlButtonStyle(kind: .circular))
            #if os(iOS)
            .dynamicTypeSize(...FloatingHeaderLayout.largestType)
            #endif
    }
}

#if os(iOS)
extension UINavigationBar {
    /// 返回钮只能用系统的（藏了自己画就没有左缘右滑，见 `BarFade`），它的玻璃 `glass(in:)` 够不着：全 App 在这一处给它垫上同一层衬色。
    static func linesBackButton() {
        let disc = CGRect(x: 0, y: 0, width: ControlMetrics.height, height: ControlMetrics.height)
        let bar = UINavigationBarAppearance()
        bar.backButtonAppearance.normal.backgroundImage = UIGraphicsImageRenderer(bounds: disc)
            .image { _ in UIBezierPath(ovalIn: disc).fill() }
            .withTintColor(UIColor {
                UIColor(Palette(dark: $0.userInterfaceStyle == .dark, highContrast: $0.accessibilityContrast == .high).glassLining(.thin))
            }, renderingMode: .alwaysOriginal)
        appearance().standardAppearance = bar
    }
}
#endif

struct ControlSurface: ViewModifier {
    struct Level: Equatable {
        let fraction: Double
        let color: Color
    }

    var kind = ControlButtonStyle.Kind.secondary
    var size = ControlSize.regular
    var selected = false
    var destructive = false
    var level: Level?
    var height: CGFloat?
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        shape(content).opacity(kind == .circular ? 1 : dim)
    }

    private var dim: Double { isEnabled ? 1 : ControlMetrics.disabledOpacity }

    @ViewBuilder private func shape(_ content: Content) -> some View {
        switch kind {
        case .circular:
            // 停用时只淡图形：玻璃跟着淡就比旁边的薄一截
            content
                .font(Typography.bodyBold)
                .foregroundStyle(ink.opacity(dim))
                .frame(width: ControlMetrics.height, height: ControlMetrics.height)
                .pressFace(.circle)
                .glass(in: .circle, interactive: true)
        case .icon:
            content
                .font(Typography.bodyBold)
                .foregroundStyle(ink)
                .frame(width: size.height, height: size.height)
                .pressFace(.circle)
                #if os(iOS)
                .frame(minWidth: ControlSize.target, minHeight: ControlSize.target)
                .contentShape(.interaction, .rect)
                #endif
        case .round:
            content
                .font(Glyph.small)
                .foregroundStyle(destructive ? palette.failure : palette.ink2)
                .frame(width: size.height, height: size.height)
                .background(palette.fill, in: .circle)
                .pressFace(.circle)
                .frame(minWidth: ControlSize.target, minHeight: ControlSize.target)
                .contentShape(.interaction, .rect)
        case .glass:
            content
                .font(size.font).emphasis(.bold)
                .foregroundStyle(ink)
                .padding(.horizontal, min(size.padding, ControlSize.compact.padding))
                .frame(height: size.height)
                .pressFace(.capsule)
                .glass(in: .capsule, interactive: true)
                #if os(iOS)
                .frame(minHeight: ControlSize.target)
                .contentShape(.interaction, .rect)
                #endif
        default:
            content
                .font(size.font).emphasis(.bold)
                .foregroundStyle(kind == .primary ? (destructive ? palette.onFill : palette.onAction) : ink)
                .padding(.horizontal, size.padding)
                .padding(.vertical, size.verticalPadding)
                .frame(minWidth: height, minHeight: height ?? size.height)
                .background(background, in: .capsule)
                .background {
                    if let level {
                        level.color.scaleEffect(x: level.fraction, anchor: .leading).clipShape(.capsule)
                    }
                }
                .overlay { Capsule().strokeBorder(kind == .secondary && !selected ? palette.hair : .clear, lineWidth: ControlMetrics.stroke) }
                .pressFace(.capsule)
                #if os(iOS)
                .frame(minHeight: ControlSize.target)
                .contentShape(.interaction, .rect)
                #endif
                .animation(Motion.fade, value: selected)
                .animation(Motion.fade, value: level)
        }
    }

    private var ink: Color { destructive ? palette.failure : palette.ink }

    private var background: Color {
        if selected { return palette.selection }
        return switch kind {
        case .primary: destructive ? palette.failureFill : palette.action
        case .quiet, .glass, .icon, .circular: .clear
        case .secondary, .round: palette.fill
        }
    }
}

/// 全 App 的开关：在根上挂一次（`PaletteProvider`），调用处只写 `Toggle`。开着的底是品牌靛蓝，同会话页、Cue 栏里开着的图标钮一个颜色；
/// 不用根上的 `tint`（墨色）：深色下墨色是白，开着的白底配白钮看着像关着。菜单里打勾的项用 `MenuCheck`，不直接写 `Toggle`。
/// Mac 的窗口不在前台时系统把开关画成灰的、开与关只差钮的位置，同系统设置一样，不另画。
struct BrandSwitch: ToggleStyle {
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(palette.signatureFill)
            #if os(iOS)
            .padding(.trailing, 2) // 系统把开关画得比它占的框右边多伸 2 点，不补上就越过同列控件与卡片的右沿
            #endif
    }
}
