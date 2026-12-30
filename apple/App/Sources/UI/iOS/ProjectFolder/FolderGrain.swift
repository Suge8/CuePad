#if os(iOS)
import MetalKit
import SwiftUI

/// 项目文件夹那几样的细颗粒：头一回等的那只文件夹由沙子聚成（`GatheringFolder`），一列里的小图标（`FileGlyph`）。颗粒与颜色的算法接着 `GrainGPU` 那份往下写。
enum FolderGrain {
    static let gather = pipeline("gather")
    private static let glyph = pipeline("glyph")
    private static let library = Task { try! await GrainGPU.shared.device.makeLibrary(source: shader, options: nil) }

    private static func pipeline(_ name: String) -> Task<MTLComputePipelineState, Never> {
        Task { try! await GrainGPU.shared.device.makeComputePipelineState(function: library.value.makeFunction(name: name)!) }
    }

    /// 沙子聚成的文件夹此刻的一帧，一粒一个像素
    struct Gather {
        /// 一点几粒
        var grain: Float
        /// 文件夹多宽（点）
        var wide: Float
        /// 第几秒的样子
        var moment: Float
        /// 聚拢几成、张开几成
        var gather, open: Float
        var dark: UInt32
    }

    struct Glyph: Hashable {
        let art: FileGlyph.Art
        /// 见方几个像素、一粒几个像素
        let side, cell: Int
        let ramp: [SIMD4<Float>]
        let dark: Bool
    }

    private struct GlyphUniforms {
        var side, cell: UInt32
        var art: Int32
        var dark: UInt32
    }

