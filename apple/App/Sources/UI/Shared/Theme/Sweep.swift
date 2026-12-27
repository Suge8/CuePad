import QuartzCore
import SwiftUI

/// 变化的那道光怎么走，都是网点（`Halftone`）：一格 `DotField.cell`，每格的亮度按那张抖动表量化成三档。
nonisolated enum Sweep: Hashable, Sendable {
    /// 从左沿漫过整张卡；`reach` 不到 1 的漫到那儿退回左沿
    case wash(reach: Double)
    /// 整张亮一下、淡掉：减弱动态效果时
    case glow
    /// 落定：行首那颗记号散开一圈
    case ring
    /// 一道潮从纸底走过
    case swell

    var lasts: TimeInterval {
        switch self {
        case .wash(let reach): reach < 1 ? 0.85 : 0.66
        case .glow: 0.9
        case .ring: 0.55
        case .swell: 1.05
        }
    }

    struct Ink: Hashable, Sendable {
        let color: Color.Resolved
        /// 浪头掺多少白：深色底上才掺，浅底上掺了就没了
        let foam: Double
        let strength: Double
    }

    static let rate = 60.0
    private static let levels: [Float] = [0.14, 0.5, 1]

    var frames: Int { self == .glow ? 1 : Int(lasts * Self.rate) }

    /// 一趟的各帧从上到下排成一条，一格一个像素，放的时候按 `DotField.cell` 放大、逐帧取景；格与格之间的缝是盖在上面的一张网（`gaps`）。
    /// 当场画：几个核一起一两毫秒，光与按下那一下同一帧上屏；挪到后台的话要等主线程空下来才挂得上，正赶上看板、会话条都在换。
    func strip(columns: Int, rows: Int, ink: Ink) -> IOSurface {
        let frames = frames, strip = IOSurface.canvas(width: columns, height: rows * frames)!
        strip.lock(seed: nil)
        defer { strip.unlock(seed: nil) }
        let stride = strip.bytesPerRow / 4
        nonisolated(unsafe) let cells = strip.baseAddress.assumingMemoryBound(to: UInt32.self)
        DispatchQueue.concurrentPerform(iterations: frames) { index in
            paint(cells + index * rows * stride, stride: stride, columns: columns, rows: rows, ink: ink, at: Double(index) / Double(frames))
        }
        return strip
    }

    private func paint(_ cells: UnsafeMutablePointer<UInt32>, stride: Int, columns: Int, rows: Int, ink: Ink, at p: Double) {
        let light = light(columns: columns, rows: rows, at: p)
        for y in 0..<rows {
            let row = light(y)
            for x in row.span {
                guard let (raw, foam) = row.at(x) else { continue }
                let bright = min(raw * ink.strength, 1), level = min(Int(bright * 2 + Halftone.bayer(x, y)), 2)
                guard level > 0 || bright > 0.12 else { continue }
                cells[y * stride + x] = Self.pixel(ink.color, white: foam * ink.foam, alpha: Self.levels[level])
            }
        }
    }

    private static func pixel(_ color: Color.Resolved, white: Double, alpha: Float) -> UInt32 {
        func byte(_ value: Float) -> UInt32 { UInt32(value * alpha * 255 + 0.5) }
        func mix(_ channel: Float) -> UInt32 { byte(channel + (1 - channel) * Float(white)) }
        return byte(1) << 24 | mix(color.red) << 16 | mix(color.green) << 8 | mix(color.blue)
    }

    /// 这一行里亮着的那一截，与各格的亮度、掺多少白
    private struct Row {
        let span: Range<Int>
        let at: (Int) -> (light: Double, foam: Double)?
    }

    /// 这一帧里每一行的光。只随列变的（潮头的形状）每帧算一次，不逐行重算。
    private func light(columns: Int, rows: Int, at p: Double) -> (Int) -> Row {
        let across = { (x: Int) in (Double(x) + 0.5) / Double(columns) }, middle = { (y: Int) in (Double(y) + 0.5) / Double(rows) * 2 - 1 }
        func cells(_ from: Double, _ to: Double) -> Range<Int> {
            let start = max(0, Int(from * Double(columns))), end = min(columns, Int((to * Double(columns)).rounded(.up)))
            return start..<max(start, end)
        }
        switch self {
        case .wash(let reach) where reach < 1:
            let front = reach * sin(.pi * pow(p, 0.7))
            return { y in
                let head = front * (1.05 - 0.35 * middle(y) * middle(y))
                return Row(span: cells(0, head)) { x in
                    let depth = across(x) / max(head, 0.001)
                    return ((1 - depth) * 1.15, 0.22 * depth * depth * depth)
                }
            }
        case .wash:
            let front = -0.05 + 1.8 * (0.55 * Self.smooth(p) + 0.45 * p)
            return { y in
                let head = front - 0.13 * middle(y) * middle(y) + 0.05 * (DotField.noise(y / 3, 3) - 0.5)
                return Row(span: cells(head - 1.1, head + 0.05)) { x in
                    let behind = head - across(x)
                    guard behind > 0 else { return DotField.noise(x, y) > 0.86 ? (0.5, 0) : nil }
                    return (exp(-behind / 0.24) * 1.35, 0.55 * exp(-behind / 0.05))
                }
            }
        case .glow:
            return { _ in Row(span: 0..<columns) { x in (0.62 - 0.3 * across(x), 0) } }
        case .ring:
            let edge = (1 - pow(1 - p, 3)) * 0.96
            return { y in
                Row(span: 0..<columns) { x in
                    let dx = across(x) * 2 - 1, radius = (dx * dx + middle(y) * middle(y)).squareRoot(), behind = edge - radius
                    return behind > 0 && radius < 1 ? (exp(-behind / 0.16) * (1 - p) * 1.3, 0) : nil
                }
            }
        case .swell:
            let crest = -0.25 + 1.55 * (0.5 * Self.smooth(p) + 0.5 * p), rise = sin(.pi * min(p * 1.05, 1))
            let wave = (0..<columns).map { x in
                let away = across(x) - crest, shape = exp(-away * away / (away > 0 ? 0.012 : 0.075))
                return (shape: shape, top: (0.12 + 0.88 * shape) * rise * (0.94 + 0.06 * sin(across(x) * 40 + p * 9)))
            }
            return { y in
                let up = 1 - (Double(y) + 0.5) / Double(rows)
                return Row(span: up < rise ? 0..<columns : 0..<0) { x in
                    let (shape, top) = wave[x]
                    guard up < top else { return nil }
                    let depth = up / top
                    return (pow(1 - depth, 0.8) * 0.95 * (0.25 + 0.75 * shape), 0.35 * pow(depth, 6) * shape)
                }
            }
        }
    }

    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// 把一格格方块刻成一颗颗点的那张网：每一行都一样，画好一行照着铺
    static func gaps(columns: Int, rows: Int, pixels: Int) -> IOSurface {
        let net = IOSurface.canvas(width: columns * pixels, height: rows * pixels)!, dot = DotField.dot(pixels)
        var line = [UInt32](repeating: 0, count: columns * pixels)
        for x in line.indices where dot.contains(x % pixels) { line[x] = 0xFF00_0000 }
        net.lock(seed: nil)
        defer { net.unlock(seed: nil) }
        for y in 0..<rows * pixels where dot.contains(y % pixels) { memcpy(net.baseAddress + y * net.bytesPerRow, line, line.count * 4) }
        return net
    }
}

