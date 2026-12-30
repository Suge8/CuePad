import SwiftUI

/// 停着的一道细颗粒的浪：每天做完几件、用掉多少（`DoneTide`）。
struct GrainHills: View {
    let size: CGSize
    /// 从左到右：在哪、多高
    let crest: [CGPoint]
    let deep: CGFloat
    let tone: CueNow.Tone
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
            guard let rendered = try? await GrainGPU.shared.render(job), !Task.isCancelled else { return }
            withAnimation(image == nil ? nil : Motion.fade) { image = rendered }
            drawn = job
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private var job: GrainGPU.Hills { GrainGPU.Hills(size: size, crest: crest, deep: deep, ramp: palette.grain(tone), scale: scale) }

    /// 每天多高连成一道：`full` 顶到头，两边各让出 `edge`，边上的平着接出去
    static func crest(_ values: [Int], full: Int, size: CGSize, edge: CGFloat) -> [CGPoint] {
        let cell = (size.width - 2 * edge) / CGFloat(values.count)
        let tops = values.enumerated().map { CGPoint(x: edge + cell * (CGFloat($0) + 0.5), y: CGFloat($1) / CGFloat(full) * (size.height - Spacing.item)) }
        return [CGPoint(x: 0, y: tops.first?.y ?? 0)] + tops + [CGPoint(x: size.width, y: tops.last?.y ?? 0)]
    }
}

extension GrainGPU.Hills {
    init(size: CGSize, crest: [CGPoint], deep: CGFloat, ramp: [Color], scale: CGFloat, ridged: Bool = false) {
        let grain = scale / GrainGPU.pixels(scale)
        self.init(
            width: max(1, Int((size.width * grain).rounded())), height: max(1, Int((size.height * grain).rounded())), grain: Float(grain), deep: Float(deep),
            crest: crest.map { SIMD2(Float($0.x), Float($0.y)) }, ramp: GrainGPU.ramp(ramp), ridged: ridged)
    }
}