    static let glyphs = GrainPrints<Glyph> { job in
        let pipeline = await glyph.value, sheet = GrainGPU.shared.device.makeBuffer(length: job.side * job.side * 4, options: .storageModeShared)!
        var uniforms = GlyphUniforms(side: UInt32(job.side), cell: UInt32(job.cell), art: job.art.rawValue, dark: job.dark ? 1 : 0)
        try await GrainGPU.shared.queue.compute(pipeline, width: job.side, height: job.side) { encoder in
            encoder.setBytes(&uniforms, length: MemoryLayout<GlyphUniforms>.stride, index: 0)
            encoder.setBuffer(sheet, offset: 0, index: 1)
            encoder.setBytes(job.ramp, length: job.ramp.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        }
        return sheet.image(width: job.side, height: job.side)
    }

    private static let shader = GrainGPU.shader + #"""
static float2 turn(float2 p, float a) { float s = sin(a), c = cos(a); return float2(c * p.x - s * p.y, s * p.x + c * p.y); }

// 连续圆角的方块，与边的距离，里面是负的
static float slab(float2 p, float2 center, float2 reach, float r) {
    float2 q = abs(p - center) - reach + r, o = max(q, 0.0);
    return pow(pow(o.x, 2.5) + pow(o.y, 2.5), 0.4) + min(max(q.x, q.y), 0.0) - r;
}

static float rod(float2 p, float2 a, float2 b) { return length(p - a - (b - a) * saturate(dot(p - a, b - a) / dot(b - a, b - a))); }
static float cover(float d, float sharp) { return saturate(0.5 - d * sharp); }
static float4 solid(float3 color, float a) { return float4(color * a, a); }
static float4 over(float4 top, float4 under) { return top + under * (1.0 - top.a); }

// 多亮（0 到 1）落在四档颜色的哪儿，再抖一抖
static float3 lit(constant float4 *ramp, bool dark, float bright, float2 cell, float rough) {
    return shade(ramp, clamp(saturate(dark ? bright : 1.0 - bright) * 3.0 + speck(cell) * rough, 0.0, 2.9999));
}

// 后片连着耳朵：上沿左边高，过了耳朵缓缓落到肩上
static float rear(float2 p, float w, float h, float ear, float drop, float r) {
    float t = saturate((p.x - ear) / (drop * 2.1)), top = drop * t * t * t * (t * (t * 6.0 - 15.0) + 10.0), side = min(p.x, w - p.x);
    if (side < r) top += r - pow(max(pow(r, 2.5) - pow(r - max(side, 0.0), 2.5), 0.0), 0.4);
    return max(slab(p, float2(w * 0.5, -h * 0.5), float2(w * 0.5, h * 1.5), r), top - p.y);
}

struct Gather {
    float grain, wide, moment, gather, open;
    uint dark;
};

// 里面的一张纸，底边收在前片后面
static float sheet(float2 p, float top, float wide, float lean, float shift) {
    float2 foot = float2(66.0 + shift, 92.0), q = turn(p - foot, -lean) + foot;
    return slab(q, float2(foot.x, (top + 92.0) * 0.5), float2(wide, 92.0 - top) * 0.5, 9.0);
}

// 文件夹，画在 132 × 104 的格子里：一束光从左上照下来，前片里压着一道浪；张开时前片往前倒，纸升起来
static float4 folder(float2 p, float2 cell, constant Gather &g, constant float4 *ramp, float sharp) {
    bool dark = g.dark;
    float high = 63.0 * (1.0 - 0.26 * g.open), down = (p.y - 104.0 + high) / high, wider = 1.0 + 0.12 * g.open * (1.0 - saturate(down));
    float front = slab(float2((p.x - 66.0) / wider + 66.0, p.y), float2(66.0, 104.0 - high * 0.5), float2(66.0, high * 0.5), 17.0);
    float back = rear(p, 132.0, 101.0, 42.0, 13.0, 17.0);
    float4 o = solid(lit(ramp, dark, 0.55 - 0.25 * p.y / 104.0 - 0.10 * p.x / 132.0 + 0.35 * exp(-max(-back, 0.0) / 1.3), cell, 0.45), cover(back, sharp));

    float sheets[3] = {
        sheet(p, 8.0 - 35.0 * g.open, 100.0, 0.05 + 0.05 * g.open, 4.0 + 5.0 * g.open),
        sheet(p, 17.0 - 25.0 * g.open, 110.0, -0.024 - 0.03 * g.open, -2.0 - 4.0 * g.open),
        sheet(p, 27.0 - 17.0 * g.open, 114.0, 0.012, 1.0),
    }, tints[3] = { 0.40, 0.18, 0.03 }, behind = back;
    float3 white = dark ? mix(ramp[3].rgb, 1.0, 0.4) : float3(1.0);
    for (int i = 0; i < 3; i++) {
        o = over(solid(lit(ramp, dark, 0.30, cell, 0.4), 0.34 * exp(-max(sheets[i], 0.0) / 3.0) * cover(behind, sharp)), o);
        float tint = saturate(tints[i] + 0.62 * exp(-max(front, 0.0) / 9.0) + speck(cell) * 0.26);
        o = over(solid(mix(white, lit(ramp, dark, dark ? 0.55 : 0.74, cell, 0.5), tint), cover(sheets[i], sharp)), o);
        behind = i == 0 ? min(back, sheets[0]) : min(behind, sheets[i]);
    }

    float wave = (down - 0.52 + 0.95 * ridge(p.x * 1.3 + 30.0, g.moment, 0.6)) * 63.0 / 17.0;
    float bright = 0.95 - 0.34 * down - 0.16 * p.x / 132.0 - 0.46 * exp(wave < 0.0 ? wave * 1.7 : -wave * 0.62) + 0.34 * exp(-max(-front, 0.0) / 1.2) * (1.0 - down);
    o = over(solid(lit(ramp, dark, 0.16, cell, 0.3), (dark ? 0.6 : 0.42) * exp(-max(front, 0.0) / 3.4) * cover(behind, sharp)), o);
    return over(solid(lit(ramp, dark, bright, cell, 0.62), cover(front, sharp)), o);
}

// 沙子从底下往上聚：每一粒取自己附近随机一处的颜色，聚得越拢取得越近
kernel void gather(texture2d<float, access::write> out [[texture(0)]], constant Gather &g [[buffer(0)]], constant float4 *ramp [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    float sharp = g.grain * g.wide / 132.0, t = g.moment;
    float2 cell = float2(gid), size = float2(out.get_width(), out.get_height()) / sharp, p = (cell + 0.5) / sharp - float2(size.x * 0.5 - 66.0, size.y - 130.0);
    float line = g.gather * 1.75 - 0.42 + g.open, height = 1.0 - p.y / 104.0 + 0.42 * (noise(p / 30.0 + float2(t * 0.10, -t * 0.07)) - 0.5) + 0.10 * sin(p.x / 26.0 + t * 0.6);
    float loose = smoothstep(line - 0.05, line + 0.50, height), angle = 2.0 * M_PI_F * hash(cell * 0.7 + 19.0);
    float reach = sqrt(-2.0 * log(max(hash(cell * 1.3 + 71.0), 1e-3))) * 19.0 * loose * (1.35 - 0.35 * g.gather);
    float2 drift = float2(noise(p / 24.0 + t * 0.22), noise(p / 24.0 + 9.0 - t * 0.17)) * 20.0 - float2(15.0, 3.0);

    float under = slab(p, float2(66.0, 74.5), float2(54.0, 37.5), 17.0), depth = (g.dark ? 0.5 : 0.20) * smoothstep(0.1, 0.6, g.gather);
    float4 shadow = solid(g.dark ? 0.0 : ramp[3].rgb * 0.55, saturate(depth * (1.0 - smoothstep(-12.0, 17.0, under)) * (1.0 + 0.5 * speck(cell))));
    float4 grain = folder(p + reach * float2(cos(angle), sin(angle)) + loose * drift, cell, g, ramp, sharp);
    if (loose < 0.004) { out.write(over(grain, shadow), gid); return; }
    out.write(grain.a > 0.5 && hash(cell + 5.3) < mix(1.0, 0.40, loose) ? grain / grain.a : shadow * (1.0 - loose), gid);
}

struct Glyph {
    uint side, cell;
    int art;
    uint dark;
};

// 小图标都画在 20 见方的格子里；art 是 FileGlyph.Art
static float4 pouch(float2 p, float2 cell, bool open, bool fork, bool dark, float sharp, constant float4 *ramp) {
    p -= float2(0.5, 2.3);
    float back = rear(p, 19.0, 15.6, 6.6, 2.3, 3.3), top = open ? 7.0 : 4.9, wide = open ? 17.4 : 19.0, down = (p.y - top) / (15.6 - top);
    float front = slab(float2(p.x - (open ? (15.6 - p.y) * 0.30 : 0.0), p.y), float2(wide * 0.5, (top + 15.6) * 0.5), float2(wide, 15.6 - top) * 0.5, 3.1);
    float4 o = solid(lit(ramp, dark, 0.46 - 0.10 * p.x / 19.0 - 0.12 * p.y / 15.6, cell, 0.42), cover(back, sharp));
    // 张着口的，前片外面留一道缝；合着的压一道影
    if (open) o *= 1.0 - cover(front - 1.05, sharp);
    else o = over(solid(lit(ramp, dark, 0.05, cell, 0.3), 0.55 * exp(-max(front, 0.0) / 0.55) * cover(back, sharp)), o);
    o = over(solid(lit(ramp, dark, 0.90 - 0.34 * down - 0.18 * p.x / 19.0 + 0.12 * exp(-max(-front, 0.0) / 0.5) * (1.0 - down), cell, 0.55), cover(front, sharp)), o);
    if (!fork) return o;
    // 分叉压在前片正中，跟着它一起歪
    float2 q = float2(p.x - (open ? (15.6 - p.y) * 0.30 : 0.0) - wide * 0.5, p.y - (top + 15.6) * 0.5), foot = float2(-2.5, 2.5), tip = float2(-2.5, -2.5), side = float2(2.5, -1.9);
    float line = min(rod(q, foot, tip), rod(q, float2(-2.5, 1.0), side)) - 0.5, dot = min(min(length(q - foot), length(q - tip)), length(q - side)) - 1.25;
    return over(solid(lit(ramp, dark, dark ? 0.0 : 0.06, cell, 0.25), cover(min(line, dot), sharp)), o);
}

static float4 page(float2 p, float2 cell, int art, bool dark, float sharp, constant float4 *ramp) {
    p -= float2(2.6, 0.9);
    float2 c = float2(7.4, 10.2);
    float slant = (p.x - p.y - 10.1) * 0.7071, body = max(slab(p, float2(7.4, 9.1), float2(7.4, 9.1), 3.1), slant), mark = 1e3;
    float4 o = solid(lit(ramp, dark, (dark ? 0.26 + 0.08 * p.y / 18.2 : 0.86 - 0.16 * p.y / 18.2), cell, dark ? 0.30 : 0.34), cover(body, sharp));
    o = over(solid(lit(ramp, dark, dark ? 0.52 : 0.62, cell, 0.35), cover(max(slab(p, float2(12.45, 2.35), 2.35, 1.4), slant), sharp)), o);
    switch (art) {
        case 2: mark = min(min(rod(p, float2(4.0, 8.0), float2(10.8, 8.0)), rod(p, float2(4.0, 11.1), float2(9.0, 11.1))), rod(p, float2(4.0, 14.2), float2(10.8, 14.2))) - 0.62; break;
        case 3: {
            float2 q = float2(abs(p.x - c.x), abs(p.y - c.y));
            mark = rod(q, float2(1.6, 2.7), float2(4.2, 0.0)) - 0.78;
            break;
        }
        case 4:
            for (int i = 0; i < 3; i++) {
                float y = 7.8 + 3.2 * i;
                mark = min(mark, min(length(p - float2(4.3, y)) - 0.85, rod(p, float2(7.0, y), float2(i == 1 ? 9.4 : 10.8, y)) - 0.62));
            }
            break;
        case 5: mark = min(rod(float2(p.x, abs(p.y - c.y + 0.2)), c * float2(1, 0) + float2(-3.6, 2.6), c * float2(1, 0) + float2(-0.9, 0.0)), rod(p, c + float2(0.9, 2.9), c + float2(3.8, 2.9))) - 0.78; break;
        case 6: {
            float hill = min(length(p - float2(4.4, 19.8)) - 7.6, length(p - float2(11.6, 21.0)) - 7.2);
            o = over(solid(lit(ramp, dark, dark ? 0.72 : 0.30, cell, 0.5), cover(max(body, hill), sharp)), o);
            mark = length(p - float2(5.0, 6.2)) - 1.7;
            break;
        }
        case 7: {
            float2 q = float2(p.x - c.x, abs(p.y - c.y));
            mark = max(-(q.x + 2.2), dot(q - float2(3.4, 0.0), normalize(float2(3.2, 5.6)))) - 0.35;
            break;
        }
        case 8: mark = max(slab(p, float2(7.4, 13.0), float2(7.4, 2.6), 0.0), body); break;
    }
    return over(solid(lit(ramp, dark, dark ? 0.86 : 0.10, cell, 0.35), cover(mark, sharp)), o);
}

// 睡着的 Mac：屏上一双闭着的眼，是镂空的
static float4 asleep(float2 p, float2 cell, bool dark, float sharp, constant float4 *ramp) {
    float screen = slab(p, float2(10.0, 8.6), float2(9.2, 6.4), 2.8), stand = max(slab(p, float2(10.0, 16.6), 2.2, 0.4), 14.6 - p.y), foot = rod(p, float2(6.4, 18.2), float2(13.6, 18.2)) - 0.8;
    float2 eye = float2(abs(p.x - 10.0) - 3.3, p.y - 7.4);
    float shut = max(abs(length(eye) - 2.0) - 0.7, -eye.y - 0.1);
    return solid(lit(ramp, dark, (dark ? 0.62 : 0.36) - 0.12 * p.y / 20.0, cell, 0.5), cover(min(min(screen, stand), foot), sharp) * (1.0 - cover(shut, sharp)));
}

kernel void glyph(constant Glyph &g [[buffer(0)]], device uchar4 *out [[buffer(1)]], constant float4 *ramp [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    float sharp = float(g.side) / 20.0;
    float2 p = (float2(gid) + 0.5) / sharp, cell = float2(gid / g.cell);
    float4 o = g.art < 2 || g.art > 9 ? pouch(p, cell, g.art % 2 == 1, g.art > 9, g.dark, sharp, ramp) : g.art == 9 ? asleep(p, cell, g.dark, sharp, ramp) : page(p, cell, g.art, g.dark, sharp, ramp);
    out[gid.y * g.side + gid.x] = uchar4(round(saturate(o) * 255.0));
}
"""#
}
#endif
