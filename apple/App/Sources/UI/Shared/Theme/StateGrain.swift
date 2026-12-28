import CueStore
import SwiftUI

/// 等你的大卡底下飘过的一道细颗粒：这条会话此刻状态的颜色，贴着底边从左往右抬起来，让开卡上的每一行字（`words`，在这张卡里的位置）。
/// 在问你的慢慢地漂，别的状态不动。画的是两张图：漂的前后两刻，动的只是上面那张的不透明度，由渲染服务放（理由同 `LoopLayer`）。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let radius: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var drawn: Drawn?

    private struct Drawn {
        let job: GrainGPU.Job
        let images: [CGImage]
    }

    var body: some View {
        GeometryReader { card in
            let job = job(card.size)
            GrainLayer(images: drawn?.images ?? [], plays: Motion.loops, radius: radius)
                .debugSettling(drawn?.job != job)
                // 换一份就换一个视图起任务，不用 task(id:)，理由同 `DitherImage`
                .background {
                    Color.clear.task {
                        let images = await GrainGPU.shared.render(job)
                        if !Task.isCancelled { drawn = Drawn(job: job, images: images) }
                    }
                    .id(job)
                }
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private func job(_ size: CGSize) -> GrainGPU.Job {
        GrainGPU.Job(
            size: SIMD2(Float(size.width), Float(size.height)), scale: Float(scale),
            words: words.prefix(GrainGPU.mostWords).map { SIMD4(Float($0.midX), Float($0.midY), Float($0.width / 2), Float($0.height / 2)) },
            ramp: GrainGPU.ramp([palette.paper] + palette.grain(shown.tone)),
            moments: shown.status.look == .breath ? [0, 0.7] : [0])
    }
}

extension SessionShown {
    var tone: CueNow.Tone {
        switch status {
        case .asking: .asks
        case .unread, .awaitsReply: .reply
        case .failed, .delivery(.failed): .failed
        case .cueAsking, .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): .quiet
        case .working, .delivery: .moving
        case .idle, .resting, .fresh, .interrupted, .unknown, .offline, .ended: .quiet
        }
    }
}

private struct GrainLayer {
    let images: [CGImage]
    let plays: Bool
    let radius: CGFloat

    final class Host: LoopHost {
        private let layers = [CALayer(), CALayer()]
        private var images: [CGImage] = []
        private var plays = false
        private static let period = 9.0

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            for layer in layers {
                layer.masksToBounds = true
                layer.cornerCurve = .continuous
                root.addSublayer(layer)
            }
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ images: [CGImage], plays: Bool, radius: CGFloat) {
            for layer in layers { layer.cornerRadius = radius }
            guard images != self.images || plays != self.plays else { return }
            if images != self.images {
                for (index, layer) in layers.enumerated() {
                    let fade = CATransition()
                    fade.type = .fade
                    fade.duration = Motion.Fade.duration
                    fade.timingFunction = Motion.Fade.timing
                    layer.add(fade, forKey: kCATransition)
                    layer.contents = images.indices.contains(index) ? images[index] : nil
                }
            }
            (self.images, self.plays) = (images, plays)
            let drifting = layers[1]
            drifting.removeAnimation(forKey: "loop")
            drifting.opacity = 0
            guard plays, images.count > 1 else { return }
            LoopLayer.Host.loop("opacity", every: Self.period, frameRate: 15, on: drifting) { LoopLayer.Host.breath($0) }
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in layers { layer.frame = bounds }
            CATransaction.commit()
        }
    }
}

#if os(iOS)
extension GrainLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(images, plays: plays, radius: radius) }
}
#else
extension GrainLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(images, plays: plays, radius: radius) }
}
#endif
