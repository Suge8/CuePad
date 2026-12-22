import QuartzCore
import SwiftUI

/// 会动的网点小样：一圈帧（`DotField.strip`）是一张图，动的只是取哪一帧（离散的 `contentsRect`），由渲染服务放，App 进程不参与（理由同 `LoopLayer`）。
/// 颜色画在图里，不用"只存浓淡的蒙版 + 有色的底"：蒙版每颗每帧多一趟离屏，一屏会话行常驻的渲染服务指令多四分之一；换色重画一条约一百万条指令。
struct DotLayer {
    let look: DotLook
    let color: Color
    let plays: Bool

    final class Host: LoopHostBase {
        private let grid = CALayer()
        private var look: DotLook?
        private var color: Color.Resolved?
        private var plays = false
        /// 循环按哪个高度定的相位；没在放是 nil
        private var phasedAt: CGFloat?

        override init(frame: CGRect) {
            super.init(frame: frame)
            #if os(iOS)
            isUserInteractionEnabled = false
            layer.addSublayer(grid)
            #else
            wantsLayer = true
            layer!.addSublayer(grid)
            #endif
            grid.magnificationFilter = .nearest
            grid.minificationFilter = .nearest
        }

        required init?(coder: NSCoder) { fatalError() }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            place()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            page = sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? UIScrollView }.first
            keepTide()
            setNeedsLayout()
        }

        private var displayScale: CGFloat { traitCollection.displayScale }
        /// 所在的滚动视图，进窗口时找一次：高度每圈都读，每次沿视图树找一遍占到滚动一帧的 6%
        private weak var page: UIScrollView?
        /// 在所在那一页内容里的高：滚动视图的坐标就是内容坐标
        private var height: CGFloat { convert(CGPoint.zero, to: page).y }
        #else
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            place()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            keepTide()
            needsLayout = true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }
        private var height: CGFloat {
            if let page = enclosingScrollView?.documentView {
                let y = convert(bounds.origin, to: page).y
                return page.isFlipped ? y : page.bounds.height - y
            }
            return window!.frame.height - convert(bounds.origin, to: nil).y
        }
        #endif

        /// 换样子、换色时旧的淡掉、新的淡入；放哪、画多大等排版（`place`）。
        func show(_ look: DotLook, color: Color.Resolved, plays: Bool) {
            guard look != self.look || color != self.color || plays != self.plays else { return }
            if self.look != nil, look != self.look || color != self.color {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.Fade.duration
                fade.timingFunction = Motion.Fade.timing
                grid.add(fade, forKey: kCATransition)
            }
            if look != self.look || plays != self.plays {
                grid.removeAnimation(forKey: "loop")
                phasedAt = nil
            }
            (self.look, self.color, self.plays) = (look, color, plays)
            keepTide()
            #if os(iOS)
            setNeedsLayout()
            #else
            needsLayout = true
            #endif
        }

        private func place() {
            guard let look, let color, window != nil else { return }
            let strip = DotStrip.of(look, color: color, cells: DotField.cells(in: min(bounds.width, bounds.height)), scale: displayScale)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            grid.frame = CGRect(x: ((bounds.width - strip.side) / 2).rounded(), y: ((bounds.height - strip.side) / 2).rounded(), width: strip.side, height: strip.side)
            grid.contents = strip.image
            grid.contentsRect = look.frame(look.cycle.rest)
            CATransaction.commit()
            phase()
        }

        /// 按此刻的高定相；没挪过就不动。返回有没有重挂
        @discardableResult fileprivate func phase() -> Bool {
            guard plays, let look, window != nil else { return false }
            let height = look == .tide ? height.rounded() : 0
            guard phasedAt != height, let loop = look.loop else { return false }
            phasedAt = height
            loop.timeOffset = look.lag(at: height)
            _ = LoopLayer.Host.loop(loop, on: grid, frameRate: look.frameRate)
            return true
        }

        private func keepTide() {
            if plays, look == .tide, window != nil { Tide.shared.hosts.insert(self) } else { Tide.shared.hosts.remove(self) }
        }
    }
}

/// 在放潮汐的那几颗，相位一直跟着各自此刻的高。
/// 行挪了位置（懒加载的行放到位、重排、上面插进一行），里面的视图收不到通知；而位置只在主线程跑过一圈后才会变，
/// 所以每圈末尾、Core Animation 提交之后对一遍。界面静着时主线程不转，这里也不跑。
private final class Tide {
    static let shared = Tide()
    var hosts: Set<DotLayer.Host> = []

    private init() {
        /// Core Animation 的提交是这个次序，排在它后面
        let commit = 2_000_000
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, commit + 1) { _, _ in
            MainActor.assumeIsolated {
                var moved = false
                for host in Tide.shared.hosts where host.phase() { moved = true }
                if moved { CATransaction.flush() }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}

/// 每种（样子、颜色、格数、像素比）一圈帧，第一次用到时画，全 App 共用。
private struct DotStrip {
    struct Key: Hashable {
        let look: DotLook
        let color: Color.Resolved
        let cells: Int
        let pixels: Int
    }

    let side: CGFloat
    let image: CGImage

    private static var made: [Key: DotStrip] = [:]

    static func of(_ look: DotLook, color: Color.Resolved, cells: Int, scale: CGFloat) -> DotStrip {
        let key = Key(look: look, color: color, cells: cells, pixels: Int(DotField.cell * scale))
        if let strip = made[key] { return strip }
        let strip = DotStrip(
            side: CGFloat(cells) * DotField.cell, image: DotField.strip(look, color: color, cells: cells, pixels: key.pixels, frames: 0..<look.cycle.frames))
        made[key] = strip
        return strip
    }
}

private extension DotLook {
    /// 那道浪在内容里一个波长多高（点）
    static let wavelength: CGFloat = 560

    func frame(_ index: Int) -> CGRect {
        let width = 1 / CGFloat(cycle.frames)
        return CGRect(x: CGFloat(index) * width, y: 0, width: width, height: 1)
    }

    var loop: CAKeyframeAnimation? {
        guard cycle.frames > 1 else { return nil }
        let loop = CAKeyframeAnimation(keyPath: "contentsRect")
        loop.values = (0..<cycle.frames).map(frame)
        loop.calculationMode = .discrete
        loop.duration = cycle.period
        return loop
    }

    var frameRate: Float { Float(cycle.frames) / Float(cycle.period) }

    /// 潮汐的相位按行在内容里的高定：整列连成一道往下走的浪，跟着内容一起滚，滚进来的行、换回工作中的行都接得上
    func lag(at height: CGFloat) -> Double {
        let turns = height / Self.wavelength
        return (turns.rounded(.up) - turns) * cycle.period
    }
}

#if os(iOS)
extension DotLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays) }
}
#else
extension DotLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(look, color: color.resolve(in: context.environment), plays: plays) }
}
#endif
