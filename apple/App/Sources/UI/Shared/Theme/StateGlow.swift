import CueStore
import SwiftUI

/// 等你的卡左沿透进来的光：这条会话此刻状态的颜色，一粒粒从卡沿往里散开，散到字起笔的地方为止（`reach`）。
/// 与状态的网点小样（`StateDot`）同一套画法、同一份样子（`DotLook`）：在问你的呼吸，出错与被打断是碎的颗粒，有新回复的亮着不动。
/// 垫在卡的内容底下，卡上不再另画状态记号。
struct StateGlow: View {
    let shown: SessionShown
    let reach: CGFloat
    let radius: CGFloat
    @Environment(\.palette) private var palette

    var body: some View {
        GlowLayer(look: shown.look, color: shown.glow(palette), plays: Motion.loops, form: .edge(radius: radius))
            .frame(width: reach).frame(maxWidth: .infinity, alignment: .leading)
            .readerHidden(true)
    }
}

/// 看板上等你的那一件，航迹尽头的一颗：同一片光收成一颗受光的球，左上亮、右下沉进暗里，四周散开一圈。
/// 点与点之间的缝里是球自己的暗处，不透着天：透着的话，蓝天上的橙是一团褐。
struct StatePlanet: View {
    let shown: SessionShown
    /// 球的直径
    let side: CGFloat

    var body: some View {
        let whole = side * (1 + 2 * GlowLayer.halo), body = side - DotField.cell, color = shown.planet
        GlowLayer(look: shown.look, color: color, plays: Motion.loops, form: .planet).frame(width: whole, height: whole)
            .background {
                Circle().fill(.radialGradient(colors: [color.mix(with: .black, by: 0.12), color.mix(with: .black, by: 0.55)], center: UnitPoint(x: 0.34, y: 0.32), startRadius: 0, endRadius: body * 0.78))
                    .frame(width: body, height: body)
            }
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

    /// 看板上那颗球与它拖着的一截（`BoardTrail`）：自己发亮的东西，什么天色都是鲜亮的那一档
    var planet: Color { glow(Self.bright) }
    var wake: (tail: Color, head: Color) { (planet, planet.mix(with: Self.bright.ink, by: 0.3)) }

    private static let bright = Palette(dark: true)
}

/// 两张静止的图叠着：底下一层一直在，上面一层只有在呼吸的才有，动的是它的不透明度，由渲染服务放（理由同 `LoopLayer`）。
/// 圆角外的格子不画，不用裁切：裁切要多一趟离屏。
private struct GlowLayer {
    enum Form: Equatable {
        case edge(radius: CGFloat)
        case planet
    }

    let look: DotLook
    let color: Color
    let plays: Bool
    let form: Form

    /// 球外散开的那一圈占直径几成
    fileprivate static let halo: CGFloat = 0.32

    private struct Light: Equatable {
        /// 光源处多亮、照到多远（几成）
        var power: Double, far: Double
        var grainy = false
    }

    private static func ground(_ look: DotLook) -> Light {
        switch look {
        case .breath: Light(power: 0.62, far: 0.72)
        case .grain: Light(power: 1.5, far: 0.9, grainy: true)
        case .tide, .lit: Light(power: 1.15, far: 0.9)
        case .still, .dark: Light(power: 0.6, far: 0.8)
        }
    }

    private static let breath = Light(power: 1.45, far: 1)

    private static func draw(_ form: Form, _ light: Light, color: Color.Resolved, columns: Int, rows: Int, pixels: Int) -> CGImage {
        switch form {
        case .edge(let radius): edge(light, color: color, columns: columns, rows: rows, radius: radius, pixels: pixels)
        case .planet: planet(light, color: color, cells: columns, pixels: pixels)
        }
    }

    /// 光源在左沿外、卡的半高处：近处一片亮，往里、往上下两头散成一粒粒
    private static func edge(_ light: Light, color: Color.Resolved, columns: Int, rows: Int, radius: CGFloat, pixels: Int) -> CGImage {
        DotField.paint(columns: columns, rows: rows, pixels: pixels, color: color, levels: [0, 0.38, 1]) { x, y in
            guard within(x, min(y, rows - 1 - y), radius: radius) else { return nil }
            let off = abs((Double(y) + 0.5) / Double(rows) * 2 - 1), depth = (Double(x) + 0.5) / (Double(columns) * light.far * (1 - 0.8 * pow(off, 2.2)))
            guard depth < 1 else { return nil }
            let bright = light.power * pow(1 - depth, 1.35) * (light.grainy ? 0.3 + 1.35 * DotField.noise(x, y) : 1)
            let level = DotField.level(bright, x, y)
            return level > 0 ? level : nil
        }
    }

