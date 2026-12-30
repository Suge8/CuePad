import QuartzCore
import SwiftUI

/// 飞着的气泡在路上显影：底用气泡自己的颜色，从字头往字尾一格格长出来，边上按阈值表抖开（`Halftone`），格子大到一眼看得出是像素。
/// 刚长出的格子带一点回答显影的色（`thinkingMid`、`thinkingHigh`），随即冷回气泡色：只有扫过去的那道边上有一丝。
/// 显影完是一整块气泡色，与真的那颗一样，落下时换过去看不出来。字一直是实的：它从输入框里飞出来，本来就看得见，跟着闪的话读不成句。
/// 各帧先画成一条、一格一个像素，由渲染服务逐帧取景（同 `SweepLayer`）。否决过每帧用 `Canvas` 重画：系统每收走一块旧画布就拿着提交的锁去问渲染服务，主线程陪着等，飞到半路停两百毫秒。
struct DevelopingBubble {
    let palette: Palette
    let done: () -> Void

    /// 一格的边长（点，取整到设备像素）：回答显影的网点（约 2 点）放在一整颗气泡上太细，看着是一层灰雾
    private static let grain: CGFloat = 4
    /// 扫过去的那道边有多宽（占整颗的几成）：边里按阈值表抖开，太窄是一道硬线，太宽又成了整颗一起闪
    private static let soft = 0.35
    /// 长出来之后多久冷下来（占整程的几成），刚长出时掺多少色
    private static let fresh = 0.18, tint = 0.4
    private static let bands = 4
    private static let frames = Int(Motion.Reveal.develop * 60)

    private static func strip(columns: Int, rows: Int, tints: [UInt32]) -> IOSurface {
        let strip = IOSurface.canvas(width: columns, height: rows * frames)!, stride = strip.bytesPerRow / 4
        strip.lock(seed: nil)
        defer { strip.unlock(seed: nil) }
        let cells = strip.baseAddress.assumingMemoryBound(to: UInt32.self)
        for frame in 0..<frames {
            let progress = Double(frame) / Double(frames - 1) * (1 + fresh)
            for y in 0..<rows {
                for x in 0..<columns {
                    let age = progress - (Double(x) / Double(columns) * (1 - soft) + Halftone.bayer(x, y) * soft)
                    cells[(frame * rows + y) * stride + x] = age > 0 ? tints[Int((max(0, 1 - age / fresh) * Double(bands - 1)).rounded())] : 0
                }
            }
        }
        return strip
    }

    fileprivate func host(in environment: EnvironmentValues) -> Host {
        Host(tints: (0..<Self.bands).map { band in
            let heat = Double(band) / Double(Self.bands - 1), hot = palette.thinkingMid.mix(with: palette.thinkingHigh, by: heat)
            return palette.bubble.mix(with: hot, by: heat * Self.tint).resolve(in: environment).opaquePixel
        }, done: done)
    }

    final class Host: LoopHost {
        private let cells = CALayer()
        private let tints: [UInt32]
        private var done: (() -> Void)?

        fileprivate init(tints: [UInt32], done: @escaping () -> Void) {
            (self.tints, self.done) = (tints, done)
            super.init(in: nil)
            cells.magnificationFilter = .nearest
            root.addSublayer(cells)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func place() {
            let cell = (DevelopingBubble.grain * displayScale).rounded() / displayScale
            let columns = Int((bounds.width / cell).rounded(.up)), rows = Int((bounds.height / cell).rounded(.up))
            guard let done, columns > 0, rows > 0 else { return }
            self.done = nil
            let frames = DevelopingBubble.frames, share = 1 / CGFloat(frames), views = (0..<frames).map { CGRect(x: 0, y: CGFloat($0) * share, width: 1, height: share) }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock(done)
            defer { CATransaction.commit() }
            cells.frame = CGRect(x: 0, y: 0, width: CGFloat(columns) * cell, height: CGFloat(rows) * cell)
            cells.contents = DevelopingBubble.strip(columns: columns, rows: rows, tints: tints)
            cells.contentsRect = views.last!
            cells.add(CAKeyframeAnimation.steps("contentsRect", views, over: Motion.Reveal.develop), forKey: "develop")
        }
    }
}

private extension Color.Resolved {
    nonisolated var opaquePixel: UInt32 {
        func byte(_ value: Float) -> UInt32 { UInt32(min(max(value, 0), 1) * 255 + 0.5) }
        return 0xFF00_0000 | byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}

#if os(iOS)
extension DevelopingBubble: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { host(in: context.environment) }
    func updateUIView(_: Host, context: Context) {}
}
#else
extension DevelopingBubble: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { host(in: context.environment) }
    func updateNSView(_: Host, context: Context) {}
}
#endif
