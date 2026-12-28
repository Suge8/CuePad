import CueStore
import SwiftUI

/// 等你的卡上的一颗像素球：列表里那颗状态小样（`StateDot`）放大了画，颜色是这条会话此刻的状态。排在最前的一张是一颗大的，从卡的右下角升起来，露出六成；别的是一颗完整的小球。
/// 实心的方格、五档实色，每一档成片，只在两档交界处按抖动表交错两三格；不透明、不留缝。在问你的，光绕着球慢慢走，动就是要你回答；别的不动。
/// 否决过：左沿一条往里散的网点（带缝的半透明小点糊在边上，没有画面）；一片平滑的渐变（不如像素风，也像模板）；满底的像素日出与云（字压在点上读不清）；
/// 整颗球都交错（发毛）、大球只切掉一点边（像贴上去的）、出错的表面粗糙（没人读得出，像噪点）。
struct StateOrb: View {
    let shown: SessionShown
    let size: Size
    @Environment(\.palette) private var palette

    struct Size: Hashable {
        /// 直径几格，一格几点
        fileprivate let across: Int, cell: CGFloat
        /// 卡的圆角几格：卡角外的格子不画，不用裁切（裁切要多一趟离屏）。整颗的不碰卡角，是 nil
        fileprivate let corner: Int?

        static let whole = Size(across: 15, cell: 2, corner: nil)

        static func rising(_ diameter: CGFloat, cell: CGFloat, corner: CGFloat) -> Size {
            Size(across: Int(diameter / cell), cell: cell, corner: Int((corner / cell).rounded()))
        }

        fileprivate var radius: Double { Double(across) / 2 }
        /// 露在卡里的一块几格
        fileprivate var columns: Int { corner == nil ? across : Int(radius * 1.65) }
        fileprivate var rows: Int { corner == nil ? across : Int(radius * 1.53) }
        var width: CGFloat { CGFloat(columns) * cell }
        var height: CGFloat { CGFloat(rows) * cell }
    }

    var body: some View {
        OrbLayer(size: size, look: shown.status.look, tones: palette.orb(shown.orbTone), plays: Motion.loops)
            .frame(width: size.width, height: size.height)
            .readerHidden(true)
    }
}

private extension SessionShown {
    var orbTone: CueNow.Tone {
        switch status {
        case .asking: .asks
        case .unread, .awaitsReply: .reply
        case .failed, .delivery(.failed): .failed
        case .working, .delivery, .cueAsking: .moving
        case .idle, .resting, .fresh, .interrupted, .unknown, .offline, .ended: .quiet
        }
    }
}

private struct OrbLayer {
    let size: StateOrb.Size
    let look: DotLook
    let tones: [Color]
    let plays: Bool

    struct Key: Hashable {
        let size: StateOrb.Size
        let look: DotLook
        let tones: [Color.Resolved]
    }

    final class Host: LoopHost {
        private let ball = CALayer()
        private var shown: (key: Key, plays: Bool)?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            ball.magnificationFilter = .nearest
            root.addSublayer(ball)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ key: Key, plays: Bool) {
            if let shown, shown == (key, plays) { return }
            if let shown, shown.key != key {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.Fade.duration
                fade.timingFunction = Motion.Fade.timing
                ball.add(fade, forKey: kCATransition)
            }
            shown = (key, plays)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ball.contents = OrbStrip.of(key)
            ball.contentsRect = OrbStrip.frame(0, of: key.look)
            CATransaction.commit()
            ball.removeAnimation(forKey: "loop")
            let frames = OrbStrip.frames(key.look)
            guard plays, frames > 1 else { return }
            LoopLayer.Host.loop("contentsRect", every: OrbStrip.period, frameRate: Float(Double(frames) / OrbStrip.period), on: ball) {
                OrbStrip.frame(Int(($0 * Double(frames)).rounded()) % frames, of: key.look)
            }
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ball.frame = bounds
            CATransaction.commit()
        }
    }
}

