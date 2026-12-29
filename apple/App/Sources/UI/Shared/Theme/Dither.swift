import CueStore
import MetalKit
import OSLog
import SwiftUI

struct DitherImage: View {
    let asset: String
    let placement: CGRect
    let size: CGSize
    var fade: CGFloat = 0
    /// 糊开的那一份：不抖成网点，画那片网点糊开以后的颜色，明暗与浓淡照 `Palette.haze` 收过
    var haze: SIMD3<Float>?
    /// 云面离上沿多远：网点贴着它最实，越往高处越匀（着色器里的 `calm`）。没给的整片都实
    var clouds: CGFloat?
    /// 给了地平线离上沿多远的，不抖成网点、画成细颗粒（`GrainSky`）：颜色连续，每一粒在附近随机取一处，地平线以下散得开；`fade` 是下沿散成细沙的那一截
    var horizon: CGFloat?
    /// 画好的那一份，一格一像素
    var onDraw: (CGImage) -> Void = { _ in }
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    @State private var drawn: DitherGPU.Job?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(haze == nil ? .none : .medium)
                    .frame(width: CGFloat(job.width) * cellPx / scale, height: CGFloat(job.height) * cellPx / scale)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .debugSettling(drawn != job)
        // 换一份就换一个视图起任务，不用 task(id:)：它靠 onChange，同一帧里变两次（气泡量出高、云跟着挪）第二次被丢掉，停在旧的一份上
        .background {
            Color.clear.task { [job] in
                if image != nil { do { try await Task.sleep(for: .milliseconds(120)) } catch { return } }
                guard let rendered = try? await DitherGPU.shared.render(job), !Task.isCancelled else { return }
                withAnimation(Motion.fade) { image = rendered }
                drawn = job
                onDraw(rendered)
            }
            .id(job)
        }
    }

    private var cellPx: CGFloat { horizon != nil ? GrainGPU.pixels(scale) : DitherGPU.cell * max(1, scale.rounded()) * (haze == nil ? 1 : DitherGPU.hazeCells) }

    private var job: DitherGPU.Job {
        let px = { (v: CGFloat) in Float(v * scale) }
        let cells = { (v: CGFloat) in UInt32(max(1, (v * scale / cellPx).rounded(.up))) }
        return DitherGPU.Job(
            asset: asset, width: cells(size.width), height: cells(size.height),
            origin: SIMD2(px(placement.minX), px(placement.minY)), extent: SIMD2(px(placement.width), px(placement.height)),
            cell: Float(cellPx), fade: px(fade), calm: clouds.map { SIMD2(px($0 - Self.high), px($0 - Self.low)) } ?? DitherGPU.Job.crisp, haze: haze.map { .init(tone: $0) },
            horizon: horizon.map(px))
    }

    /// 云面以上多高起网点开始匀开、到多高匀到头
    private static let (low, high): (CGFloat, CGFloat) = (60, 420)
}

extension Halftone {
    static func cell(scale: CGFloat) -> CGFloat { DitherGPU.cell * 2 / scale }
}

enum GPUWork {
    private static let log = Logger(subsystem: AppIdentity.id, category: "gpu")

    /// iOS 退到后台后系统不让用显卡：交上去的报错，什么都没画
    static var allowed: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState != .background
        #else
        true
        #endif
    }

    /// 画到画成为止：没画成的等能用显卡了再画，不把空图当成画好的交出去。只在等的时候被取消才抛出。
    static func untilDrawn(_ draw: () async throws -> Void) async throws {
        while true {
            do { return try await draw() } catch { log.error("显卡没画成：\(error, privacy: .public)") }
            repeat { try await Task.sleep(for: .milliseconds(500)) } while !allowed
        }
    }
}

extension MTLCommandBuffer {
    /// 交给显卡，等它画完；没画成时抛出
    func finish() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            addCompletedHandler { @Sendable commands in done.resume(with: commands.error.map(Result.failure) ?? .success(())) }
            commit()
        }
    }
}

extension MTLBuffer {
    /// 着色器写好的一张 RGBA
    func image(width: Int, height: Int) -> CGImage {
        CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes: contents(), count: length) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

/// 显卡那一份，全 App 共用：着色器第一次用时在运行时编（同 `FigureGPU`，项目不装 Metal 编译工具链）。
/// 网点与糊开的那份常常同时要：编着色器、读原图各只做一次，后来的等先来的那一次。原图（带 mip 约 8 MB）谁在画谁拿着，画完就放：换时段、换外观、换大小才重画。
final class DitherGPU {
    static let shared = DitherGPU()
    static let cell: CGFloat = 2
    /// 糊开的那份几格合一个像素
    static let hazeCells: CGFloat = 8

