import MetalKit
import SwiftUI

/// 细颗粒的画法，全 App 一份：等你的卡底下的浪（`WaveSea`）、图标里那一道（`AgentGrain`、`StateSign`）、停着的一道浪（`GrainHills`）、项目的颜色（`ProjectCoverImage`）。着色器第一次用时在运行时编（同 `SkyGPU`）。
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

    /// 停着的一道浪：浪尖沿着这几点走，底下实、越往里越浓，尖上散成一粒粒
    struct Hills: Hashable {
        let width, height: Int
        /// 一点几粒
        let grain: Float
        /// 往里多深浓到头（点）
        let deep: Float
        /// 从左到右：在哪、多高（点）
        let crest: [SIMD2<Float>]
        let ramp: [SIMD4<Float>]
        /// 画成几重山：最后一重的山脊是数，前两重矮下来
        var ridged = false
    }

    /// 项目的颜色铺成的一片：只有浓淡，颜色另查（`ProjectField`）
    struct Field: Hashable {
        let width, height: Int
        /// 一点几粒
        let grain: Float
        /// 形状
        let seed: Float
        /// 下沿散成细沙的那一截（点）
        let fade: Float

        init(_ project: UUID, size: CGSize, scale: CGFloat, fade: CGFloat = 0) {
            let grain = scale / GrainGPU.pixels(scale), id = project.uuid
            (width, height) = (max(1, Int((size.width * grain).rounded())), max(1, Int((size.height * grain).rounded())))
            let head = UInt32(id.0) << 24 | UInt32(id.1) << 16 | UInt32(id.2) << 8 | UInt32(id.3)
            (self.grain, seed, self.fade) = (Float(grain), Float(head % 9973) / 9973 * 40, Float(fade))
        }
    }

    private struct FieldUniforms {
        var width, height: UInt32
        var grain, seed, fade: Float
    }

    private struct HillsUniforms {
        var width, height, count: UInt32
        var grain, deep: Float
    }

    /// 一粒几个设备像素：三倍屏上两个，二倍屏上一个
    static func pixels(_ scale: CGFloat) -> CGFloat { max(1, (scale / 2).rounded()) }

    private struct MarkUniforms {
        var side, columns, frames: UInt32
        var scale, rough: Float
    }

    let device = MTLCreateSystemDefaultDevice()!
    @ObservationIgnored private(set) lazy var queue = device.makeCommandQueue()!
    @ObservationIgnored private lazy var library = Task { [device] in try! await device.makeLibrary(source: Self.shader, options: nil) }
    @ObservationIgnored private lazy var icon = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "mark")!) }
    @ObservationIgnored private lazy var hills = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "hills")!) }
    @ObservationIgnored private lazy var ridges = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "ridges")!) }
    @ObservationIgnored private lazy var field = Task { [device] in try! await device.makeComputePipelineState(function: library.value.makeFunction(name: "field")!) }
    /// 浪的那一条，编好之前是 nil（`warm`）
    private(set) var wave: MTLComputePipelineState?

    func warm() async {
        guard wave == nil else { return }
        let library = await library.value
        wave = try! await device.makeComputePipelineState(function: library.makeFunction(name: "wave")!)
    }

    /// 画好的图标，一列里同一家、同一种状态的共用
    @ObservationIgnored private(set) lazy var marks = GrainPrints<Mark> { [unowned self] in try await render($0) }

    private func render(_ mark: Mark) async throws -> CGImage {
        let pipeline = await icon.value
        let width = mark.side * mark.columns, height = mark.side * mark.rows
        let stencil = Self.stencil(mark), sheet = device.makeBuffer(length: width * height * 4, options: .storageModeShared)!
        var uniforms = MarkUniforms(
            side: UInt32(mark.side), columns: UInt32(mark.columns), frames: UInt32(mark.columns * mark.rows), scale: mark.scale, rough: mark.rough ? 1.5 : 0.85)
        try await queue.compute(pipeline, width: width, height: height) { encoder in
            encoder.setBytes(&uniforms, length: MemoryLayout<MarkUniforms>.stride, index: 0)
            encoder.setBuffer(sheet, offset: 0, index: 1)
            encoder.setBuffer(device.makeBuffer(bytes: stencil, length: stencil.count)!, offset: 0, index: 2)
            encoder.setBytes(mark.ramp, length: mark.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
        }
        return sheet.image(width: width, height: height)
    }

    func render(_ job: Hills) async throws -> CGImage {
        let pipeline = await (job.ridged ? ridges : hills).value
        let sheet = device.makeBuffer(length: job.width * job.height * 4, options: .storageModeShared)!
        var uniforms = HillsUniforms(width: UInt32(job.width), height: UInt32(job.height), count: UInt32(job.crest.count), grain: job.grain, deep: job.deep)
        try await queue.compute(pipeline, width: job.width, height: job.height) { encoder in
            encoder.setBytes(&uniforms, length: MemoryLayout<HillsUniforms>.stride, index: 0)
            encoder.setBuffer(sheet, offset: 0, index: 1)
            encoder.setBytes(job.crest, length: job.crest.count * MemoryLayout<SIMD2<Float>>.stride, index: 2)
            encoder.setBytes(job.ramp, length: job.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
        }
        return sheet.image(width: job.width, height: job.height)
    }

    /// 一粒一个字节，由上往下一行行排
    func render(_ job: Field) async throws -> Data {
        let pipeline = await field.value
        let sheet = device.makeBuffer(length: job.width * job.height, options: .storageModeShared)!
        var uniforms = FieldUniforms(width: UInt32(job.width), height: UInt32(job.height), grain: job.grain, seed: job.seed, fade: job.fade)
        try await queue.compute(pipeline, width: job.width, height: job.height) { encoder in
            encoder.setBytes(&uniforms, length: MemoryLayout<FieldUniforms>.stride, index: 0)
            encoder.setBuffer(sheet, offset: 0, index: 1)
        }
        return Data(bytes: sheet.contents(), count: sheet.length)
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

    /// `FolderGrain` 的接在它后面编：颗粒与颜色的算法只在这里
    static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct Wave {
    uint2 origin;    // 画在共用的那张图里哪一块
    uint rise;       // 浪的上头还留几粒：涌得最高时，散开的颗粒越过浪高
    float depth;     // 浪多高（点）
    float grain;     // 一点几粒
    float moment;    // 秒
    uint words;
    float width;
    bool surge;      // 从右下角涌上来的一个浪头，不铺满底
    float shore;     // 底下多高的一截散成细沙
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
    float2 cell = float2(gid) - float2(0, w.rise), p = (cell + 0.5) / w.grain;
    // 浪矮下来时，脊的粗细与散开的那一截收得慢些：按比例收就细成一条线
    float t = w.moment, fine = sqrt(w.depth / 150.0);
    float y = p.y + 9.0 * fine * (noise(p / 38.0 + float2(-t * 0.25, t * 0.12)) - 0.5);
    float lift = w.shore > 0.0 ? 0.23 : 0.0;
    float back = 2.3 * glow(y, w.depth * (0.70 - lift - ridge(p.x + 60.0, t * 0.8, 2.4)), 30.0 * fine, 0.45);
    float front = 3.8 * glow(y, w.depth * (0.85 - lift - ridge(p.x, t, 0.0)), 27.0 * fine, 0.5);
    float tone = max(back, front);
    if (w.surge) {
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
    if (w.shore > 0.0) {
        float up = (w.depth - p.y) / w.shore + 0.10 * sin(p.x / 40.0 + 1.0);
        tone -= 1.5 * pow(1.0 - saturate(up), 1.4);
        if (up < 1.0 && speck(cell + 71.0) * 0.5 + 0.5 >= pow(saturate(up), 0.9) * 1.04) tone = 0.0;
    }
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

struct Hills {
    uint width, height, count;
    float grain, deep;
};

static float crest(constant float2 *at, uint count, float x) {
    uint i = 0;
    while (i + 2 < count && x > at[i + 1].x) i++;
    return mix(at[i].y, at[i + 1].y, smoothstep(at[i].x, at[i + 1].x, x));
}

// 贴着浪尖往上几点里散掉
static float spray(float off) { return off < 0.0 ? exp(off / 3.4) : 1.0; }

kernel void hills(constant Hills &t [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float2 *at [[buffer(2)]], constant float4 *ramp [[buffer(3)]],
                 uint2 gid [[thread_position_in_grid]]) {
    float2 cell = float2(gid), p = (cell + 0.5) / t.grain;
    float high = crest(at, t.count, p.x), floor = float(t.height) / t.grain;
    // 前面一道实的，后面错开半步露出淡的一道
    float front = p.y - (floor - high), back = p.y - (floor - 0.9 * crest(at, t.count, p.x + 11.0));
    float cover = max(spray(front) * (front > 0.0 ? 1.0 : 0.62), spray(back) * (back > 0.0 ? 0.42 : 0.3) * min(1.0, high / 8.0));
    uint index = gid.y * t.width + gid.x;
    if ((high < 1.2 && front < 0.0) || cover < hash(cell + 5.3) * 0.98 + 0.02) { out[index] = uchar4(0); return; }
    float tone = (front > 0.0 ? 0.55 + min(1.0, front / t.deep) * 2.4 : 0.35) + speck(cell) * 0.55;
    out[index] = uchar4(round(float4(shade(ramp, clamp(tone, 0.0, 2.9999)), 1.0) * 255.0));
}

struct Field {
    uint width, height;
    float grain, seed, fade;
};

// 几团颜色化开：上面淡，给名字留着；越往下越浓
kernel void field(constant Field &f [[buffer(0)]], device uchar *out [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    float2 cell = float2(gid), p = (cell + 0.5) / f.grain, size = float2(f.width, f.height) / f.grain, q = p / max(size.x, size.y);
    float2 pull = float2(noise(q * 2.1 + f.seed), noise(q * 2.1 + f.seed + 9.0)) - 0.5;
    float2 pool = float2(noise(q * 1.7 + pull * 2.2 + f.seed + 3.0), noise(q * 1.5 + pull * 2.6 + f.seed + 17.0));
    float down = p.y / size.y;
    float tone = 2.5 * smoothstep(0.12, 1.15, down + (pool.x - 0.5) * 1.15) + 0.9 * (pool.y - 0.5) - 0.25 - 0.55 * (1.0 - smoothstep(0.10, 0.55, down)) + speck(cell) * 0.42;
    float up = f.fade > 0.0 ? (size.y - p.y) / f.fade + 0.10 * sin(p.x / (f.fade * 0.72) + 1.0) : 1.0;
    bool sand = up < 1.0 && speck(cell + 71.0) * 0.5 + 0.5 >= pow(saturate(up), 1.3) * 1.04;
    out[gid.y * f.width + gid.x] = sand ? 0 : uchar(1.0 + round(saturate(tone / 3.0) * 254.0));
}

// 左边来光，山脚化进雾里
kernel void ridges(constant Hills &t [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float2 *at [[buffer(2)]], constant float4 *ramp [[buffer(3)]],
                   uint2 gid [[thread_position_in_grid]]) {
    float2 cell = float2(gid), p = (cell + 0.5) / t.grain;
    float ground = float(t.height) / t.grain, tone = -1.0;
    for (int k = 0; k < 3; k++) {
        float share = k == 0 ? 1.0 : k == 1 ? 0.66 : 0.36, shift = k == 0 ? 0.0 : k == 1 ? 17.0 : -13.0, rough = 1.6 + 2.2 * float(k);
        // 山坡上的明暗随高低歪着走，不成一道道竖纹；前几重不高过真的那道
        float sway = 15.0 * (noise(p / 15.0 + 11.0 * float(k)) - 0.5) + 7.0 * (noise(p / 6.0 + 5.0 * float(k)) - 0.5);
        float h[2], face[2];
        for (int e = 0; e < 2; e++) {
            float x = p.x + (e == 0 ? -3.0 : 3.0), own = crest(at, t.count, x), c = k == 0 ? own : min(crest(at, t.count, x + shift), own * 1.12);
            float sx = x + sway;
            face[e] = crest(at, t.count, sx + shift) * share + 5.0 * noise(float2(sx / 11.0, 7.0 + 13.0 * float(k)));
            h[e] = c * share + min(1.0, c / 14.0) * rough * (2.0 * noise(float2(x / 9.0, 7.0 + 13.0 * float(k))) + noise(float2(x / 3.6, 3.0 + 9.0 * float(k))) - 1.5);
        }
        float top = (h[0] + h[1]) * 0.5, off = p.y - (ground - top);
        if (top < 1.2 || off < -9.0) continue;
        float down = saturate(off / max(top, 1.0));
        float cover = off < 0.0 ? 0.5 * exp(off / 2.2) : mix(1.0, 0.65, smoothstep(0.25, 1.0, down));
        if (cover < hash(cell + 5.3 + 17.0 * float(k)) * 0.98 + 0.02) continue;
        float lit = clamp((face[1] - face[0]) / 6.0, -0.9, 0.9);
        tone = 0.75 + 0.72 * float(k) - 0.85 * lit + 0.75 * exp(-max(off, 0.0) / (0.4 * t.deep)) - 0.9 * smoothstep(0.35, 1.0, down) + speck(cell) * 0.42;
    }
    out[gid.y * t.width + gid.x] = tone < -0.99 ? uchar4(0) : uchar4(round(float4(shade(ramp, clamp(tone, 0.0, 2.9999)), 1.0) * 255.0));
}
"""#
}
