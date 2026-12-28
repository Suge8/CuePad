import MetalKit
import SwiftUI

/// 细颗粒的画法，全 App 一份：等你的卡底下的浪（`WaveSea`）、图标里那一道（`AgentGrain`、`StateSign`）。着色器第一次用时在运行时编（同 `DitherGPU`）。
@Observable final class GrainGPU {
    static let shared = GrainGPU()
    nonisolated static let mostWords = 8

    /// 图标里那道亮光扫一圈的各帧，拼成一张
    struct Mark: Hashable {
        let shape: GrainShape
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

    private struct MarkUniforms {
        var side, columns, frames: UInt32
        var scale, rough: Float
    }

    let device = MTLCreateSystemDefaultDevice()!
    @ObservationIgnored private(set) lazy var queue = device.makeCommandQueue()!
    @ObservationIgnored private lazy var library = Task { [device] in try! await device.makeLibrary(source: Self.shader, options: nil) }
    @ObservationIgnored private lazy var icon = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "mark")!) }
    /// 浪的那一条，编好之前是 nil（`warm`）
    private(set) var wave: MTLComputePipelineState?

    func warm() async {
        guard wave == nil else { return }
        let library = await library.value
        wave = try! await device.makeComputePipelineState(function: library.makeFunction(name: "wave")!)
    }

    /// 画好的图标，一列里同一家、同一种状态的共用
    private(set) var marks: [Mark: CGImage] = [:]

    func render(_ mark: Mark) async {
        let pipeline = await icon.value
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
        let side = mark.side, renderer = ImageRenderer(content: mark.shape.image.resizable().scaledToFit().foregroundStyle(.black).frame(width: CGFloat(side), height: CGFloat(side)))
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

struct Wave {
    uint2 origin;    // 画在共用的那张图里哪一块
    float depth;     // 浪多高（点），也就是这一块多高
    float grain;     // 一点几粒
    float moment;    // 秒
    uint words;
    float width;
    uint style;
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

static float speck(float2 cell) { return hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0; }

static float3 shade(constant float4 *ramp, float tone) {
    int step = int(tone);
    return unlab(mix(lab(ramp[step].rgb), lab(ramp[step + 1].rgb), fract(tone)));
}

// 一道浪的脊抬起多高（占浪高几成）：长短不一的几列波，快慢、方向各不同，叠起来形状一直在变，不是一张图在平移
static float ridge(float x, float t, float phase) {
    float lift = 0.105 * sin(x / 46.0 - t * 1.25 + phase) + 0.05 * sin(x / 25.0 + t * 0.9 + phase * 2.3) + 0.045 * sin(x / 88.0 - t * 0.55 - phase);
    return lift * (0.85 + 0.35 * sin(t * 0.7 + phase + x / 120.0));
}

// 贴着脊最浓，脊上面很快散进纸色，脊底下留着一片淡的
static float glow(float y, float ridge, float reach, float rest) {
    float off = (y - ridge) / reach;
    return off < 0.0 ? 1.0 + 0.95 * off : max(1.0 - 0.8 * off, rest);
}

kernel void wave(texture2d<float, access::write> out [[texture(0)]], constant Wave &w [[buffer(0)]], constant float4 *words [[buffer(1)]], constant float4 *ramp [[buffer(2)]],
                 uint2 gid [[thread_position_in_grid]]) {
    // 颗粒待在原地，动的是照在上面的光
    float2 cell = float2(gid), p = (cell + 0.5) / w.grain;
    if (w.style == 4) { cell = floor(p / 2.0); p = (cell + 0.5) * 2.0; }
    // 浪矮下来时，脊的粗细与散开的那一截收得慢些：按比例收就细成一条线
    float t = w.moment, fine = sqrt(w.depth / 150.0);
    float y = p.y + 9.0 * fine * (noise(p / 38.0 + float2(-t * 0.25, t * 0.12)) - 0.5);
    float back = 2.3 * glow(y, w.depth * (0.70 - ridge(p.x + 60.0, t * 0.8, 2.4)), 30.0 * fine, 0.45);
    float front = 3.8 * glow(y, w.depth * (0.85 - ridge(p.x, t, 0.0)), 27.0 * fine, 0.5);
    float tone = max(back, front);
    if (w.style == 1) {
        // 极光：一根根光从底下立起来，高矮此起彼伏
        float tall = 0.22 + 0.78 * smoothstep(0.25, 0.8, noise(float2(p.x / 42.0 - t * 0.22, t * 0.28)));
        float streak = 0.55 + 0.9 * noise(float2(p.x / 6.0 + t * 0.35, t * 0.5));
        float up = (w.depth - p.y) / (w.depth * tall);
        tone = 4.0 * exp(-1.9 * up * up) * mix(1.0, streak, saturate(up * 1.6));
    } else if (w.style == 2) {
        // 只画浪脊：三道细线各起各的
        tone = 0.0;
        for (int k = 0; k < 3; k++) {
            float at = w.depth * (0.80 - 0.17 * float(k)) - w.depth * 1.35 * ridge(p.x * 0.8 + float(k) * 37.0, t * (1.0 - 0.18 * float(k)), float(k) * 1.9);
            float off = abs(p.y - at);
            tone = max(tone, (4.0 - 0.75 * float(k)) * exp(-off * off / 3.4) + 1.1 * exp(-off / 5.0));
        }
    } else if (w.style == 3) {
        // 一个浪头从右下角涌上来，左边是空的
        float reach = smoothstep(0.30, 1.0, p.x / w.width + 0.10 * sin(t * 0.6));
        float crest = w.depth * (1.06 - 0.78 * reach - 1.1 * ridge(p.x, t, 0.0) * reach);
        float swell = w.depth * (1.06 - 0.52 * reach - 1.1 * ridge(p.x + 80.0, t * 0.8, 2.0) * reach);
        tone = max(2.4 * glow(p.y, crest, 13.0, 0.5), 3.9 * glow(p.y, swell, 12.0, 0.55)) * smoothstep(0.02, 0.22, reach);
    }

    float away = 1e3;
    for (uint k = 0; k < w.words; k++) away = join(away, box(p, words[k]));
    tone -= 3.1 * exp(-max(away, 0.0) / (15.0 * fine));

    tone += speck(cell) * (0.62 + 0.3 * smoothstep(0.0, 2.0, tone));
    // 最淡的一档往下是越来越透：卡垫的是纸还是霜都合得上
    out.write(float4(shade(ramp, clamp(tone - 1.0, 0.0, 2.9999)), 1.0) * saturate(tone), gid + w.origin);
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
    float tone = 2.8 - 1.7 * sweep * sweep * sweep + speck(floor(float2(at) / max(1.0, round(m.scale * 0.5)))) * m.rough;
    // 淡的那几档贴着底色（侧栏的底比纸暗，更近），细笔画会断成看不见的一截
    out[index] = uchar4(round(float4(shade(ramp, clamp(tone, 1.1, 2.9999)), 1.0) * float(stencil[at.y * m.side + at.x])));
}
"""#
}