    struct Job: Hashable {
        let asset: String
        let width: UInt32
        let height: UInt32
        let origin: SIMD2<Float>
        let extent: SIMD2<Float>
        let cell: Float
        let fade: Float
        /// 网点从哪儿起变实、到哪儿全实（设备像素，从上沿数）
        var calm = crisp
        var haze: Haze?
        /// 细颗粒那一种的地平线（设备像素，从上沿数）
        var horizon: Float?

        struct Haze: Hashable {
            /// `Palette.haze`
            let tone: SIMD3<Float>
            /// 糊多开：高斯的 σ 是它的 1.7 倍，按原图的像素
            var step: Float = 8
        }

        static let crisp = SIMD2<Float>(-2, -1)
    }

    private struct Uniforms {
        var origin, extent, texel, calm: SIMD2<Float>
        var haze: SIMD3<Float>
        var width, height: UInt32
        var cell, fade: Float
        var step: Float
        var horizon: Float
    }

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private lazy var library = Task { [device] in try! await device.makeLibrary(source: Self.shader, options: nil) }
    private lazy var dither = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "dither")!) }
    private lazy var grain = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "grain")!) }
    private weak var loaded: Source?

    /// 一张原图
    private final class Source {
        let asset: String
        private(set) var texture: MTLTexture!
        private(set) var loading: Task<Void, Never>!

        init(_ asset: String, on device: MTLDevice) {
            self.asset = asset
            loading = Task {
                texture = try! await MTKTextureLoader(device: device).newTexture(name: asset, scaleFactor: 1, bundle: nil, options: [.SRGB: false, .generateMipmaps: true])
            }
        }
    }

    func render(_ job: Job) async throws -> CGImage {
        let pipeline = await (job.horizon == nil ? dither : grain).value
        let source = source(job.asset)
        await source.loading.value
        let texture = source.texture!
        let width = Int(job.width), height = Int(job.height)
        let out = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
        var uniforms = Uniforms(
            origin: job.origin, extent: job.extent, texel: SIMD2(1 / Float(texture.width), 1 / Float(texture.height)), calm: job.calm, haze: job.haze?.tone ?? .zero,
            width: job.width, height: job.height, cell: job.cell, fade: job.fade, step: job.haze?.step ?? 0, horizon: job.horizon ?? 0)
        try await GPUWork.untilDrawn {
            let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(out, offset: 0, index: 1)
            encoder.setBytes(Halftone.table, length: Halftone.table.count * MemoryLayout<Float>.stride, index: 2)
            encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
            try await commands.finish()
        }
        return out.image(width: width, height: height)
    }

    private func source(_ asset: String) -> Source {
        let source = loaded.flatMap { $0.asset == asset ? $0 : nil } ?? Source(asset, on: device)
        loaded = source
        return source
    }

    private static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct Job {
    float2 origin;   // 图左上角（像素）
    float2 extent;   // 图的宽高（像素）
    float2 texel;    // 原图一个像素在 uv 里的大小
    float2 calm;     // 网点从哪儿起变实、到哪儿全实（设备像素）
    float3 haze;     // 糊开的那份明度收在哪一段、留几成浓
    uint width, height;  // 出图多少格（一格一像素）
    float cell, fade;    // 一格、上沿散开那一截（设备像素）
    float step;          // 糊开的那份每隔几个原图像素取一处；0 是不糊
    float horizon;       // 细颗粒那一种的地平线（设备像素）
};

// 先略提饱和与对比：每通道只剩四级，抖完的颜色比原图灰一点
static float3 tone(float3 c) { return saturate((mix(float3(dot(c, float3(0.2126, 0.7152, 0.0722))), c, 1.1) - 0.5) * 1.05 + 0.5); }

