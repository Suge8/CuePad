import MetalKit
import SwiftUI

/// 一片天，画成细颗粒：颜色连续，每一粒在附近随机取一处。全 App 的天都从这里画（Cue 页、宽屏窗口、待办那一列、空看板），小组件的由 `widgetArtIfAsked` 用同一个着色器烘好。
struct SkyImage: View {
    let asset: String
    let placement: CGRect
    let size: CGSize
    /// 地平线（云面）离上沿多远：以下的颗粒散得开
    let horizon: CGFloat
    /// 上沿、下沿各有多宽的一截散成细沙
    var fade: (top: CGFloat, bottom: CGFloat) = (0, 0)
    /// 糊开的那一份：没有颗粒，明暗与浓淡照 `Palette.haze` 收过
    var haze: SIMD3<Float>?
    /// 画好的那一份，与一粒多大（点）
    var onDraw: (CGImage, CGFloat) -> Void = { _, _ in }
    @Environment(\.displayScale) private var scale
    @State private var image: CGImage?
    @State private var drawn: SkyGPU.Job?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(haze == nil ? .none : .medium)
                    .frame(width: CGFloat(job.width) * cell / scale, height: CGFloat(job.height) * cell / scale)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .debugSettling(drawn != job)
        // 气泡量出高、云跟着挪，同一帧里会接连变几次
        .task(latest: job) { [job, cell, scale] in
            if image != nil { do { try await Task.sleep(for: .milliseconds(120)) } catch { return } }
            guard let rendered = try? await SkyGPU.shared.render(job), !Task.isCancelled else { return }
            withAnimation(Motion.fade) { image = rendered }
            drawn = job
            onDraw(rendered, cell / scale)
        }
    }

    /// 一粒、或糊开的那份一格，几个设备像素
    private func cell(at scale: CGFloat) -> CGFloat { haze == nil ? SkyGPU.grain(scale) : SkyGPU.hazeCell * scale }

    private var cell: CGFloat { cell(at: scale) }

    private var job: SkyGPU.Job { job(scale) }

    func job(_ scale: CGFloat) -> SkyGPU.Job {
        let cell = self.cell(at: scale)
        let px = { (v: CGFloat) in Float(v * scale) }
        let cells = { (v: CGFloat) in UInt32(max(1, (v * scale / cell).rounded(.up))) }
        return SkyGPU.Job(
            asset: asset, width: cells(size.width), height: cells(size.height),
            origin: SIMD2(px(placement.minX), px(placement.minY)), extent: SIMD2(px(placement.width), px(placement.height)),
            cell: Float(cell), horizon: px(horizon), fade: SIMD2(px(fade.top), px(fade.bottom)), haze: haze.map { .init(tone: $0) })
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

/// 显卡那一份，全 App 共用：着色器第一次用时在运行时编（项目不装 Metal 编译工具链）。
/// 清的与糊开的那份常常同时要：编着色器、读原图各只做一次，后来的等先来的那一次。原图（带 mip 约 8 MB）谁在画谁拿着，画完就放：换时段、换外观、换大小才重画。
final class SkyGPU {
    static let shared = SkyGPU()
    /// 糊开的那份一格多大（点）
    static let hazeCell: CGFloat = 16

    /// 一粒几个设备像素。二倍屏上也是两个：窗口那张天按整块屏幕的大小画，一粒一个像素的话 5K 屏上要占六十兆
    static func grain(_ scale: CGFloat) -> CGFloat { min(2, max(1, scale.rounded())) }

    struct Job: Hashable {
        let asset: String
        let width: UInt32
        let height: UInt32
        let origin: SIMD2<Float>
        let extent: SIMD2<Float>
        let cell: Float
        /// 以下几样都从上沿数，设备像素
        var horizon: Float = 0
        var fade: SIMD2<Float> = .zero
        var haze: Haze?

        struct Haze: Hashable {
            /// `Palette.haze`
            let tone: SIMD3<Float>
            /// 糊多开：高斯的 σ 是它的 1.7 倍，按原图的像素
            var step: Float = 8
        }
    }

    private struct Uniforms {
        var origin, extent, texel, fade: SIMD2<Float>
        var haze: SIMD3<Float>
        var width, height: UInt32
        var cell, horizon, step: Float
    }

    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var queue = device.makeCommandQueue()!
    private lazy var library = Task { [device] in try! await device.makeLibrary(source: Self.shader, options: nil) }
    private lazy var haze = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "haze")!) }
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
        let pipeline = await (job.haze == nil ? grain : haze).value
        let source = source(job.asset)
        await source.loading.value
        let texture = source.texture!
        let width = Int(job.width), height = Int(job.height)
        let out = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
        var uniforms = Uniforms(
            origin: job.origin, extent: job.extent, texel: SIMD2(1 / Float(texture.width), 1 / Float(texture.height)), fade: job.fade, haze: job.haze?.tone ?? .zero,
            width: job.width, height: job.height, cell: job.cell, horizon: job.horizon, step: job.haze?.step ?? 0)
        try await queue.compute(pipeline, width: width, height: height) { encoder in
            encoder.setTexture(texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(out, offset: 0, index: 1)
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
    float2 fade;     // 上沿、下沿散开的那一截（像素）
    float3 haze;     // 糊开的那份明度收在哪一段、留几成浓
    uint width, height;  // 出图多少粒（一粒一像素）
    float cell;          // 一粒（设备像素）
    float horizon;       // 地平线（像素）
    float step;          // 糊开的那份每隔几个原图像素取一处
};

static float3 light(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static float3 ink(float3 c) { return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }

// 先略提一点浓：取散了的颜色比原图灰一点
static float3 rich(float3 c) { return mix(float3(dot(c, float3(0.2126, 0.7152, 0.0722))), c, 1.12); }

// 明度按比例收进 x 到 y 那一段，颜色留 z 成浓，色相不变
static float3 tame(float3 c, float3 haze) {
    float3 m = float3x3(float3(0.4122, 0.2119, 0.0883), float3(0.5363, 0.6807, 0.2817), float3(0.0514, 0.1074, 0.6300)) * c;
    float3 lab = float3x3(float3(0.2105, 1.9780, 0.0259), float3(0.7936, -2.4286, 0.7828), float3(-0.0041, 0.4506, -0.8087)) * pow(m, 1.0 / 3.0);
    lab = float3(mix(haze.x, haze.y, saturate(lab.x)), lab.yz * haze.z);
    m = float3x3(float3(1.0), float3(0.3963, -0.1056, -0.0895), float3(0.2158, -0.0639, -1.2915)) * lab;
    return saturate(float3x3(float3(4.0767, -1.2684, -0.0042), float3(-3.3077, 2.6098, -0.7034), float3(0.2310, -0.3413, 1.7076)) * (m * m * m));
}

kernel void haze(texture2d<float> src [[texture(0)]], constant Job &j [[buffer(0)]], device uchar4 *out [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= j.width || gid.y >= j.height) return;
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = ((float2(gid) + 0.5) * j.cell - j.origin) / j.extent;
    // 高斯：每隔一步取一处，那一处先由 mip 平均过
    float3 sum = 0;
    float all = 0;
    for (int y = -4; y <= 4; y++)
        for (int x = -4; x <= 4; x++) {
            float share = exp(-float(x * x + y * y) / 6.0);
            sum += share * light(saturate(rich(src.sample(s, uv + float2(x, y) * j.texel * j.step, level(log2(j.step))).rgb)));
            all += share;
        }
    out[gid.y * j.width + gid.x] = uchar4(uchar3(round(saturate(ink(tame(sum / all, j.haze))) * 255.0)), 255);
}

static float hash(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float speck(float2 cell) { return hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0; }

// 离散开的那条边几成远（0 是边上，1 起全实）：起点沿横向一条缓的起伏错开，上沿不成一条直线
static bool sand(float off, float fade, float x, float2 cell) {
    float up = off / fade + 0.10 * sin(x / (fade * 0.72) + 1.0) + 0.05 * sin(x / (fade * 0.30));
    return up < 1.0 && speck(cell + 71.0) * 0.5 + 0.5 >= pow(saturate(up), 1.3) * 1.04;
}

// 同等你的卡（GrainGPU）一种颗粒：明暗随机抖一点，云上散得更开
kernel void grain(texture2d<float> src [[texture(0)]], constant Job &j [[buffer(0)]], device uchar4 *out [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= j.width || gid.y >= j.height) return;
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    uint index = gid.y * j.width + gid.x;
    float2 cell = float2(gid), at = (cell + 0.5) * j.cell;
    float height = float(j.height) * j.cell;
    if ((j.fade.x > 0 && sand(at.y, j.fade.x, at.x, cell)) || (j.fade.y > 0 && sand(height - at.y, j.fade.y, at.x, cell))) { out[index] = uchar4(0); return; }
    float deep = saturate((at.y - j.horizon) / (0.12 * height) + 0.5);
    float2 off = float2(speck(cell + 113.0), speck(cell + 211.0)) * (2.0 + 4.5 * deep) * j.cell, uv = (at + off - j.origin) / j.extent;
    // 临近图的下沿取越来越粗的一级：出了下沿只剩一片匀的颜色，边上那一行的起伏不往下拉成竖纹
    float3 c = rich(src.sample(s, uv, level(clamp((uv.y - 0.98) * 150.0, 0.0, 7.0))).rgb) + speck(cell) * (0.043 + 0.055 * deep);
    out[index] = uchar4(uchar3(round(saturate(c) * 255.0)), 255);
}
"""#
}
