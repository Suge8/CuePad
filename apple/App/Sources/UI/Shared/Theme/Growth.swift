import SwiftUI

/// 浮层从触发处长开、原路收回（Mac 的搜索与新建输入框、宽屏气泡、手机的居中浮窗）：长的是外形，里面的内容一开始就按终位排好，不缩放、不重排。
/// 舞台挂 `Growing`、自己持有进度，进度经环境交给它下面第一块玻璃（`glass`）：
/// 玻璃的外形从起点插到自己的框，内容按终位裁在外形里、等外形长过 `textFrom` 才淡入；再往里的玻璃不跟着长（两端怎么画在 `GlassSurface.grown`）。
/// 起点是触发处在窗口里的框；键盘开的没有被点的钮，从浮层自己框的上沿正中、`seed` 倍大小长起：眼睛停在它要出现的地方，外形往下、往两边铺开。
/// 否决过缩放整块：字每帧按新大小重新栅格化，开合的主线程三成在重画字（Instruments 实测）。
nonisolated struct Growth: Equatable {
    var progress: CGFloat
    var source: CGRect?

    static let textFrom: CGFloat = 0.3
    static let glassFrom: CGFloat = 0.15
    static let seed: CGFloat = 0.6

    var clamped: CGFloat { min(max(progress, 0), 1) }

    /// 外形伸出终位、玻璃还没到的那段垫的实底：Mac 实心玻璃的底色；手机与 iPad 的玻璃透，垫纸色。
    @MainActor static func standIn(_ palette: Palette, reduceTransparency: Bool) -> Color {
        #if os(macOS)
        reduceTransparency ? palette.paper : palette.desk
        #else
        palette.paper
        #endif
    }
    var textOpacity: Double { min(max((progress - Self.textFrom) / (1 - Self.textFrom), 0), 1) }
    var glassOpacity: Double { min(max(progress / Self.glassFrom, 0), 1) }
}

extension EnvironmentValues {
    @Entry var growth: Growth?
}

struct Growing: ViewModifier, Animatable {
    var progress: CGFloat
    let source: CGRect?

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.growth, Growth(progress: progress, source: source))
    }
}

/// 长着的外形：自己的形状画在从起点插到自己框的那一块里（圆角按自己的形状，在小框里自然收成胶囊）。`from` 相对自己框的中心；没有时从上沿正中、`seed` 倍大小长起。
nonisolated struct GrowShape<Base: Shape>: Shape {
    let base: Base
    var progress: CGFloat
    let from: CGRect?
    var clips = false

    /// 裁内容用的那一份：长成之后不再收紧，内容（输入框上方弹出的列表）本来就可以伸出形状。
    var clipping: Self {
        var clip = self
        clip.clips = true
        return clip
    }

    func path(in rect: CGRect) -> Path {
        guard progress < 1 else { return base.path(in: clips ? rect.insetBy(dx: -rect.width, dy: -rect.height) : rect) }
        let start = from?.offsetBy(dx: rect.midX, dy: rect.midY) ?? CGRect(
            x: rect.midX - rect.width * Growth.seed / 2, y: rect.minY, width: rect.width * Growth.seed, height: rect.height * Growth.seed)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        return base.path(in: CGRect(
            x: lerp(start.minX, rect.minX), y: lerp(start.minY, rect.minY), width: lerp(start.width, rect.width), height: lerp(start.height, rect.height)))
    }
}
