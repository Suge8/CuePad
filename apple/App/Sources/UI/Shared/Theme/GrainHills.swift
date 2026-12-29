import SwiftUI

/// 停着的一道细颗粒的浪：每天做完几件的那道，都从 `DoneTide.hills` 来。
struct GrainHills: View {
    let size: CGSize
    /// 从左到右：在哪、多高
    let crest: [CGPoint]
    let deep: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    @State private var drawn: GrainGPU.Hills?

    var body: some View {
        ZStack {
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.none).transition(.opacity) }
        }
        .frame(width: size.width, height: size.height)
        .debugSettling(drawn != job)
        .task(id: job) {
            let rendered = await GrainGPU.shared.render(job)
            guard !Task.isCancelled else { return }
            withAnimation(image == nil ? nil : Motion.fade) { image = rendered }
            drawn = job
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private var job: GrainGPU.Hills {
        let grain = scale / GrainGPU.pixels(scale)
        return GrainGPU.Hills(
            width: max(1, Int((size.width * grain).rounded())), height: max(1, Int((size.height * grain).rounded())), grain: Float(grain), deep: Float(deep),
            crest: crest.map { SIMD2(Float($0.x), Float($0.y)) }, ramp: GrainGPU.ramp(palette.grain(.done)))
    }
}