/// 每种（大小、样子、颜色）一圈帧，横着排成一条，一格一个像素，第一次用到时画，全 App 共用。
private enum OrbStrip {
    /// 光绕一圈多久
    static let period = 6.0
    private static var made: [OrbLayer.Key: CGImage] = [:]

    static func frames(_ look: DotLook) -> Int { look == .breath ? 48 : 1 }

    static func frame(_ index: Int, of look: DotLook) -> CGRect {
        let width = 1 / CGFloat(frames(look))
        return CGRect(x: CGFloat(index) * width, y: 0, width: width, height: 1)
    }

    static func of(_ key: OrbLayer.Key) -> CGImage {
        if let strip = made[key] { return strip }
        let strip = draw(key)
        made[key] = strip
        return strip
    }

    private static func draw(_ key: OrbLayer.Key) -> CGImage {
        let columns = key.size.columns, rows = key.size.rows, count = frames(key.look), stride = columns * count
        let context = CGContext(
            data: nil, width: stride, height: rows, bitsPerComponent: 8, bytesPerRow: stride * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let pixels = context.data!.bindMemory(to: UInt32.self, capacity: stride * rows)
        let inks = key.tones.map { tone in
            [tone.red, tone.green, tone.blue].reduce(UInt32(0xFF)) { $0 << 8 | UInt32(max(0, min($1, 1)) * 255 + 0.5) }
        }
        for index in 0..<count {
            let light = light(at: Double(index) / Double(count), of: key.look)
            for y in 0..<rows {
                for x in 0..<columns where inside(x, y, key.size) {
                    guard let step = step(x, y, radius: key.size.radius, light: light, steps: inks.count) else { continue }
                    pixels[y * stride + index * columns + x] = step < 0 ? 0xFFFF_FFFF : inks[step]
                }
            }
        }
        return context.makeImage()!
    }

    /// 光从左上照下来；在问你的绕着球走一小圈
    private static func light(at turn: Double, of look: DotLook) -> SIMD3<Double> {
        let swing = look == .breath ? 0.34 : 0, angle = 2 * .pi * turn
        let from = SIMD3(-0.52 + swing * cos(angle), -0.62 + swing * sin(angle), 0.59)
        return from / (from * from).sum().squareRoot()
    }

    /// 这一格是第几档（0 最亮）；球外是 nil，反光的那一小点是 -1
    private static func step(_ x: Int, _ y: Int, radius: Double, light: SIMD3<Double>, steps: Int) -> Int? {
        let dx = (Double(x) + 0.5) / radius - 1, dy = (Double(y) + 0.5) / radius - 1, far = dx * dx + dy * dy
        guard far <= 1 else { return nil }
        let face = SIMD3(dx, dy, (1 - far).squareRoot()), between = light + SIMD3(0, 0, 1)
        let glint = (face * between).sum() / (between * between).sum().squareRoot()
        if radius >= 16, glint > 1 - 1.45 / (radius * radius) { return -1 }
        // 背光的边沿一格宽的回光：球与卡、与自己的影子分得开
        if dx + dy > 0.75, far.squareRoot() > 1 - 1.15 / radius { return steps / 2 }
        let shade = 1 - max(0, (face * light).sum())
        return max(0, min(Int((shade * Double(steps) + seam * (Halftone.bayer(x, y) - 0.5)).rounded(.down)), steps - 1))
    }

    /// 两档交界处交错多宽（占一档的几成）
    private static let seam = 0.45

    /// 这一格整个在卡的右下角里
    private static func inside(_ x: Int, _ y: Int, _ size: StateOrb.Size) -> Bool {
        guard let corner = size.corner else { return true }
        let dx = x + 1 - (size.columns - corner), dy = y + 1 - (size.rows - corner)
        return dx <= 0 || dy <= 0 || dx * dx + dy * dy <= corner * corner
    }
}

#if os(iOS)
extension OrbLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(Key(size: size, look: look, tones: tones.map { $0.resolve(in: context.environment) }), plays: plays) }
}
#else
extension OrbLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(Key(size: size, look: look, tones: tones.map { $0.resolve(in: context.environment) }), plays: plays) }
}
#endif
