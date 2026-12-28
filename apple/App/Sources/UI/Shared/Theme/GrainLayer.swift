import QuartzCore
import SwiftUI

/// 放一张画好的细颗粒（`GrainGPU`）。会动的一圈都在这张图里，动的只是取哪一块，由渲染服务放，App 进程不参与。
struct GrainLayer {
    enum Reel: Hashable {
        case still
        /// 一格一帧，一行一行往下排
        case grid(rows: Int, columns: Int, period: Double)

        var period: Double {
            switch self {
            case .still: 0
            case .grid(_, _, let period): period
            }
        }

        var frames: Int {
            switch self {
            case .still: 1
            case .grid(let rows, let columns, _): rows * columns
            }
        }

        func rect(_ turn: Double) -> CGRect {
            switch self {
            case .still: return CGRect(x: 0, y: 0, width: 1, height: 1)
            case .grid(let rows, let columns, _):
                let index = Int((turn * Double(frames)).rounded()) % frames
                return CGRect(x: CGFloat(index % columns) / CGFloat(columns), y: CGFloat(index / columns) / CGFloat(rows), width: 1 / CGFloat(columns), height: 1 / CGFloat(rows))
            }
        }
    }

    let image: CGImage?
    var reel = Reel.still
    let plays: Bool

    final class Host: LoopHost {
        private let sheet = CALayer()
        private var image: CGImage?
        private var playing: (reel: Reel, plays: Bool)?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            sheet.magnificationFilter = .nearest
            root.addSublayer(sheet)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: GrainLayer) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            if view.image !== image {
                // 页藏着时层的时间停着，淡不完，也没人看
                if root.speed > 0 {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = Motion.Fade.duration
                    fade.timingFunction = Motion.Fade.timing
                    sheet.add(fade, forKey: kCATransition)
                }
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
