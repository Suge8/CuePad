import CueStore
import MetalKit
import SwiftUI

/// 一张卡底下的浪长什么样
struct Wave: Equatable {
    let ramp: [SIMD4<Float>]
    /// 每一行字在卡里的位置
    let words: [CGRect]
    /// 一点几粒：一粒一个像素地画
    let grain: CGFloat
    let radius: CGFloat
    let depth: CGFloat
    /// 从第几秒的样子起
    let start: Double
    /// 从右下角涌上来的一个浪头，左边留空；不是的铺满底
    let surges: Bool
    /// 底下散成细沙的那一截多高；0 是铺满到底
    var shore: CGFloat = 0
}

/// 所有卡底下的浪一起画：一次提交画进一张图，各张卡只取自己那一块，几张一起动与一张动差不多费。
/// 否决过：每张卡各用一块 `MTKView`——六张一起动应用占 9.4% 处理器（一张 3.7%）；合成一张后十二张一起动 3% 到 4%。
/// 形状每一刻都不同，图片怎么挪都挪不出来（整张往右滑的那版被说“像是横移”），只能逐帧画。
final class WaveSea {
    static let shared = WaveSea()

    /// 在动的那几张；空了就不再画。画着时进程占着约 80 MB 显卡命令内存（驱动的固定开销，与画多大、几帧无关），停了才还
    /// 只记着，不攥着：窗口关掉时它们跟着页一起走，不等谁来注销
    private let riding = NSHashTable<WaveView.Host>.weakObjects()
    private var timer: Timer?
    /// 所有浪同一个钟，停着时不走：接着动时从停下的样子起
    private var clock = 0.0
    private var sheets: [Sheet] = []

    /// 浪走得慢，再多几帧看不出更顺
    private static let frame = 1.0 / 20

    struct Sheet {
        let surface: IOSurface
        let texture: MTLTexture

        init(width: Int, height: Int) {
            surface = IOSurface.canvas(width: width, height: height)!
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderWrite
            texture = GrainGPU.shared.device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)!
        }

