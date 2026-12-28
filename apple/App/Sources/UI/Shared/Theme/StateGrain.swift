import CueStore
import MetalKit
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
            ramp: ([palette.paper] + palette.grain(shown.tone)).map {
                let color = $0.resolve(in: EnvironmentValues())
                return SIMD4(color.red, color.green, color.blue, 1)
            },
            moments: shown.status.look == .breath ? [0, 0.7] : [0])
    }
}

extension SessionShown {
    var tone: CueNow.Tone {
        switch status {
        case .asking: .asks
        case .unread, .awaitsReply: .reply
        case .failed, .delivery(.failed): .failed
        case .working, .cueAsking, .delivery: .moving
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

/// 着色器第一次用时在运行时编（同 `DitherGPU`）。
final class GrainGPU {
    static let shared = GrainGPU()
    nonisolated static let mostWords = 8

    struct Job: Hashable {
        let size: SIMD2<Float>
        let scale: Float
        /// 每一行字：中心与半宽高
        let words: [SIMD4<Float>]
        /// 从纸色到最浓，五档
        let ramp: [SIMD4<Float>]
        /// 漂到哪几刻，各画一张
        let moments: [Float]
    }

    private struct Uniforms {
        var size: SIMD2<Float>
        var scale, moment: Float
        var width, height, words: UInt32
    }

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private lazy var pipeline = Task { [device] in
        let library = try! await device.makeLibrary(source: Self.shader, options: nil)
        return try! await device.makeComputePipelineState(function: library.makeFunction(name: "grain")!)
    }

    func render(_ job: Job) async -> [CGImage] {
        let pipeline = await pipeline.value
        let width = Int((job.size.x * job.scale).rounded()), height = Int((job.size.y * job.scale).rounded())
        guard width > 0, height > 0 else { return [] }
        let words = job.words + Array(repeating: .zero, count: Self.mostWords - job.words.count)
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(words, length: words.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.setBytes(job.ramp, length: job.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
        let sheets = job.moments.map { moment in
            let sheet = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
            var uniforms = Uniforms(size: job.size, scale: job.scale, moment: moment, width: UInt32(width), height: UInt32(height), words: UInt32(job.words.count))
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(sheet, offset: 0, index: 1)
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            return sheet
        }
        encoder.endEncoding()
        await commands.finish()
        return sheets.map { $0.image(width: width, height: height) }
    }

    private static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct Job {
    float2 size;     // 卡的宽高（点）
    float scale;     // 一点几像素
    float moment;    // 漂到哪一刻
    uint width, height, words;
};

static float hash(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1.0), f.x), f.y);
}

static float drift(float2 p) {
    float share = 0.5, sum = 0.0;
    for (int k = 0; k < 3; k++) {
        sum += share * noise(p);
        p = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6)) * p + 7.3;
        share *= 0.4;
    }
    return sum / 0.78 - 0.5;
}

// 相邻两档颜色在 Oklab 里掺：在 sRGB 里掺，橙到红、黄绿到青绿的半道发灰
static float3 light(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static float3 ink(float3 c) { c = saturate(c); return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
static float3 lab(float3 c) {
    float3 m = float3x3(float3(0.4122, 0.2119, 0.0883), float3(0.5363, 0.6807, 0.2817), float3(0.0514, 0.1074, 0.6300)) * light(c);
    return float3x3(float3(0.2105, 1.9780, 0.0259), float3(0.7936, -2.4286, 0.7828), float3(-0.0041, 0.4506, -0.8087)) * pow(m, 1.0 / 3.0);
}
static float3 unlab(float3 c) {
    float3 m = float3x3(float3(1.0), float3(0.3963, -0.1056, -0.0895), float3(0.2158, -0.0639, -1.2915)) * c;
    return ink(float3x3(float3(4.0767, -1.2684, -0.0042), float3(-3.3077, 2.6098, -0.7034), float3(0.2310, -0.3413, 1.7076)) * (m * m * m));
}

static float box(float2 p, float4 word) {
    float2 q = abs(p - word.xy) - word.zw - float2(4, 1) + 12.0;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - 12.0;
}

static float join(float a, float b) {
    float h = saturate(0.5 + 0.5 * (b - a) / 26.0);
    return mix(b, a, h) - 26.0 * h * (1.0 - h);
}

kernel void grain(constant Job &j [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float4 *words [[buffer(2)]], constant float4 *ramp [[buffer(3)]],
                  uint2 gid [[thread_position_in_grid]]) {
    float2 p = (float2(gid) + 0.5) / j.scale;
    float2 q = p + 26.0 * float2(drift(p / 95.0 + float2(2.3, j.moment)), drift(p / 95.0 + float2(9.0 - j.moment, 6.3)));
    float x = q.x / j.size.x;
    float middle = j.size.y * (1.03 - 0.34 * smoothstep(0.1, 1.05, x) + 0.05 * sin(x * 6.0 + j.moment * 1.5 + 2.3));
    float off = (q.y - middle) / (30.0 + 26.0 * x);
    float tone = 3.7 * (1.0 - (off < 0.0 ? -0.95 : 0.8) * off);

    float away = 1e3;
    for (uint k = 0; k < j.words; k++) away = join(away, box(p, words[k]));
    tone -= 2.9 * exp(-max(away, 0.0) / 17.0);

    // 一粒约半个点
    float2 cell = floor(float2(gid) / max(1.0, floor(j.scale * 0.5 + 0.5)));
    float speck = hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0;
    tone = clamp(tone + speck * (0.62 + 0.3 * smoothstep(0.0, 2.0, tone)), 0.0, 3.9999);
    int step = int(tone);
    float3 color = unlab(mix(lab(ramp[step].rgb), lab(ramp[step + 1].rgb), fract(tone)));
    out[gid.y * j.width + gid.x] = uchar4(uchar3(round(color * 255.0)), 255);
}
"""#
}