static float3 light(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static float3 ink(float3 c) { return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }

// 明度按比例收进 x 到 y 那一段，颜色留 z 成浓，色相不变
static float3 tame(float3 c, float3 haze) {
    float3 m = float3x3(float3(0.4122, 0.2119, 0.0883), float3(0.5363, 0.6807, 0.2817), float3(0.0514, 0.1074, 0.6300)) * c;
    float3 lab = float3x3(float3(0.2105, 1.9780, 0.0259), float3(0.7936, -2.4286, 0.7828), float3(-0.0041, 0.4506, -0.8087)) * pow(m, 1.0 / 3.0);
    lab = float3(mix(haze.x, haze.y, saturate(lab.x)), lab.yz * haze.z);
    m = float3x3(float3(1.0), float3(0.3963, -0.1056, -0.0895), float3(0.2158, -0.0639, -1.2915)) * lab;
    return saturate(float3x3(float3(4.0767, -1.2684, -0.0042), float3(-3.3077, 2.6098, -0.7034), float3(0.2310, -0.3413, 1.7076)) * (m * m * m));
}

// 抖成网点以后那一小片有多亮：相邻两级各占几成，按光算
static float3 dotted(float3 c) { return mix(light(floor(c * 3.0) / 3.0), light(min(floor(c * 3.0) + 1.0, 3.0) / 3.0), fract(c * 3.0)); }

kernel void dither(texture2d<float> src [[texture(0)]], constant Job &j [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float *halftone [[buffer(2)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= j.width || gid.y >= j.height) return;
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float t = halftone[(gid.y & 7) * 8 + (gid.x & 7)];
    uint index = gid.y * j.width + gid.x;
    float2 at = (float2(gid) + 0.5) * j.cell;
    // 上沿散开：不按抖动表取舍（同一行的阈值等距，最先冒出来的是一行等距的点，远看一条横线），按每格的随机数；
    // 起点随横向一条缓的起伏上下错开（上沿不成一整行），疏密按平方长（稀的那截拉长），远看是云雾升起
    if (at.y < j.fade) {
        float fx = float(gid.x) / 23.0, i = floor(fx), f = fract(fx);
        float wave = mix(fract(sin(i * 91.7) * 43758.5), fract(sin((i + 1.0) * 91.7) * 43758.5), f * f * (3.0 - 2.0 * f));
        float r = saturate((at.y / j.fade - 0.35 * wave) / 0.65);
        if (fract(sin(dot(float2(gid), float2(12.9898, 78.233))) * 43758.5453) >= r * r) { out[index] = uchar4(0); return; }
    }
    float2 uv = (at - j.origin) / j.extent;
    if (j.step > 0) {
        // 高斯：每隔一步取一处，那一处先由 mip 平均过
        float3 sum = 0;
        float all = 0;
        for (int y = -4; y <= 4; y++)
            for (int x = -4; x <= 4; x++) {
                float share = exp(-float(x * x + y * y) / 6.0);
                sum += share * dotted(tone(src.sample(s, uv + float2(x, y) * j.texel * j.step, level(log2(j.step))).rgb));
                all += share;
            }
        out[index] = uchar4(uchar3(round(saturate(ink(tame(sum / all, j.haze))) * 255.0)), 255);
        return;
    }
    // 九点取平均压掉原图的压缩块；临近下沿起改取越来越粗的一级 mip，出了下沿一小截就只剩一片匀的颜色：边上那一行的起伏不往下拉成竖纹
    float lod = clamp((uv.y - 0.98) * 150.0, 0.0, 7.0);
    float3 c = 0;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++)
            c += src.sample(s, uv + float2(x, y) * j.texel * 1.5, level(lod)).rgb;
    // 高处的点往那一小片的平均亮度收：天的颜色不变，点与点差得少，写在上面的小字不跟点打架
    float3 seen = tone(c / 9.0), dots = floor(seen * 3.0 + t) / 3.0;
    float3 o = ink(mix(dotted(seen), light(dots), mix(0.35, 1.0, smoothstep(j.calm.x, j.calm.y, at.y))));
    out[index] = uchar4(uchar3(round(saturate(o) * 255.0)), 255);
}

static float hash(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float speck(float2 cell) { return hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0; }

// 细颗粒，同等你的卡（GrainGPU）：颜色连续，每一粒在附近随机取一处、明暗随机抖一点，云上散得更开
kernel void grain(texture2d<float> src [[texture(0)]], constant Job &j [[buffer(0)]], device uchar4 *out [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= j.width || gid.y >= j.height) return;
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    uint index = gid.y * j.width + gid.x;
    float2 cell = float2(gid), at = (cell + 0.5) * j.cell;
    float height = float(j.height) * j.cell;
    if (j.fade > 0) {
        float up = (height - at.y) / j.fade + 0.10 * sin(at.x / (j.fade * 0.72) + 1.0) + 0.05 * sin(at.x / (j.fade * 0.30));
        if (up < 1.0 && speck(cell + 71.0) * 0.5 + 0.5 >= pow(saturate(up), 1.3) * 1.04) { out[index] = uchar4(0); return; }
    }
    float deep = saturate((at.y - j.horizon) / (0.12 * height) + 0.5);
    float2 off = float2(speck(cell + 113.0), speck(cell + 211.0)) * (2.0 + 4.5 * deep) * j.cell;
    float3 c = src.sample(s, (at + off - j.origin) / j.extent).rgb;
    float l = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = l + (c - l) * 1.12 + speck(cell) * (0.043 + 0.055 * deep);
    out[index] = uchar4(uchar3(round(saturate(c) * 255.0)), 255);
}
"""#
}
