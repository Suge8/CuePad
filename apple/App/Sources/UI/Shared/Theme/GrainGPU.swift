import MetalKit
import SwiftUI

/// 细颗粒的画法，全 App 一份：等你的大卡底下那一道（`StateGrain`）、Agent 图标里那一道（`AgentGrain`）。着色器第一次用时在运行时编（同 `DitherGPU`）。
@Observable final class GrainGPU {
    static let shared = GrainGPU()
    nonisolated static let mostWords = 8

    /// 大卡上的一张
    struct Card: Hashable {
        enum Kernel: String {
            /// 会流的那道光：宽是卡的两倍，左右两半一样
            case stream
            /// 盖在上面的纸色，字的四周盖得实
            case clearing
        }

        let kernel: Kernel
        /// 卡有多少像素
        let width: Int
        let height: Int
        let scale: Float
        /// 每一行字：中心与半宽高（点）
        let words: [SIMD4<Float>]
        /// 从纸色到最浓，五档；盖的那张只有纸色
        let ramp: [SIMD4<Float>]
    }

    /// 图标里那道亮光扫一圈的各帧，拼成一张
    struct Mark: Hashable {
        let brand: BrandMark
        /// 见方几个像素
        let side: Int
        let scale: Float
        let ramp: [SIMD4<Float>]
        /// 几行几列，一行一行往下排；不动的只有一帧
        let rows: Int
        let columns: Int
        let rough: Bool
    }

    static func ramp(_ colors: [Color]) -> [SIMD4<Float>] {
        colors.map {
            let color = $0.resolve(in: EnvironmentValues())
            return SIMD4(color.red, color.green, color.blue, 1)
        }
    }

    private struct CardUniforms {
        var width, height, words: UInt32
        var scale: Float
    }

    private struct MarkUniforms {
        var side, columns, frames: UInt32
        var scale, rough: Float
    }

