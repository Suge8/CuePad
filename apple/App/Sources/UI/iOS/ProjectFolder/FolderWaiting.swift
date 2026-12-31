#if os(iOS)
import CueStore
import MetalKit
import SwiftUI

/// 头一回打开：等那台 Mac 把文件夹送来，沙子越聚越像；到了张开，纸从里面飞到各自的位置（`unpacked`）。
struct FolderWaiting: View {
    let folder: ProjectFolder
    let macOff: Bool
    /// 到了，也张开了；给的是纸从哪里飞出来（全局坐标）
    let opened: (CGPoint) -> Void
    @State private var late = false
    @State private var mouth = CGPoint.zero
    @LoopsPlay private var play
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        let arrived = folder.tree != nil
        if !arrived, let why = folder.trouble(services.syncing) {
            NotSent(why: why, retry: folder.stuck(services.syncing).map { key in { services.syncing.retryFile(key) } }).padding(.top, Spacing.vacant)
        } else {
            let sleeps = !arrived && macOff && folder.awaited == nil, trouble = sleeps ? String(localized: "Mac 离线，上线后自动下载") : trouble
            VStack(spacing: Spacing.tight) {
                ZStack(alignment: .bottom) {
                    if sleeps {
                        FileGlyph(.asleep, side: 96).padding(.bottom, GatheringFolder.margin)
                    } else {
                        GatheringFolder(phase: arrived ? .arrived : trouble == nil ? .gathering(services.syncing.progress(of: folder.awaited)) : .lost, play: play) { opened(mouth) }
                            .onGeometryChange(for: CGPoint.self) { GatheringFolder.mouth(in: $0.frame(in: .global)) } action: { mouth = $0 }
                    }
                }
                .frame(height: GatheringFolder.height, alignment: .bottom)
                Text(verbatim: trouble ?? String(localized: "正在从 Mac 下载")).font(Typography.secondary).foregroundStyle(palette.ink2)
                    .opacity(arrived ? 0 : 1)
            }
            .animation(Motion.fade, value: arrived).animation(Motion.fade, value: sleeps)
            .frame(maxWidth: .infinity)
            // 内容已经在 iCloud 里的，等的是下载，不是那台 Mac
            .task(id: folder.awaited) {
                late = false
                guard folder.awaited == nil else { return }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                late = true
            }
        }
    }

    private var trouble: String? {
        switch services.syncing.fileWait {
        case .offline: String(localized: "无法连接 iCloud，恢复后自动下载")
        case .notSyncing: String(localized: "未在同步")
        case .turn: late ? String(localized: "那台 Mac 没有回应") : nil
        }
    }
}

extension View {
    /// 头一回等到的，从文件夹口出来，一个接一个落到自己的位置：纸是飞过去的，别的往上浮。没有 `mouth` 就一直在原位。
    func unpacked(_ order: Int, from mouth: CGPoint?, flies: Bool = false) -> some View { modifier(Unpacked(order: order, mouth: mouth, flies: flies)) }
}

private struct Unpacked: ViewModifier {
    let order: Int
    let mouth: CGPoint?
    let flies: Bool
    @State private var out = false

    func body(content: Content) -> some View {
        let inside = mouth != nil && !out, wait = flies ? 0.04 * Double(order) : 0.1 + 0.025 * Double(min(order, 12))
        content
            .animation(Motion.fade.delay(wait)) { $0.opacity(inside ? 0 : 1) }
            .scaleEffect(inside && flies ? 0.4 : 1)
            .offset(y: inside && !flies ? Spacing.part : 0)
            .dealt(flies ? mouth.map { Dealing(from: $0, spread: inside ? 0 : 1) } : nil)
            .onAppear { withAnimation(Motion.travel?.delay(wait)) { out = true } }
    }
}

/// 沙子聚成的文件夹（`FolderGrain`）：等着就慢慢聚、越走越慢，知道下载到几成的照它；等不来就散开；到了补满、张开，`opened` 一声。
/// 每一步都从眼前的样子接着走，几样来回换也不跳。
private struct GatheringFolder: UIViewRepresentable {
    enum Phase: Equatable {
        case gathering(Double?)
        case lost, arrived
    }

