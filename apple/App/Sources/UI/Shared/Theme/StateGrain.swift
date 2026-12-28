import CueStore
import SwiftUI

/// 等你的大卡底下流过的一道细颗粒：这条会话此刻状态的颜色，从左往右流，让开卡上的每一行字（`words`，在这张卡里的位置）。
/// 在问你的才流，别的状态停着。画的是两张图：会流的那道光，和盖在它上面、不动的一层纸色（只盖字的四周）。动的只是那道光取哪一块（`GrainLayer`）。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let radius: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    /// 一秒流过多少点
    private static let speed = 44.0

    var body: some View {
        GeometryReader { card in
            let width = Int((card.size.width * scale).rounded()), height = Int((card.size.height * scale).rounded())
            if width > 0, height > 0 {
                let flows = shown.status.look == .breath
                Sheet(
                    job: GrainGPU.Card(kernel: .stream, width: width, height: height, scale: Float(scale), words: [], ramp: GrainGPU.ramp([palette.paper] + palette.grain(shown.tone))),
                    reel: .flow(pixels: width, period: card.size.width / Self.speed), radius: radius, plays: flows && Motion.loops)
                Sheet(
                    job: GrainGPU.Card(
                        kernel: .clearing, width: width, height: height, scale: Float(scale),
                        words: words.prefix(GrainGPU.mostWords).map { SIMD4(Float($0.midX), Float($0.midY), Float($0.width / 2), Float($0.height / 2)) },
                        ramp: GrainGPU.ramp([palette.paper])),
                    reel: .still, radius: radius, plays: false)
            }
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private struct Sheet: View {
        let job: GrainGPU.Card
        let reel: GrainLayer.Reel
        let radius: CGFloat
        let plays: Bool
        @State private var drawn: (job: GrainGPU.Card, image: CGImage)?

        var body: some View {
            GrainLayer(image: drawn?.image, reel: reel, radius: radius, plays: plays)
                .debugSettling(drawn?.job != job)
                // 换一份就换一个视图起任务，不用 task(id:)，理由同 `DitherImage`
                .background {
                    Color.clear.task {
                        let image = await GrainGPU.shared.render(job)
                        if !Task.isCancelled { drawn = (job, image) }
                    }
                    .id(job)
                }
        }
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
