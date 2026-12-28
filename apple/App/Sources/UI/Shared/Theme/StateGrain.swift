import CueStore
import MetalKit
import SwiftUI

/// 等你的卡底下的浪，是一粒粒细颗粒：这条会话此刻状态的颜色，前后两道浪各自起伏，让开卡上的每一行字（`words`，在这张卡里的位置）。
/// 在问你的才起伏，别的状态停在一刻。颗粒待在原地，变的是浪的形状，图片怎么挪都挪不出来（整张往右滑的那版被说“像是横移”），所以逐帧画：
/// 只按颗粒那么粗的格子画，一粒一个像素；只有露出一大半的那张动，页藏起、减弱动态效果、省电时都停。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let radius: CGFloat
    /// 浪占底下多高：卡再高，浪也贴着底
    var depth: CGFloat = 160
    /// 几张卡同时在问你时只有一张动
    var moves = true
    /// 哪张卡：几张停着的浪各停在各的一刻，不像盖出来的
    let card: UUID
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @PageActive private var active
    @State private var inView = true

    var body: some View {
        WaveSurface(
            ready: GrainGPU.shared.wave != nil, ramp: GrainGPU.ramp([palette.paper] + palette.grain(shown.tone)),
            words: words.prefix(GrainGPU.mostWords).map { SIMD4(Float($0.midX), Float($0.midY), Float($0.width / 2), Float($0.height / 2)) },
            grain: scale / max(1, (scale / 2).rounded()), radius: radius, depth: depth, start: Double(card.uuid.0),
            plays: moves && shown.status.look == .breath && active && inView && Motion.loops)
            .debugSettling(GrainGPU.shared.wave == nil)
            .task { await GrainGPU.shared.warm() }
            .onScrollVisibilityChange(threshold: 0.6) { inView = $0 }
            .allowsHitTesting(false)
            .readerHidden(true)
    }
}

private struct WaveSurface: Equatable {
    /// 着色器编好了没有
    let ready: Bool
    let ramp: [SIMD4<Float>]
    let words: [SIMD4<Float>]
    /// 一点几粒
    let grain: CGFloat
    let radius: CGFloat
    let depth: CGFloat
    /// 从第几秒的样子起
    let start: Double
    let plays: Bool

    /// 浪走得慢，到 30 帧看不出更顺
    private static let frameRate = 20

    private struct Uniforms {
        var size: SIMD2<Float>
        var depth, grain, moment: Float
        var words: UInt32
    }

    final class Canvas: MTKView {
        private var surface: WaveSurface?
        /// 走了多久：停着时停在这一刻，接着动时从这里走
        private var elapsed = 0.0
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
            fit()
            run()
        }

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            fit()
        }

        private func redraw() { setNeedsDisplay() }
        private let seen = true
        #else
        override func layout() {
            super.layout()
            fit()
        }

        private func redraw() { needsDisplay = true }

        /// 窗口被整个挡住时系统照样一帧帧叫它画；画着就占着约 110 MB 显卡命令内存（驱动的固定开销，与画多大、几帧无关），停了才还
        private var seen: Bool { window?.occlusionState.contains(.visible) == true }
        private var watching: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching.map(NotificationCenter.default.removeObserver)
            watching = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.run() }
                }
            }
            run()
        }
        #endif

        /// 停着时只画眼前这一帧
        private func run() {
            let runs = surface?.plays == true && seen
            enableSetNeedsDisplay = !runs
            isPaused = !runs
            if !runs { redraw() }
        }

        /// 一粒一个像素。画布的大小要在画之前定：大小是零时系统不叫它画
        private func fit() {
            guard let surface else { return }
            let size = CGSize(width: (bounds.width * surface.grain).rounded(), height: (bounds.height * surface.grain).rounded())
            guard size != drawableSize else { return }
            drawableSize = size
            redraw()
        }

        override func draw(_ rect: CGRect) {
            guard let surface, let pipeline = GrainGPU.shared.wave, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
                  let commands = GrainGPU.shared.queue.makeCommandBuffer() else { return }
            let now = CACurrentMediaTime()
            if !isPaused { elapsed += last.map { min(now - $0, 0.1) } ?? 0 }
            last = isPaused ? nil : now
            var uniforms = Uniforms(
                size: SIMD2(Float(bounds.width), Float(bounds.height)), depth: Float(min(bounds.height, surface.depth)), grain: Float(surface.grain), moment: Float(surface.start + elapsed), words: UInt32(surface.words.count))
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

extension View {
    /// 垫在这块字底下的浪，字在哪从排好的版上读
    func waves(_ shown: SessionShown, of id: UUID, radius: CGFloat, depth: CGFloat = 160, moves: Bool = true) -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { texts in
            GeometryReader { card in
                StateGrain(shown: shown, words: texts.flatMap { text in text.layout.map { $0.typographicBounds.rect.offsetBy(card[text.origin]) } }, radius: radius, depth: depth, moves: moves, card: id)
            }
        }
    }
}

private extension CGRect {
    func offsetBy(_ origin: CGPoint) -> CGRect { offsetBy(dx: origin.x, dy: origin.y).integral }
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
