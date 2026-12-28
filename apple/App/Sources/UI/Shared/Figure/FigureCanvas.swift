import MetalKit
import SwiftUI

final class FigureGPU {
    private(set) static var ready: FigureGPU?
    private static var warming: Task<Void, Never>?

    static func warm() {
        guard warming == nil else { return }
        warming = Task { ready = await FigureGPU() }
    }

    static func whenReady() async { await warming?.value }

    static let tileFormat = MTLPixelFormat.rgba32Float
    let device: MTLDevice
    let queue: MTLCommandQueue
    let field: MTLRenderPipelineState
    private let tileGlow, tileBlend, spriteGlow, spriteBlend: MTLRenderPipelineState

    private init() async {
        let device = MTLCreateSystemDefaultDevice()!
        self.device = device
        queue = device.makeCommandQueue()!
        let library = try! await device.makeLibrary(source: FigureShaders.source, options: nil)
        let fieldPass = MTLRenderPipelineDescriptor()
        fieldPass.vertexFunction = library.makeFunction(name: "tileFieldVertex")
        fieldPass.fragmentFunction = library.makeFunction(name: "figureTiles")
        fieldPass.colorAttachments[0].pixelFormat = Self.tileFormat
        fieldPass.colorAttachments[1].pixelFormat = Self.tileFormat
        field = try! await device.makeRenderPipelineState(descriptor: fieldPass)
        func make(_ vertex: String, additive: Bool) async -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: "dotFragment")
            let color = d.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
            return try! await device.makeRenderPipelineState(descriptor: d)
        }
        tileGlow = await make("tileVertex", additive: true)
        tileBlend = await make("tileVertex", additive: false)
        spriteGlow = await make("spriteVertex", additive: true)
        spriteBlend = await make("spriteVertex", additive: false)
    }

    func pipeline(tiles: Bool, additive: Bool) -> MTLRenderPipelineState {
        switch (tiles, additive) {
        case (true, true): tileGlow
        case (true, false): tileBlend
        case (false, true): spriteGlow
        case (false, false): spriteBlend
        }
    }
}

final class FigureRenderer: NSObject, MTKViewDelegate {
    let motion: FigureMotion
    var dark = true
    private var store: Store?
    private var frame = 0
    private let inFlight = DispatchSemaphore(value: Store.depth)

    private struct Store {
        static let depth = 3
        static let sprites = 512
        let tiles: [MTLTexture]
        let sprites: [MTLBuffer]

        init(_ device: MTLDevice) {
            let grid = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: FigureGPU.tileFormat, width: FigureLayout.tiles, height: FigureLayout.tiles, mipmapped: false)
            grid.usage = [.renderTarget, .shaderRead]
            grid.storageMode = .private
            tiles = (0..<2).map { _ in device.makeTexture(descriptor: grid)! }
            sprites = (0..<Self.depth).map { _ in device.makeBuffer(length: Self.sprites * MemoryLayout<FigureSprite>.stride, options: .storageModeShared)! }
        }
    }

    init(motion: FigureMotion) { self.motion = motion }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let gpu = FigureGPU.ready else { return }
        let t = CACurrentMediaTime()
        let (frameUniforms, sprites, under) = motion.step(at: t, dark: dark)
        let fps = motion.busy(at: t) ? 60 : 30
        if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let commands = gpu.queue.makeCommandBuffer() else { return }
        let store = store ?? Store(gpu.device)
        self.store = store
        inFlight.wait()
        commands.addCompletedHandler { @Sendable [inFlight] _ in inFlight.signal() }
        let points = store.sprites[frame % Store.depth]
        frame += 1
        sprites.withUnsafeBytes { bytes in bytes.baseAddress.map { points.contents().copyMemory(from: $0, byteCount: bytes.count) } }

        var uniforms = frameUniforms
        let size = MemoryLayout<FigureUniforms>.stride, n = FigureLayout.tiles
        let grid = MTLRenderPassDescriptor()
        for (index, texture) in store.tiles.enumerated() {
            grid.colorAttachments[index].texture = texture
            grid.colorAttachments[index].loadAction = .dontCare
        }
        let field = commands.makeRenderCommandEncoder(descriptor: grid)!
        field.setRenderPipelineState(gpu.field)
        field.setFragmentBytes(&uniforms, length: size, index: 0)
        field.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        field.endEncoding()

        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let render = commands.makeRenderCommandEncoder(descriptor: pass)!
        for step in 0..<2 {
            uniforms.f.w = Float(step)
            render.setVertexBytes(&uniforms, length: size, index: 0)
            render.setFragmentBytes(&uniforms, length: size, index: 0)
            let additive = step == 0 && dark
            func dots(_ range: Range<Int>) {
                guard !range.isEmpty else { return }
                render.setRenderPipelineState(gpu.pipeline(tiles: false, additive: additive))
                render.setVertexBuffer(points, offset: 0, index: 1)
                render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count, baseInstance: range.lowerBound)
            }
            dots(0..<under)
            render.setRenderPipelineState(gpu.pipeline(tiles: true, additive: additive))
            render.setVertexTextures(store.tiles, range: 0..<2)
            render.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n * n)
            dots(under..<sprites.count)
        }
        render.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}

struct FigureCanvas: View {
    let pose: FigurePose
    let arrives: Bool
    let leaving: Bool
    let play: LoopPlay
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        FigureSurface(pose: pose, arrives: arrives, leaving: leaving, play: play, dark: colorScheme == .dark)
            .frame(width: FigureLayout.canvas.width, height: FigureLayout.canvas.height)
            .allowsHitTesting(false)
            .readerHidden(true)
    }
}

private struct FigureSurface {
    let pose: FigurePose
    let arrives: Bool
    let leaving: Bool
    let play: LoopPlay
    let dark: Bool

    func makeCoordinator() -> FigureRenderer {
        FigureRenderer(motion: FigureMotion(pose: pose, arrives: arrives && play == .going, at: CACurrentMediaTime()))
    }

    func make(_ renderer: FigureRenderer) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.preferredFramesPerSecond = 30
        view.delegate = renderer
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        #else
        view.layer?.isOpaque = false
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        #endif
        update(view, renderer)
        return view
    }

    func update(_ view: MTKView, _ renderer: FigureRenderer) {
        let t = CACurrentMediaTime()
        renderer.dark = dark
        renderer.motion.set(pose, at: t)
        if leaving { renderer.motion.leave(at: t) }
        view.isPaused = play != .going
        view.enableSetNeedsDisplay = play != .going
        guard play != .going else { return }
        if play == .still { renderer.motion.settle() }
        redraw(view)
        if FigureGPU.ready == nil { Task { await FigureGPU.whenReady(); redraw(view) } }
    }

    private func redraw(_ view: MTKView) {
        #if os(iOS)
        view.setNeedsDisplay()
        #else
        view.needsDisplay = true
        #endif
    }
}

#if os(iOS)
extension FigureSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView { make(context.coordinator) }
    func updateUIView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
}
#else
extension FigureSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView { make(context.coordinator) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
}
#endif
