import CueStore
import SwiftUI

/// 等你的卡从左下角底下升起来的一片光：这条会话此刻状态的颜色，近处亮、往上往右化开，像天边刚亮。垫在卡的内容底下，哪件任务、等了多久坐在光上。
/// 在问你的一呼一吸，别的亮着不动。
/// 否决过：左沿一条往里散的网点（被说不好看：圆角把它切得发毛，字又得为它让出一条沿）；光在正中（对称的一团，像现成的模板）；整张卡涂色。
struct StateGlow: View {
    let shown: SessionShown
    let radius: CGFloat
    /// 排在最前、占住一大块的一张
    var strong = false
    @Environment(\.palette) private var palette

    var body: some View {
        GlowLayer(hues: shown.light(palette), strength: strong ? 1 : 0.6, breathes: shown.status.look == .breath && Motion.loops, radius: radius)
            .readerHidden(true)
    }
}

extension SessionShown {
    fileprivate func light(_ palette: Palette) -> Palette.Light {
        switch status {
        case .asking: palette.light(.asks)
        case .unread, .awaitsReply: palette.light(.reply)
        case .failed, .delivery(.failed): palette.light(.failed)
        case .working, .delivery, .cueAsking: palette.light(.moving)
        case .idle, .resting, .fresh, .interrupted, .unknown, .offline, .ended: palette.light(.quiet)
        }
    }
}

/// 一层系统的渐变，由渲染服务画：卡变宽变高只改框，不重画。
struct GlowLayer {
    let hues: Palette.Light
    let strength: Double
    let breathes: Bool
    let radius: CGFloat

    final class Host: LoopHost {
        private let light = CAGradientLayer()
        private var shown: (hues: [Color.Resolved], strength: Double, breathes: Bool)?

        /// 光源在哪、照多远（按卡的宽高算）：在卡底下、偏左
        private static let source = CGPoint(x: 0.14, y: 1.16), reach = CGSize(width: 1, height: 0.8)
        private static let stops: [(at: Double, alpha: Double)] = [(0, 0.95), (0.3, 0.6), (0.6, 0.28), (1, 0)]

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            light.type = .radial
            light.startPoint = Self.source
            light.endPoint = CGPoint(x: Self.source.x + Self.reach.width, y: Self.source.y + Self.reach.height)
            light.locations = Self.stops.map { NSNumber(value: $0.at) }
            light.cornerCurve = .continuous
            light.masksToBounds = true
            root.addSublayer(light)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ hues: [Color.Resolved], strength: Double, breathes: Bool, radius: CGFloat) {
            light.cornerRadius = radius
            if let shown, shown == (hues, strength, breathes) { return }
            CATransaction.begin()
            CATransaction.setDisableActions(shown == nil)
            CATransaction.setAnimationDuration(Motion.Fade.duration)
            CATransaction.setAnimationTimingFunction(Motion.Fade.timing)
            light.colors = zip(hues + [hues[hues.count - 1]], Self.stops).map { $0.cgColor.copy(alpha: $1.alpha * strength * Double($0.opacity)) as Any }
            CATransaction.commit()
            shown = (hues, strength, breathes)
            light.removeAnimation(forKey: "loop")
            if breathes { LoopLayer.Host.loop("opacity", every: DotLook.breath.cycle.period, frameRate: 15, on: light) { 0.62 + 0.38 * LoopLayer.Host.breath($0) } }
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            light.frame = bounds
            CATransaction.commit()
        }
    }
}

#if os(iOS)
extension GlowLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(hues.map { $0.resolve(in: context.environment) }, strength: strength, breathes: breathes, radius: radius) }
}
#else
extension GlowLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(hues.map { $0.resolve(in: context.environment) }, strength: strength, breathes: breathes, radius: radius) }
}
#endif