/// 放一趟：排成一条交给渲染服务逐帧取景，放着的时候主线程不参与。放完就撤，平时没有这一层。一层只放一趟，换一趟换一层（`ChangeLightSpot`）。
/// `start` 是图层时钟上的起点：晚到的从半路接着放，卡换了地方时新的那一处与旧的同一拍。
struct SweepLayer {
    let sweep: Sweep
    let color: Color
    let strength: Double
    let start: CFTimeInterval
    var radius: CGFloat = 0
    @Environment(\.palette) private var palette

    fileprivate func make(in environment: EnvironmentValues) -> Host {
        let host = Host(self, ink: Sweep.Ink(color: color.resolve(in: environment), foam: palette.dark ? 1 : 0, strength: strength), in: environment.pageActivity)
        host.root.cornerRadius = radius
        return host
    }

    final class Host: LoopHost {
        private let light = CALayer(), gaps = CALayer()
        private let ink: Sweep.Ink
        private var waiting: SweepLayer?

        init(_ layer: SweepLayer, ink: Sweep.Ink, in activity: PageActivity?) {
            (waiting, self.ink) = (layer, ink)
            super.init(in: activity)
            light.magnificationFilter = .nearest
            light.mask = gaps
            root.masksToBounds = true
            root.cornerCurve = .continuous
            root.addSublayer(light)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func place() {
            let columns = Int((bounds.width / DotField.cell).rounded(.up)), rows = Int((bounds.height / DotField.cell).rounded(.up))
            guard let layer = waiting, columns > 0, rows > 0 else { return }
            waiting = nil
            let sweep = layer.sweep, frames = sweep.frames, share = 1 / CGFloat(frames)
            guard CACurrentMediaTime() < layer.start + sweep.lasts else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [light, gaps] in
                light.contents = nil
                gaps.contents = nil
            }
            defer { CATransaction.commit() }
            light.frame = CGRect(x: 0, y: 0, width: CGFloat(columns) * DotField.cell, height: CGFloat(rows) * DotField.cell)
            light.contents = sweep.strip(columns: columns, rows: rows, ink: ink)
            // 头一帧还没有光：没到起点、放完了，停着的都是它
            light.contentsRect = CGRect(x: 0, y: 0, width: 1, height: share)
            gaps.frame = light.bounds
            gaps.contents = Sweep.gaps(columns: columns, rows: rows, pixels: Int(DotField.cell * displayScale))
            let play: CAKeyframeAnimation
            if sweep == .glow {
                light.opacity = 0
                play = CAKeyframeAnimation(keyPath: "opacity")
                play.values = [0, 1, 1, 0]
                play.keyTimes = [0, 0.18, 0.35, 1]
            } else {
                play = .steps("contentsRect", (0..<frames).map { CGRect(x: 0, y: CGFloat($0) * share, width: 1, height: share) }, over: sweep.lasts)
            }
            play.duration = sweep.lasts
            play.beginTime = light.convertTime(layer.start, from: nil)
            light.add(play, forKey: "sweep")
        }
    }
}

#if os(iOS)
extension SweepLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { make(in: context.environment) }
    func updateUIView(_: Host, context: Context) {}
}
#else
extension SweepLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { make(in: context.environment) }
    func updateNSView(_: Host, context: Context) {}
}
#endif
