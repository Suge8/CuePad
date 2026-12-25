import CueStore
import SwiftUI

/// 等你的卡左沿透进来的光：这条会话此刻状态的颜色，一粒粒从卡沿往里散开，散到字起笔的地方为止（`reach`）。
/// 与状态的网点小样（`StateDot`）同一套画法、同一份样子（`DotLook`）：在问你的呼吸，出错与被打断是碎的颗粒，有新回复的亮着不动。
/// 垫在卡的内容底下，卡上不再另画状态记号。
struct StateGlow: View {
    let shown: SessionShown
    let reach: CGFloat
    let radius: CGFloat
    /// 占住一大块的卡（`BoardWaitGreat`）：整条沿都亮、亮得实，不往上下两头收
    var wide = false
    @Environment(\.palette) private var palette
    @LoopsPlay private var loops

    var body: some View {
        GlowLayer(look: shown.status.look, color: shown.glow(palette), plays: loops, radius: radius, wide: wide)
            .frame(width: reach).frame(maxWidth: .infinity, alignment: .leading)
            .readerHidden(true)
    }
}

extension SessionShown {
    /// 一片光要的是鲜亮的那一档：`tint` 是给小字读的，浅底上压得深，铺开了发暗。
    func glow(_ palette: Palette) -> Color {
        switch status {
        case .asking: palette.signal(.asks).fill
        case .unread, .awaitsReply: palette.signal(.reply).fill
        default: tint(palette)
        }
    }
}

/// 两张静止的图叠着：底下一层一直在，上面一层只有在呼吸的才有，动的是它的不透明度，由渲染服务放（理由同 `LoopLayer`）。
/// 圆角外的格子不画，不用裁切：裁切要多一趟离屏。
private struct GlowLayer {
    let look: DotLook
    let color: Color
    let plays: Bool
    let radius: CGFloat
    let wide: Bool

    private struct Light: Equatable {
        /// 光源处多亮、照到 `reach` 的几成
        var power: Double, far: Double
        var grainy = false
        /// 往上下两头收掉几成
        var narrows = 0.8
    }

    private static func ground(_ look: DotLook, wide: Bool) -> Light {
        if wide { return Light(power: look == .breath ? 1 : 1.3, far: look == .breath ? 0.85 : 1, grainy: look == .grain, narrows: 0.12) }
        return switch look {
        case .breath: Light(power: 0.62, far: 0.72)
        case .grain: Light(power: 1.5, far: 0.9, grainy: true)
        case .tide, .lit: Light(power: 1.15, far: 0.9)
        case .still, .dark: Light(power: 0.6, far: 0.8)
        }
    }

    private static func breath(wide: Bool) -> Light { Light(power: 1.45, far: 1, narrows: wide ? 0.12 : 0.8) }
    private static let levels: [Float] = [0, 0.38, 1]

    /// 光源在左沿外、卡的半高处：近处一片亮，往里、往上下两头散成一粒粒
    private static func draw(_ light: Light, color: Color.Resolved, columns: Int, rows: Int, radius: CGFloat, pixels: Int) -> CGImage {
        DotField.paint(columns: columns, rows: rows, pixels: pixels, color: color, levels: levels) { x, y in
            guard within(x, min(y, rows - 1 - y), radius: radius) else { return nil }
            let off = abs((Double(y) + 0.5) / Double(rows) * 2 - 1), depth = (Double(x) + 0.5) / (Double(columns) * light.far * (1 - light.narrows * pow(off, 2.2)))
            guard depth < 1 else { return nil }
            let bright = light.power * pow(1 - depth, 1.35) * (light.grainy ? 0.3 + 1.35 * DotField.noise(x, y) : 1)
            let level = DotField.level(bright, x, y)
            return level > 0 ? level : nil
        }
    }

    /// 这一格整个在圆角里（`y` 从近的那一头数）
    private static func within(_ x: Int, _ y: Int, radius: CGFloat) -> Bool {
        let dx = radius - CGFloat(x) * DotField.cell, dy = radius - CGFloat(y) * DotField.cell
        return dx <= 0 || dy <= 0 || dx * dx + dy * dy <= radius * radius
    }

    final class Host: LoopHostBase {
        private let ground = CALayer(), lit = CALayer()
        private var glow: (look: DotLook, color: Color.Resolved, plays: Bool, radius: CGFloat, wide: Bool)?
        /// 图是按多少格画的；换了样子、颜色要重画时是 nil
        private var drawn: (columns: Int, rows: Int)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            #if os(iOS)
            isUserInteractionEnabled = false
            let root = layer
            #else
            wantsLayer = true
            let root = layer!
            #endif
            for layer in [ground, lit] {
                layer.magnificationFilter = .nearest
                layer.minificationFilter = .nearest
                root.addSublayer(layer)
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        private var displayScale: CGFloat { traitCollection.displayScale }
        #else
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            place()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }
        #endif

        func show(_ look: DotLook, color: Color.Resolved, plays: Bool, radius: CGFloat, wide: Bool) {
            if let glow, glow == (look, color, plays, radius, wide) { return }
            if let glow, (glow.look, glow.color) != (look, color) {
                for layer in [ground, lit] {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = Motion.Fade.duration
                    fade.timingFunction = Motion.Fade.timing
                    layer.add(fade, forKey: kCATransition)
                }
            }
            glow = (look, color, plays, radius, wide)
            drawn = nil
            #if os(iOS)
            setNeedsLayout()
            #else
            needsLayout = true
            #endif
        }

        private func place() {
            guard let glow, bounds.width > 0, bounds.height > 0 else { return }
            let columns = Int(bounds.width / DotField.cell), rows = Int(bounds.height / DotField.cell), pixels = Int(DotField.cell * displayScale)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let size = CGSize(width: CGFloat(columns) * DotField.cell, height: CGFloat(rows) * DotField.cell)
            let top = ((bounds.height - size.height) / 2 * displayScale).rounded() / displayScale
            for layer in [ground, lit] { layer.frame = CGRect(origin: CGPoint(x: 0, y: top), size: size) }
            if let drawn, drawn == (columns, rows) { return }
            drawn = (columns, rows)
            let breathes = glow.look == .breath
            ground.contents = GlowLayer.draw(GlowLayer.ground(glow.look, wide: glow.wide), color: glow.color, columns: columns, rows: rows, radius: glow.radius, pixels: pixels)
            lit.contents = breathes ? GlowLayer.draw(GlowLayer.breath(wide: glow.wide), color: glow.color, columns: columns, rows: rows, radius: glow.radius, pixels: pixels) : nil
            lit.opacity = 0.6
            lit.removeAnimation(forKey: "loop")
            guard breathes, glow.plays else { return }
            let breath = CABasicAnimation(keyPath: "opacity")
            (breath.fromValue, breath.toValue) = (0.1, 1)
            breath.duration = glow.look.cycle.period / 2
            breath.autoreverses = true
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            _ = LoopLayer.Host.loop(breath, on: lit, frameRate: 15)
        }
    }
}

#if os(iOS)
extension GlowLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays, radius: radius, wide: wide) }
}
#else
extension GlowLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays, radius: radius, wide: wide) }
}
#endif
