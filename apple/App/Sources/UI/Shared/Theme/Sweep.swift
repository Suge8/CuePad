import IOSurface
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
    /// 各帧分给几个核同时画：一帧帧顺着画，光就比按下晚一截。
    @concurrent func strip(columns: Int, rows: Int, ink: Ink) async -> IOSurface {
        let frames = frames, strip = Self.surface(width: columns, height: rows * frames)
        strip.lock(seed: nil)
        defer { strip.unlock(seed: nil) }
        let stride = strip.bytesPerRow / 4
        nonisolated(unsafe) let cells = strip.baseAddress.assumingMemoryBound(to: UInt32.self)
        await withTaskGroup { group in
            for index in 0..<frames {
                group.addTask { paint(cells + index * rows * stride, stride: stride, columns: columns, rows: rows, ink: ink, at: Double(index) / Double(frames)) }
            }
        }
        return strip
    }

    private func paint(_ cells: UnsafeMutablePointer<UInt32>, stride: Int, columns: Int, rows: Int, ink: Ink, at p: Double) {
        for y in 0..<rows {
            let light = row(y, columns: columns, rows: rows, at: p)
            for x in light.span {
                guard let (raw, foam) = light.at(x) else { continue }
                let bright = min(raw * ink.strength, 1), level = min(Int(bright * 2 + Halftone.bayer(x, y)), 2)
                guard level > 0 || bright > 0.12 else { continue }
                cells[y * stride + x] = Self.pixel(ink.color, white: foam * ink.foam, alpha: Self.levels[level])
            }
        }
    }

    /// 图层直接拿去用的一块：交 `CGImage` 的话，提交那一下主线程要把每一帧重画成渲染服务认的格式。
    private static func surface(width: Int, height: Int) -> IOSurface {
        let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4),
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ])!
        if let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
        return surface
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

    private func row(_ y: Int, columns: Int, rows: Int, at p: Double) -> Row {
        let across = { (x: Int) in (Double(x) + 0.5) / Double(columns) }, middle = (Double(y) + 0.5) / Double(rows) * 2 - 1
        func cells(_ from: Double, _ to: Double) -> Range<Int> {
            let start = max(0, Int(from * Double(columns))), end = min(columns, Int((to * Double(columns)).rounded(.up)))
            return start..<max(start, end)
        }
        switch self {
        case .wash(let reach) where reach < 1:
            let head = reach * sin(.pi * pow(p, 0.7)) * (1.05 - 0.35 * middle * middle)
            return Row(span: cells(0, head)) { x in
                let depth = across(x) / max(head, 0.001)
                return ((1 - depth) * 1.15, 0.22 * depth * depth * depth)
            }
        case .wash:
            let head = -0.05 + 1.8 * (0.55 * Self.smooth(p) + 0.45 * p) - 0.13 * middle * middle + 0.05 * (DotField.noise(y / 3, 3) - 0.5)
            return Row(span: cells(head - 1.1, head + 0.05)) { x in
                let behind = head - across(x)
                guard behind > 0 else { return DotField.noise(x, y) > 0.86 ? (0.5, 0) : nil }
                return (exp(-behind / 0.24) * 1.35, 0.55 * exp(-behind / 0.05))
            }
        case .glow:
            return Row(span: 0..<columns) { x in (0.62 - 0.3 * across(x), 0) }
        case .ring:
            let edge = (1 - pow(1 - p, 3)) * 0.96
            return Row(span: 0..<columns) { x in
                let dx = across(x) * 2 - 1, radius = (dx * dx + middle * middle).squareRoot(), behind = edge - radius
                return behind > 0 && radius < 1 ? (exp(-behind / 0.16) * (1 - p) * 1.3, 0) : nil
            }
        case .swell:
            let crest = -0.25 + 1.55 * (0.5 * Self.smooth(p) + 0.5 * p), rise = sin(.pi * min(p * 1.05, 1)), up = 1 - (Double(y) + 0.5) / Double(rows)
            guard up < rise else { return Row(span: 0..<0) { _ in nil } }
            return Row(span: 0..<columns) { x in
                let away = across(x) - crest, shape = exp(-away * away / (away > 0 ? 0.012 : 0.075))
                let top = (0.12 + 0.88 * shape) * rise * (0.94 + 0.06 * sin(across(x) * 40 + p * 9))
                guard up < top else { return nil }
                let depth = up / top
                return (pow(1 - depth, 0.8) * 0.95 * (0.25 + 0.75 * shape), 0.35 * pow(depth, 6) * shape)
            }
        }
    }

    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// 把一格格方块刻成一颗颗点的那张网
    static func gaps(columns: Int, rows: Int, pixels: Int) -> IOSurface {
        let net = DotField.paint(columns: columns, rows: rows, pixels: pixels, color: Color.Resolved(red: 0, green: 0, blue: 0), levels: [1]) { _, _ in 0 }
        let surface = surface(width: net.width, height: net.height)
        surface.lock(seed: nil)
        defer { surface.unlock(seed: nil) }
        CGContext(
            data: surface.baseAddress, width: net.width, height: net.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
            space: net.colorSpace!, bitmapInfo: net.bitmapInfo.rawValue)!.draw(net, in: CGRect(x: 0, y: 0, width: net.width, height: net.height))
        return surface
    }
}