    let phase: Phase
    let play: LoopPlay
    let opened: () -> Void

    /// 文件夹多宽；上面留着沙子飘的地方
    private nonisolated static let wide: CGFloat = 168
    static let height: CGFloat = 276, margin = wide * 26 / 132
    nonisolated static func mouth(in frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.maxY - wide * 96 / 132) }

    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(self, context.environment.palette) }

    final class Host: LoopHost {
        private let sheet = CAMetalLayer()
        private var view: GatheringFolder?
        private var dark = false, ramp: [SIMD4<Float>] = []
        private var pipeline: MTLComputePipelineState?
        private var frames: FrameLink?
        private var last: CFTimeInterval?
        private var moment = 0.0, gather = 0.02, open = 0.0, landed = 0.0, told = false

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            (sheet.device, sheet.pixelFormat, sheet.colorspace) = (GrainGPU.shared.device, .bgra8Unorm, CGColorSpace(name: CGColorSpace.sRGB))
            (sheet.framebufferOnly, sheet.isOpaque, sheet.magnificationFilter) = (false, false, .nearest)
            root.addSublayer(sheet)
            Task { [weak self] in
                let pipeline = await FolderGrain.gather.value
                self?.pipeline = pipeline
                self?.refresh()
            }
        }

        required init?(coder: NSCoder) { fatalError() }
        isolated deinit { frames?.stop() }

        func show(_ next: GatheringFolder, _ palette: Palette) {
            (view, dark, ramp) = (next, palette.dark, GrainGPU.ramp(palette.grain(.moving)))
            refresh()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            refresh()
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sheet.frame = bounds
            CATransaction.commit()
            if frames == nil { draw() }
        }

        private func refresh() {
            guard let view else { return }
            let runs = view.play == .going && pipeline != nil && window != nil
            if runs, frames == nil {
                last = nil
                frames = FrameLink(on: self) { [weak self] in self?.tick(at: $0) }
            } else if !runs {
                frames?.stop()
                frames = nil
                if view.play == .still {
                    gather = 1
                    draw()
                }
                if view.phase == .arrived { tell() }
            }
        }

        private func tick(at now: CFTimeInterval) {
            // 等着时聚得慢，一秒三十帧够了；张开那一下逐帧画
            guard let view, view.phase == .arrived || now - (last ?? 0) > 0.03 else { return }
            let step = min(now - (last ?? now), 0.1)
            last = now
            moment += step
            func near(_ goal: Double, _ pace: Double) { gather += (goal - gather) * (1 - exp(-step / pace)) }
            switch view.phase {
            case .gathering(let done?): near(max(gather, 0.94 * done), 0.25)
            case .gathering(nil): near(0.94, 1.6)
            case .lost: near(0.12, 1.2)
            case .arrived:
                landed += step
                near(1, 0.09)
                let part = min(1, max(0, (landed - 0.12) / 0.36))
                open = part * part * (3 - 2 * part)
                if landed >= 0.32 { tell() }
            }
            draw()
        }

        /// 只说一次。也会从界面更新里来，等这次更新完再说
        private func tell() {
            guard let opened = view?.opened, !told else { return }
            told = true
            Task { opened() }
        }

        private func draw() {
            let grain = displayScale / GrainGPU.pixels(displayScale), size = CGSize(width: (bounds.width * grain).rounded(), height: (bounds.height * grain).rounded())
            guard let pipeline, size.width >= 1, size.height >= 1 else { return }
            if sheet.drawableSize != size { sheet.drawableSize = size }
            guard let drawable = sheet.nextDrawable(), let commands = GrainGPU.shared.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { return }
            var uniforms = FolderGrain.Gather(grain: Float(grain), wide: Float(GatheringFolder.wide), moment: Float(moment), gather: Float(gather), open: Float(open), dark: dark ? 1 : 0)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(drawable.texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<FolderGrain.Gather>.stride, index: 0)
            encoder.setBytes(ramp, length: ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.dispatchThreads(MTLSize(width: Int(size.width), height: Int(size.height), depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }
    }
}
#endif