    /// 光从左上方照来：受光的那一面亮成自己的浅色，背光的一面沉进自己的暗色里；`power` 是整颗多亮，散开的那一圈也跟着它
    private static func planet(_ light: Light, color: Color.Resolved, cells: Int, pixels: Int) -> CGImage {
        let black = Color.Resolved(red: 0, green: 0, blue: 0), white = Color.Resolved(red: 1, green: 1, blue: 1)
        // 从背光到受光：越暗越掺黑、越亮越掺白，中间一段是它自己的颜色
        let shades: [(Color.Resolved, Float)] = [(black, 0.44), (black, 0.28), (black, 0.12), (black, 0), (white, 0.08), (white, 0.2), (white, 0.34), (white, 0.5)], steps = shades.count
        // 头两种是外面那一圈的
        let inks = [0.34, 0.62].map { DotField.ink(color, $0) } + shades.map { DotField.ink(color.mixed(with: $0.0, by: $0.1)) }
        let center = Double(cells - 1) / 2, ball = Double(cells) / 2 / (1 + 2 * Double(halo))
        return DotField.paint(columns: cells, rows: cells, pixels: pixels, inks: inks) { x, y in
            let dx = (Double(x) - center) / ball, dy = (Double(y) - center) / ball, out = hypot(dx, dy), grain = light.grainy ? DotField.noise(x, y) : 0
            guard out <= 1 else {
                let left = 1 - (out - 1) / (2 * Double(halo))
                guard left > 0 else { return nil }
                let level = DotField.level(0.5 * light.power * pow(left, 2.4) * (light.grainy ? 0.3 + 1.1 * grain : 1), x, y)
                return level > 0 ? level - 1 : nil
            }
            let lit = max(0, -0.5 * dx - 0.54 * dy + 0.68 * (1 - out * out).squareRoot())
            let bright = (0.06 + 0.84 * pow(lit, 1.15)) * (0.62 + 0.36 * min(light.power, 1.2)) * (light.grainy ? 0.3 + 1.1 * grain : 1)
            return 2 + min(steps - 1, Int(bright * Double(steps - 1) + Halftone.bayer(x, y)))
        }
    }

    /// 这一格整个在圆角里（`y` 从近的那一头数）
    private static func within(_ x: Int, _ y: Int, radius: CGFloat) -> Bool {
        let dx = radius - CGFloat(x) * DotField.cell, dy = radius - CGFloat(y) * DotField.cell
        return dx <= 0 || dy <= 0 || dx * dx + dy * dy <= radius * radius
    }

    final class Host: LoopHost {
        private let ground = CALayer(), lit = CALayer()
        private var glow: (look: DotLook, color: Color.Resolved, plays: Bool, form: Form)?
        /// 图是按多少格画的；换了样子、颜色要重画时是 nil
        private var drawn: (columns: Int, rows: Int)?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            for layer in [ground, lit] {
                layer.magnificationFilter = .nearest
                layer.minificationFilter = .nearest
                root.addSublayer(layer)
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ look: DotLook, color: Color.Resolved, plays: Bool, form: Form) {
            if let glow, glow == (look, color, plays, form) { return }
            if let glow, (glow.look, glow.color) != (look, color) {
                for layer in [ground, lit] {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = Motion.Fade.duration
                    fade.timingFunction = Motion.Fade.timing
                    layer.add(fade, forKey: kCATransition)
                }
            }
            glow = (look, color, plays, form)
            drawn = nil
            setNeedsLayout()
        }

        override func place() {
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
            func image(_ light: Light) -> CGImage { GlowLayer.draw(glow.form, light, color: glow.color, columns: columns, rows: rows, pixels: pixels) }
            ground.contents = image(GlowLayer.ground(glow.look))
            lit.contents = breathes ? image(GlowLayer.breath) : nil
            lit.opacity = 0.6
            lit.removeAnimation(forKey: "loop")
            guard breathes, glow.plays else { return }
            LoopLayer.Host.loop("opacity", every: glow.look.cycle.period, frameRate: 15, on: lit) { 0.1 + 0.9 * LoopLayer.Host.breath($0) }
        }
    }
}

#if os(iOS)
extension GlowLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays, form: form) }
}
#else
extension GlowLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays, form: form) }
}
#endif
