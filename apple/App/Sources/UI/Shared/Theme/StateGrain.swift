import CueStore
import MetalKit
import SwiftUI

/// 等你的大卡底下的浪，是一粒粒细颗粒：这条会话此刻状态的颜色，前后两道浪各自起伏，让开卡上的每一行字（`words`，在这张卡里的位置）。
/// 在问你的才起伏，别的状态停在一刻。颗粒待在原地，变的是浪的形状，图片怎么挪都挪不出来（整张往右滑的那版被说“像是横移”），所以逐帧画：
/// 只按颗粒那么粗的格子画，一粒一个像素；只有露出一大半的那张动，页藏起、减弱动态效果、省电时都停。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let radius: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @PageActive private var active
    @State private var inView = true

    var body: some View {
        WaveSurface(
            pipeline: GrainGPU.shared.wave, ramp: GrainGPU.ramp([palette.paper] + palette.grain(shown.tone)),
            words: words.prefix(GrainGPU.mostWords).map { SIMD4(Float($0.midX), Float($0.midY), Float($0.width / 2), Float($0.height / 2)) },
            grain: scale / max(1, (scale / 2).rounded()), radius: radius,
            plays: shown.status.look == .breath && active && inView && Motion.loops)
            .debugSettling(GrainGPU.shared.wave == nil)
            .task { await GrainGPU.shared.warm() }
            .onScrollVisibilityChange(threshold: 0.6) { inView = $0 }
            .allowsHitTesting(false)
            .readerHidden(true)
    }
}

private struct WaveSurface: Equatable {
    let pipeline: MTLRenderPipelineState?
    let ramp: [SIMD4<Float>]
    let words: [SIMD4<Float>]
    /// 一点几粒
    let grain: CGFloat
    let radius: CGFloat
    let plays: Bool

    /// 浪走得慢，到 30 帧看不出更顺
    private static let frameRate = 20

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pipeline === rhs.pipeline && (lhs.ramp, lhs.words, lhs.grain, lhs.radius, lhs.plays) == (rhs.ramp, rhs.words, rhs.grain, rhs.radius, rhs.plays)
    }

    private struct Uniforms {
        var size: SIMD2<Float>
        var grain, moment: Float
        var words: UInt32
    }

    final class Canvas: MTKView {
        private var surface: WaveSurface?
        /// 停着时停在这一刻，接着动时从这里走
        private var moment = 2.0
        private var last: CFTimeInterval?

        init() {
            super.init(frame: .zero, device: GrainGPU.shared.device)
            colorPixelFormat = GrainGPU.format
            autoResizeDrawable = false
            preferredFramesPerSecond = WaveSurface.frameRate
            #if os(iOS)
            isOpaque = false
            backgroundColor = .clear
            let layer = layer
            #else
            colorspace = CGColorSpace(name: CGColorSpace.sRGB)
            let layer = layer!
            layer.isOpaque = false
            #endif
            layer.magnificationFilter = .nearest
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }

        required init(coder: NSCoder) { fatalError() }

        func show(_ next: WaveSurface) {
            guard next != surface else { return }
            surface = next
            #if os(iOS)
            layer.cornerRadius = next.radius
            #else
            layer!.cornerRadius = next.radius
            #endif
            enableSetNeedsDisplay = !next.plays
            isPaused = !next.plays
            fit()
            redraw()
        }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            fit()
        }

        private func redraw() { setNeedsDisplay() }
        #else
        override func layout() {
            super.layout()
            fit()
        }

        private func redraw() { needsDisplay = true }
        #endif

        /// 一粒一个像素。画布的大小要在画之前定：大小是零时系统不叫它画
        private func fit() {
            guard let surface else { return }
            let size = CGSize(width: (bounds.width * surface.grain).rounded(), height: (bounds.height * surface.grain).rounded())
            guard size != drawableSize else { return }
            drawableSize = size
            redraw()
        }

        override func draw(_ rect: CGRect) {
            guard let surface, let pipeline = surface.pipeline, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let commands = GrainGPU.shared.queue.makeCommandBuffer() else { return }
            let now = CACurrentMediaTime()
            if surface.plays { moment += last.map { min(now - $0, 0.1) } ?? 0 }
            last = surface.plays ? now : nil
            var uniforms = Uniforms(
                size: SIMD2(Float(bounds.width), Float(bounds.height)), grain: Float(surface.grain), moment: Float(moment), words: UInt32(surface.words.count))
            let words = surface.words + Array(repeating: .zero, count: GrainGPU.mostWords - surface.words.count)
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(words, length: words.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setFragmentBytes(surface.ramp, length: surface.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }
    }
}

#if os(iOS)
extension WaveSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> Canvas { Canvas() }
    func updateUIView(_ canvas: Canvas, context: Context) { canvas.show(self) }
}
#else
extension WaveSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> Canvas { Canvas() }
    func updateNSView(_ canvas: Canvas, context: Context) { canvas.show(self) }
}
#endif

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