    private let device = MTLCreateSystemDefaultDevice()!
    @ObservationIgnored private lazy var queue = device.makeCommandQueue()!
    @ObservationIgnored private lazy var pipelines = Task { [device] in
        let library = try! await device.makeLibrary(source: Self.shader, options: nil)
        func pipeline(_ name: String) async -> MTLComputePipelineState { try! await device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        return (stream: await pipeline("stream"), clearing: await pipeline("clearing"), mark: await pipeline("mark"))
    }
    /// 画好的图标，一列里同一家、同一种状态的共用
    private(set) var marks: [Mark: CGImage] = [:]

    func render(_ card: Card) async -> CGImage {
        let pipelines = await pipelines.value, width = card.kernel == .stream ? card.width * 2 : card.width
        let words = card.words + Array(repeating: .zero, count: Self.mostWords - card.words.count)
        let sheet = device.makeBuffer(length: width * card.height * 4, options: .storageModeShared)!
        var uniforms = CardUniforms(width: UInt32(card.width), height: UInt32(card.height), words: UInt32(card.words.count), scale: card.scale)
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(card.kernel == .stream ? pipelines.stream : pipelines.clearing)
        encoder.setBytes(&uniforms, length: MemoryLayout<CardUniforms>.stride, index: 0)
        encoder.setBuffer(sheet, offset: 0, index: 1)
        encoder.setBytes(words, length: words.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.setBytes(card.ramp, length: card.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
        encoder.dispatchThreads(MTLSize(width: width, height: card.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        await commands.finish()
        return sheet.image(width: width, height: card.height)
    }

    func render(_ mark: Mark) async {
        let pipeline = await pipelines.value.mark
        guard marks[mark] == nil else { return }
        let width = mark.side * mark.columns, height = mark.side * mark.rows
        let stencil = Self.stencil(mark), sheet = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
        var uniforms = MarkUniforms(
            side: UInt32(mark.side), columns: UInt32(mark.columns), frames: UInt32(mark.columns * mark.rows), scale: mark.scale, rough: mark.rough ? 1.5 : 0.85)
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<MarkUniforms>.stride, index: 0)
        encoder.setBuffer(sheet, offset: 0, index: 1)
        encoder.setBuffer(device.makeBuffer(bytes: stencil, length: stencil.count)!, offset: 0, index: 2)
        encoder.setBytes(mark.ramp, length: mark.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        await commands.finish()
        marks[mark] = sheet.image(width: width, height: height)
    }

    /// 图标的形状：每个像素盖住几成
    private static func stencil(_ mark: Mark) -> [UInt8] {
        let side = mark.side, renderer = ImageRenderer(content: mark.brand.image.resizable().scaledToFit().foregroundStyle(.black).frame(width: CGFloat(side), height: CGFloat(side)))
        renderer.scale = 1
        var cover = [UInt8](repeating: 0, count: side * side)
        cover.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)!
                .draw(renderer.cgImage!, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return cover
    }

    private static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct Card {
    uint width, height, words;
    float scale;     // 一点几像素
};

static float hash(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

// 横向每 `turn` 格重复一次：那道光从右边流出去，接着从左边进来
static float noise(float2 p, float turn) {
    float2 i = floor(p), f = fract(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = fmod(i.x, turn), b = fmod(i.x + 1.0, turn);
    return mix(mix(hash(float2(a, i.y)), hash(float2(b, i.y)), f.x), mix(hash(float2(a, i.y + 1.0)), hash(float2(b, i.y + 1.0)), f.x), f.y);
}

static float drift(float2 p, float turn) {
    return (0.5 * noise(p, turn) + 0.2 * noise(p * 2.0 + float2(0, 7.3), turn * 2.0) + 0.08 * noise(p * 4.0 + float2(0, 3.1), turn * 4.0)) / 0.78 - 0.5;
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

// 一粒约半个点
static float speck(uint2 at, float scale) {
    float2 cell = floor(float2(at) / max(1.0, floor(scale * 0.5 + 0.5)));
    return hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0;
}

static float3 shade(constant float4 *ramp, float tone) {
    int step = int(tone);
    return unlab(mix(lab(ramp[step].rgb), lab(ramp[step + 1].rgb), fract(tone)));
}

kernel void stream(constant Card &c [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float4 *ramp [[buffer(3)]], uint2 gid [[thread_position_in_grid]]) {
    uint2 at = uint2(gid.x % c.width, gid.y);
    float2 size = float2(c.width, c.height) / c.scale, p = (float2(at) + 0.5) / c.scale;
    float turn = max(2.0, round(size.x / 95.0));
    float2 q = float2(p.x / size.x * turn, p.y / 95.0);
    float y = p.y + 30.0 * drift(q, turn);
    float along = p.x / size.x * 2.0 * M_PI_F, wave = 0.82 * sin(along - 2.7) + 0.18 * sin(along * 2.0 - 2.0);
    float off = (y - size.y * (0.87 - 0.19 * wave)) / (31.0 + 11.0 * wave);
    float tone = 3.7 * (1.0 - (off < 0.0 ? -0.95 : 0.52) * off);
    tone += speck(at, c.scale) * (0.62 + 0.3 * smoothstep(0.0, 2.0, tone));
    out[gid.y * c.width * 2 + gid.x] = uchar4(uchar3(round(shade(ramp, clamp(tone, 0.0, 3.9999)) * 255.0)), 255);
}

kernel void clearing(constant Card &c [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float4 *words [[buffer(2)]], constant float4 *paper [[buffer(3)]],
                     uint2 gid [[thread_position_in_grid]]) {
    float2 p = (float2(gid) + 0.5) / c.scale;
    float away = 1e3;
    for (uint k = 0; k < c.words; k++) away = join(away, box(p, words[k]));
    // 一粒粒地盖，不整片蒙一层半透的：浓的颜色透过薄薄一层纸色发灰
    float cover = smoothstep(0.35, 0.65, 1.2 * exp(-max(away, 0.0) / 15.0) + 0.45 * speck(gid + 311, c.scale));
    out[gid.y * c.width + gid.x] = uchar4(round(float4(paper[0].rgb, 1.0) * cover * 255.0));
}

struct Mark {
    uint side, columns, frames;
    float scale, rough;
};

kernel void mark(constant Mark &m [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant uchar *stencil [[buffer(2)]], constant float4 *ramp [[buffer(3)]],
                 uint2 gid [[thread_position_in_grid]]) {
    uint2 at = gid % m.side, sheet = gid / m.side;
    uint index = gid.y * m.side * m.columns + gid.x;
    float2 p = (float2(at) + 0.5) / float(m.side);
    // 从左下往右上扫；停着的那一帧，亮的在左上角
    float turn = float(sheet.y * m.columns + sheet.x) / float(m.frames), along = (p.x + 1.0 - p.y) * 0.5;
    float sweep = 0.5 + 0.5 * cos(2.0 * M_PI_F * (along * 0.62 - turn - 0.12));
    float tone = 2.8 - 2.5 * sweep * sweep * sweep + speck(at, m.scale) * m.rough;
    // 最淡的那档贴着页底色，图标的边会看不清
    out[index] = uchar4(round(float4(shade(ramp, clamp(tone, 0.5, 2.9999)), 1.0) * float(stencil[at.y * m.side + at.x])));
}
"""#
}
