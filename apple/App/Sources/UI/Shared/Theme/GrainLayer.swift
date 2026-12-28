import QuartzCore
import SwiftUI

/// 放一张画好的细颗粒（`GrainGPU`）。会动的一圈都在这张图里，动的只是取哪一块，由渲染服务放，App 进程不参与（理由同 `DotLayer`）。
/// 圆角由这一层自己裁：层里只有一张图，不多一趟离屏。
struct GrainLayer {
    enum Reel: Hashable {
        case still
        /// 一格一帧，一行一行往下排
        case grid(rows: Int, columns: Int, period: Double)
        /// 图宽两倍，左右两半一样：取景从右半滑到左半，画面就一直往右流。`pixels` 是一半有多宽，每一步落在整像素上，颗粒不糊
        case flow(pixels: Int, period: Double)

        var period: Double {
            switch self {
            case .still: 0
            case .grid(_, _, let period), .flow(_, let period): period
            }
        }

        var frames: Int {
            switch self {
            case .still: 1
            case .grid(let rows, let columns, _): rows * columns
            case .flow(_, let period): max(1, Int((period * Double(LoopLayer.frameRate)).rounded()))
            }
        }

        func rect(_ turn: Double) -> CGRect {
            switch self {
            case .still: return CGRect(x: 0, y: 0, width: 1, height: 1)
            case .grid(let rows, let columns, _):
                let index = Int((turn * Double(frames)).rounded()) % frames
                return CGRect(x: CGFloat(index % columns) / CGFloat(columns), y: CGFloat(index / columns) / CGFloat(rows), width: 1 / CGFloat(columns), height: 1 / CGFloat(rows))
            case .flow(let pixels, _):
                return CGRect(x: 0.5 - (turn * Double(pixels)).rounded() / Double(pixels * 2), y: 0, width: 0.5, height: 1)
            }
        }
    }

    let image: CGImage?
    var reel = Reel.still
    var radius: CGFloat = 0
    let plays: Bool

    final class Host: LoopHost {
        private let sheet = CALayer()
        private var image: CGImage?
        private var playing: (reel: Reel, plays: Bool)?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            sheet.masksToBounds = true
            sheet.cornerCurve = .continuous
            sheet.magnificationFilter = .nearest
            root.addSublayer(sheet)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: GrainLayer) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            sheet.cornerRadius = view.radius
            if view.image !== image {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.Fade.duration
                fade.timingFunction = Motion.Fade.timing
                sheet.add(fade, forKey: kCATransition)
                sheet.contents = view.image
                image = view.image
            }
            if let playing, playing == (view.reel, view.plays) { return }
            playing = (view.reel, view.plays)
            sheet.contentsRect = view.reel.rect(0)
            sheet.removeAnimation(forKey: "loop")
            guard view.plays, view.reel.frames > 1 else { return }
            LoopLayer.Host.loop("contentsRect", every: view.reel.period, frameRate: Float(view.reel.frames) / Float(view.reel.period), on: sheet) { view.reel.rect($0) }
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sheet.frame = bounds
            CATransaction.commit()
        }
    }
}

#if os(iOS)
extension GrainLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(self) }
}
#else
extension GrainLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(self) }
}
#endif