/// 放一趟：每一帧在后台画好，排成一条交给渲染服务逐帧取景，主线程一帧都不画。放完就撤，平时没有这一层。
/// `start` 是图层时钟上的起点：晚到的从半路接着放，卡换了地方时新的那一处与旧的同一拍。
struct SweepLayer {
    let sweep: Sweep
    let color: Color
    let strength: Double
    let start: CFTimeInterval
    var radius: CGFloat = 0
    @Environment(\.palette) private var palette

    fileprivate func show(on host: Host, in environment: EnvironmentValues) {
        let ink = Sweep.Ink(color: color.resolve(in: environment), foam: environment.palette.dark ? 1 : 0, strength: strength)
        host.root.cornerRadius = radius
        host.show(sweep, ink: ink, start: start)
    }

    final class Host: LoopHost {
        private let light = CALayer(), gaps = CALayer()
        private var showing: (sweep: Sweep, ink: Sweep.Ink, start: CFTimeInterval)?
        private var playing: Task<Void, Never>?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            light.magnificationFilter = .nearest
            light.mask = gaps
            root.masksToBounds = true
            root.cornerCurve = .continuous
            root.addSublayer(light)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ sweep: Sweep, ink: Sweep.Ink, start: CFTimeInterval) {
            guard showing.map({ $0.sweep != sweep || $0.start != start }) ?? true else { return }
            showing = (sweep, ink, start)
            playing?.cancel()
            playing = nil
            setNeedsLayout()
        }

        override func place() {
            guard playing == nil, let showing, CACurrentMediaTime() < showing.start + showing.sweep.lasts else { return }
            let size = bounds.size, columns = Int((size.width / DotField.cell).rounded(.up)), rows = Int((size.height / DotField.cell).rounded(.up))
            guard columns > 0, rows > 0 else { return }
            let pixels = Int(DotField.cell * displayScale), scale = displayScale
            let drawing = Drawing.of(showing.sweep, showing.ink, columns: columns, rows: rows, pixels: pixels)
            playing = Task { [weak self] in
                let (strip, net) = await drawing.film.value
                guard !Task.isCancelled else { return }
                self?.play(strip, through: net, showing.sweep, from: showing.start, at: CGSize(width: CGFloat(columns) * DotField.cell, height: CGFloat(rows) * DotField.cell), scale: scale)
            }
        }

        private func play(_ strip: IOSurface, through net: IOSurface, _ sweep: Sweep, from start: CFTimeInterval, at size: CGSize, scale: CGFloat) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [light, gaps] in
                light.contents = nil
                gaps.contents = nil
            }

            defer { CATransaction.commit() }
            light.frame = CGRect(origin: .zero, size: size)
            gaps.frame = light.bounds
            gaps.contentsScale = scale
            gaps.contents = net
            light.contents = strip
            let count = sweep.frames, share = 1 / CGFloat(count)
            // 头一帧还没有光：没到起点、放完了，停着的都是它
            light.contentsRect = CGRect(x: 0, y: 0, width: 1, height: share)
            let play: CAKeyframeAnimation
            if sweep == .glow {
                light.opacity = 0
                play = CAKeyframeAnimation(keyPath: "opacity")
                play.values = [0, 1, 1, 0]
                play.keyTimes = [0, 0.18, 0.35, 1]
            } else {
                play = .steps("contentsRect", (0..<count).map { CGRect(x: 0, y: CGFloat($0) * share, width: 1, height: share) }, over: sweep.lasts)
            }
            play.duration = sweep.lasts
            play.beginTime = light.convertTime(start, from: nil)
            light.add(play, forKey: "sweep")
        }
    }
}

/// 画好的一趟。同一件的卡与正在落下去的那一份一样大，接着用同一趟，不重画、光不断；放完就放掉。
private final class Drawing {
    private struct Key: Hashable {
        let sweep: Sweep
        let ink: Sweep.Ink
        let columns: Int, rows: Int, pixels: Int
    }

    private static var held: [Key: Drawing] = [:]
    let film: Task<(IOSurface, IOSurface), Never>

    private init(_ key: Key) {
        film = Task.detached(priority: .userInitiated) {
            async let net = Sweep.gaps(columns: key.columns, rows: key.rows, pixels: key.pixels)
            let strip = await key.sweep.strip(columns: key.columns, rows: key.rows, ink: key.ink)
            return (strip, await net)
        }
    }

    static func of(_ sweep: Sweep, _ ink: Sweep.Ink, columns: Int, rows: Int, pixels: Int) -> Drawing {
        let key = Key(sweep: sweep, ink: ink, columns: columns, rows: rows, pixels: pixels)
        if let drawing = held[key] { return drawing }
        let drawing = Drawing(key)
        held[key] = drawing
        Task {
            try? await Task.sleep(for: .seconds(sweep.lasts))
            held[key] = nil
        }
        return drawing
    }
}

#if os(iOS)
extension SweepLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { show(on: host, in: context.environment) }
}
#else
extension SweepLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { show(on: host, in: context.environment) }
}
#endif