        func holds(_ width: Int, _ height: Int) -> Bool { texture.width >= width && texture.height >= height }
    }

    struct Uniforms {
        var origin: SIMD2<UInt32>
        var rise: UInt32
        var depth, grain, moment: Float
        var words: UInt32
        var width: Float
        var surges: Bool
        var shore: Float = 0
    }

    func ride(_ host: WaveView.Host, _ rides: Bool) {
        if rides { riding.add(host) } else { riding.remove(host) }
        guard !riding.allObjects.isEmpty else { return rest() }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.frame, repeats: true) { _ in MainActor.assumeIsolated { WaveSea.shared.tick() } }
        timer.tolerance = Self.frame / 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func rest() {
        timer?.invalidate()
        timer = nil
        sheets = []
    }

    /// 停着的一张：单独画一次
    func still(_ host: WaveView.Host) {
        Task { [weak host] in
            try? await GPUWork.untilDrawn {
                guard let host, let size = host.size else { return }
                try await draw([host], on: Sheet(width: size.width, height: size.height))
            }
        }
    }

    private func tick() {
        #if os(iOS)
        // 退到后台后系统不让用显卡
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        clock += Self.frame
        let live = riding.allObjects
        guard !live.isEmpty else { return rest() }
        let hosts = live.filter { $0.size != nil }
        guard !hosts.isEmpty else { return }
        let width = hosts.map { $0.size!.width }.max()!, height = hosts.reduce(0) { $0 + $1.size!.height }
        if sheets.first?.holds(width, height) != true { sheets = (0..<3).map { _ in Sheet(width: width, height: height) } }
        // 三张都还在屏上：这一帧跳过
        guard let sheet = sheets.first(where: { !$0.surface.isInUse }) else { return }
        // 没画成的一帧不放上去，下一帧接着画
        Task { try? await draw(hosts, on: sheet) }
    }

    private func draw(_ hosts: [WaveView.Host], on sheet: Sheet) async throws {
        guard let pipeline = GrainGPU.shared.wave else { return }
        let commands = GrainGPU.shared.queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(sheet.texture, index: 0)
        var top = 0
        let placed = hosts.compactMap { host -> (host: WaveView.Host, part: CGRect)? in
            guard let wave = host.wave, let size = host.size else { return nil }
            defer { top += size.height }
            let deep = Int((host.depth(of: wave) * wave.grain).rounded()), words = host.words, padded = words + Array(repeating: .zero, count: GrainGPU.mostWords - words.count)
            var uniforms = Uniforms(
                origin: SIMD2(0, UInt32(top)), rise: UInt32(size.height - deep), depth: Float(CGFloat(deep) / wave.grain), grain: Float(wave.grain), moment: Float(wave.start + clock), words: UInt32(words.count), width: Float(CGFloat(size.width) / wave.grain), surges: wave.surges, shore: Float(wave.shore))
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBytes(padded, length: padded.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.setBytes(wave.ramp, length: wave.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
            encoder.dispatchThreads(MTLSize(width: size.width, height: size.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            let all = CGSize(width: sheet.texture.width, height: sheet.texture.height)
            return (host, CGRect(x: 0, y: CGFloat(top) / all.height, width: CGFloat(size.width) / all.width, height: CGFloat(size.height) / all.height))
        }
        encoder.endEncoding()
        try await commands.finish()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (host, part) in placed { host.show(sheet.surface, part) }
        CATransaction.commit()
    }
}

struct WaveView {
    let wave: Wave
    let ready: Bool
    let plays: Bool

    final class Host: LoopHost {
        private(set) var wave: Wave?
        private var plays = false, ready = false
        private let sheet = CALayer()

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            sheet.magnificationFilter = .nearest
            root.cornerCurve = .continuous
            root.masksToBounds = true
            root.addSublayer(sheet)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// 浪多高；卡更矮时就是卡高
        func depth(of wave: Wave) -> CGFloat { min(bounds.height, wave.depth) }

        /// 要画的那一块多高：涌上来的浪头会越过浪高，画到卡顶才不会切出一条直线；铺满底的越不过去，只画浪那一截
        private func canvas(of wave: Wave) -> CGFloat { wave.surges ? bounds.height : depth(of: wave) }

        /// 要画的那一块几个像素；还没排版是 nil
        var size: (width: Int, height: Int)? {
            guard let wave, bounds.width >= 1, bounds.height >= 1 else { return nil }
            return (Int((bounds.width * wave.grain).rounded()), Int((canvas(of: wave) * wave.grain).rounded()))
        }

        /// 浪够得着的几行字，按浪那一块的坐标：中心与半宽高
        var words: [SIMD4<Float>] {
            guard let wave else { return [] }
            let top = bounds.height - depth(of: wave)
            return wave.words.filter { $0.maxY > top - 40 }.suffix(GrainGPU.mostWords).map {
                SIMD4(Float($0.midX), Float($0.midY - top), Float($0.width / 2), Float($0.height / 2))
            }
        }

        func update(_ view: WaveView) {
            guard view.wave != wave || view.plays != plays || view.ready != ready else { return }
            (wave, plays, ready) = (view.wave, view.plays, view.ready)
            setNeedsLayout()
            ride()
        }

        func show(_ surface: IOSurface, _ part: CGRect) {
            sheet.contents = surface
            sheet.contentsRect = part
        }

        override func place() {
            guard let wave else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let canvas = canvas(of: wave)
            sheet.frame = CGRect(x: 0, y: bounds.height - canvas, width: bounds.width, height: canvas)
            root.cornerRadius = wave.radius
            CATransaction.commit()
            if !rides { WaveSea.shared.still(self) }
        }

        private var rides: Bool { plays && ready && seen }

        private func ride() {
            WaveSea.shared.ride(self, rides)
            if !rides { WaveSea.shared.still(self) }
        }

        #if os(iOS)
        private var seen: Bool { window != nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            ride()
        }
        #else
        /// 窗口被整个挡住时也停
        private var seen: Bool { window?.occlusionState.contains(.visible) == true }
        private var watching: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching.map(NotificationCenter.default.removeObserver)
            watching = window.map { window in
                NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.ride() }
                }
            }
            ride()
        }
        #endif
    }
}

#if os(iOS)
extension WaveView: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.update(self) }
}
#else
extension WaveView: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.update(self) }
}
#endif
