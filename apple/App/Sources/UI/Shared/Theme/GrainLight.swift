import CueStore
import MetalKit
import SwiftUI

/// 照过细颗粒的光：一粒约半个点，颗粒不动，走的是光。飞着的那一段（`trail`）、边上亮的一圈（`edge`）、漫过卡的潮（`tide`）都在这里画，颜色取 `Palette.grain`。
/// 每一种各画在自己那一小块层上（`GrainPatch`），不铺满窗：满窗的一层在大屏上要占一百多 MB。放完就撤，平时没有这一层。
final class GrainLight {
    static let shared = GrainLight()

    /// 从纸色往里四档，再加一档白：光最亮处
    struct Ramp {
        fileprivate let steps: [SIMD4<Float>]

        init(_ tone: CueNow.Tone, _ palette: Palette) { steps = palette.grain(tone).map(Self.step) + [.one] }

        /// 直接待在天上的（会话条）：带色的光压在天上发灰，只留最淡的那一档，其余是白
        static func sky(_ tone: CueNow.Tone) -> Ramp { Ramp(steps: [step(Palette(dark: false).grain(tone)[0]), .one, .one, .one, .one]) }

        private init(steps: [SIMD4<Float>]) { self.steps = steps }

        private static func step(_ color: Color) -> SIMD4<Float> {
            let color = color.resolve(in: EnvironmentValues())
            return SIMD4(color.red, color.green, color.blue, 1)
        }
    }

    enum Shape {
        /// 从光头往后的一串点；`fade` 是还剩几成亮
        case trail([CGPoint], fade: CGFloat)
        /// 沿一块的边，从 `gate` 往两头摊开；`spread` 是摊到几成
        case edge(CGRect, radius: CGFloat, gate: CGPoint, spread: CGFloat, fade: CGFloat)
        /// 从左沿漫过一块；`reach` 不到 1 的漫到那儿退回左沿
        case tide(CGRect, radius: CGFloat, along: CGFloat, reach: CGFloat, strength: CGFloat)
    }

    /// 两头的内存排布同着色器里的 `Shape`
    fileprivate struct Uniforms {
        var bounds: SIMD4<Float>
        var rect = SIMD4<Float>.zero
        var gate = SIMD2<Float>.zero
        var radius: Float = 0, along: Float = 0, fade: Float = 1, reach: Float = 1
        var kind: UInt32, points: UInt32 = 0
        /// y 朝上是 1、朝下是 -1；一点几像素
        var up, scale: Float
    }

    fileprivate let device = MTLCreateSystemDefaultDevice()!
    fileprivate lazy var queue = device.makeCommandQueue()!
    fileprivate private(set) var pipeline: MTLRenderPipelineState?
    private lazy var building = Task { [device] in
        let library = try! await device.makeLibrary(source: Self.shader, options: nil), look = MTLRenderPipelineDescriptor()
        (look.vertexFunction, look.fragmentFunction) = (library.makeFunction(name: "place"), library.makeFunction(name: "grain"))
        let target = look.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        (target.isBlendingEnabled, target.sourceRGBBlendFactor, target.sourceAlphaBlendFactor) = (true, .one, .one)
        (target.destinationRGBBlendFactor, target.destinationAlphaBlendFactor) = (.oneMinusSourceAlpha, .oneMinusSourceAlpha)
        return try! await device.makeRenderPipelineState(descriptor: look)
    }

    /// 着色器在运行时编（同 `DitherGPU`），赶在头一道光之前编好；没编好之前的那几帧不画
    func ready() async { pipeline = await building.value }

    private static let shader = #"""
#include <metal_stdlib>
using namespace metal;

struct Shape {
    float4 bounds, rect;  // 这一层、要亮的那一块：左上角与宽高（点）
    float2 gate;
    float radius, along, fade, reach;
    uint kind, points;
    float up, scale;
};
struct Spot { float4 at [[position]]; float2 p; };

vertex Spot place(uint id [[vertex_id]], constant Shape &s [[buffer(0)]]) {
    float2 share = float2(id & 1, id >> 1);
    return { float4(share.x * 2.0 - 1.0, (share.y * 2.0 - 1.0) * s.up, 0, 1), s.bounds.xy + s.bounds.zw * share };
}

static float hash(float2 p) {
    float3 q = fract(p.xyx * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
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

static float depth(float2 p, float4 rect, float radius) {
    float2 q = abs(p - rect.xy - rect.zw * 0.5) - rect.zw * 0.5 + radius;
    return radius - length(max(q, 0.0)) - min(max(q.x, q.y), 0.0);
}

// x 多浓，y 盖住底下几成：盖在字上的留一半透过去，字一直读得出
static float2 trail(float2 p, constant Shape &s, constant float2 *points) {
    float tone = 0.0;
    for (uint k = 0; k + 1 < s.points; k++) {
        float2 a = points[k], ab = points[k + 1] - a;
        float t = saturate(dot(p - a, ab) / max(dot(ab, ab), 1e-4)), back = (float(k) + t) / float(s.points - 1);
        float wide = mix(8.5, 2.2, pow(back, 0.7));
        tone = max(tone, mix(5.4, 0.7, pow(back, 0.55)) * (1.0 - pow(length(p - a - ab * t) / wide, 1.25)));
    }
    tone -= 5.0 * (1.0 - s.fade);
    return float2(tone, mix(0.35, 1.0, smoothstep(0.4, 2.4, tone)));
}

static float2 edge(float2 p, constant Shape &s, float deep) {
    float2 far = max(abs(s.gate - s.rect.xy), abs(s.rect.xy + s.rect.zw - s.gate));
    float behind = s.along * (length(far) + 26.0) - distance(p, s.gate), band = min(s.rect.w * 0.17, 9.0);
    float rim = 4.3 * exp(-pow(deep / band, 1.15) * 1.6) * smoothstep(0.0, 26.0, behind);
    float wave = 2.5 * exp(-pow(abs(behind - 10.0) / 24.0, 1.5)) * (1.0 - s.along * 0.45);
    return float2(max(rim, wave) - 4.6 * (1.0 - s.fade), mix(0.5, 1.0, exp(-deep / band)));
}

static float2 tide(float2 p, constant Shape &s) {
    float2 q = p + min(9.0, s.rect.w * 0.14) * (float2(noise(p / 26.0), noise(p / 26.0 + 7.0)) - 0.5);
    float x = (q.x - s.rect.x) / s.rect.z, y = (q.y - s.rect.y) / s.rect.w * 2.0 - 1.0;
    bool back = s.reach < 1.0;
    float head = back ? s.reach * sin(M_PI_F * pow(s.along, 0.7)) * (1.05 - 0.12 * y * y)
                      : 1.95 * (0.55 * smoothstep(0.0, 1.0, s.along) + 0.45 * s.along) - 0.05 - 0.08 * y * y;
    float behind = head - x;
    if (behind <= 0.0) return 0.0;
    float tone = 3.9 * exp(-behind / (back ? 0.26 : 0.2)) * smoothstep(0.0, 0.05, behind) + (back ? 1.2 * (1.0 - x / max(head, 0.01)) : 0.0);
    return float2(tone * s.fade, 0.6);
}

fragment float4 grain(Spot in [[stage_in]], constant Shape &s [[buffer(0)]], constant float2 *points [[buffer(1)]], constant float4 *ramp [[buffer(2)]]) {
    float2 p = in.p;
    float deep = s.kind == 0 ? 1.0 : depth(p, s.rect, s.radius);
    if (deep < 0.0) return 0.0;
    float2 lit = s.kind == 0 ? trail(p, s, points) : s.kind == 1 ? edge(p, s, deep) : tide(p, s);
    if (lit.x <= 0.02) return 0.0;
    float2 cell = floor(p * s.scale / max(1.0, floor(s.scale * 0.5 + 0.5)));
    float speck = hash(cell + 39.1) + hash(cell * 1.7 + 31.0) - 1.0;
    float tone = clamp(lit.x + speck * (0.62 + 0.3 * smoothstep(0.0, 2.0, lit.x)), 0.0, 4.9999), body = max(tone - 1.0, 0.0);
    int step = int(body);
    return float4(unlab(mix(lab(ramp[step].rgb), lab(ramp[step + 1].rgb), fract(body))), 1.0) * saturate(tone) * lit.y;
}
"""#
}

/// 画一种光的一小块层，挂在 `host` 上。画的与层的位置在同一次提交里上屏（`presentsWithTransaction`）：光头每帧都在挪，各走各的会抖。
final class GrainPatch {
    private let layer = CAMetalLayer()
    private let ramp: GrainLight.Ramp
    private let scale: CGFloat

    init(on host: CALayer, ramp: GrainLight.Ramp, scale: CGFloat) {
        (self.ramp, self.scale) = (ramp, scale)
        (layer.device, layer.pixelFormat, layer.colorspace) = (GrainLight.shared.device, .bgra8Unorm, CGColorSpace(name: CGColorSpace.sRGB))
        (layer.isOpaque, layer.contentsScale, layer.presentsWithTransaction, layer.zPosition) = (false, scale, true, 10_000)
        // 逐帧挪它不带隐式动画，也不为关掉它另开一次提交：另开的那次会当场把整棵界面提交一遍，一帧里几块光就是几遍
        layer.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()]
        host.addSublayer(layer)
    }

    /// 视图先放手时层跟着走
    isolated deinit { layer.removeFromSuperlayer() }

    func draw(_ shape: GrainLight.Shape, in frame: CGRect) {
        let light = GrainLight.shared
        guard let pipeline = light.pipeline, frame.width >= 1, frame.height >= 1 else { return }
        // 层落在整像素上，颗粒才一颗对一颗
        let x = (frame.minX * scale).rounded(.down) / scale, y = (frame.minY * scale).rounded(.down) / scale
        let pixels = CGSize(width: (frame.width * scale).rounded(.up), height: (frame.height * scale).rounded(.up))
        let frame = CGRect(x: x, y: y, width: pixels.width / scale, height: pixels.height / scale)
        if layer.frame != frame { layer.frame = frame }
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        guard let drawable = layer.nextDrawable(), let commands = light.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        (pass.colorAttachments[0].texture, pass.colorAttachments[0].loadAction) = (drawable.texture, .clear)
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setRenderPipelineState(pipeline)
        var (uniforms, points) = shape.encoded(in: frame, up: layer.up, scale: scale)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<GrainLight.Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GrainLight.Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(points, length: points.count * MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.setFragmentBytes(ramp.steps, length: ramp.steps.count * MemoryLayout<SIMD4<Float>>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilScheduled()
        drawable.present()
    }
}

private extension GrainLight.Shape {
    func encoded(in frame: CGRect, up: CGFloat, scale: CGFloat) -> (GrainLight.Uniforms, [SIMD2<Float>]) {
        func pair(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x), Float(point.y)) }
        func box(_ rect: CGRect) -> SIMD4<Float> { SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)) }
        func made(_ kind: UInt32) -> GrainLight.Uniforms { GrainLight.Uniforms(bounds: box(frame), kind: kind, up: Float(up), scale: Float(scale)) }
        switch self {
        case .trail(let points, let fade):
            var shape = made(0)
            (shape.points, shape.fade) = (UInt32(points.count), Float(fade))
            return (shape, points.map(pair))
        case .edge(let rect, let radius, let gate, let spread, let fade):
            var shape = made(1)
            (shape.rect, shape.radius, shape.gate, shape.along, shape.fade) = (box(rect), Float(radius), pair(gate), Float(spread), Float(fade))
            return (shape, [.zero])
        case .tide(let rect, let radius, let along, let reach, let strength):
            var shape = made(2)
            (shape.rect, shape.radius, shape.along, shape.reach, shape.fade) = (box(rect), Float(radius), Float(along), Float(reach), Float(strength))
            return (shape, [.zero])
        }
    }
}

extension CALayer {
    /// 屏幕上的“上”在这层坐标里是 y 的哪个方向：iOS 的层 y 朝下；Mac 的层默认朝上，翻过的朝下
    var up: CGFloat {
        #if os(iOS)
        -1
        #else
        contentsAreFlipped() ? -1 : 1
        #endif
    }
}

/// 漫过卡的那道潮（`changeLight`）：`start` 是图层时钟上的起点，晚到的从半路接着放。
struct GrainTide {
    let ramp: GrainLight.Ramp
    let look: StateMark.Light
    let start: CFTimeInterval
    let radius: CGFloat

    final class Host: LoopHost {
        fileprivate var tide: GrainTide
        private var patch: GrainPatch?
        private var frames: FrameLink?

        fileprivate init(_ tide: GrainTide, in activity: PageActivity?) {
            self.tide = tide
            super.init(in: activity)
        }

        required init?(coder: NSCoder) { fatalError() }

        isolated deinit { frames?.stop() }

        override func place() {
            guard frames == nil, window != nil, bounds.width > 0 else { return }
            frames = FrameLink(on: self) { [weak self] in self?.tick(at: $0) }
        }

        private func tick(at now: CFTimeInterval) {
            let along = (now - tide.start) / (tide.look.reach < 1 ? 0.85 : 0.66)
            guard along < 1, window != nil else { return stop() }
            guard along > 0 else { return }
            if patch == nil { patch = GrainPatch(on: root, ramp: tide.ramp, scale: displayScale) }
            patch!.draw(.tide(bounds, radius: tide.radius, along: along, reach: tide.look.reach, strength: 0.6 + 0.4 * tide.look.strength), in: bounds)
        }

        private func stop() {
            frames?.stop()
            patch = nil
        }
    }
}

#if os(iOS)
extension GrainTide: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(self, in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) {}
}
#else
extension GrainTide: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(self, in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) {}
}
#endif

/// 每一帧叫一声，给的是这一帧上屏的时刻；`stop` 之前一直叫。
final class FrameLink: NSObject {
    private var link: CADisplayLink!
    private let run: (CFTimeInterval) -> Void

    init(on view: PlatformView, _ run: @escaping (CFTimeInterval) -> Void) {
        self.run = run
        super.init()
        #if os(iOS)
        link = CADisplayLink(target: self, selector: #selector(fire))
        #else
        link = view.displayLink(target: self, selector: #selector(fire))
        #endif
        link.preferredFrameRateRange = Motion.Glide.frames
        link.add(to: .main, forMode: .common)
    }

    func stop() { link.invalidate() }

    @objc private func fire(_ link: CADisplayLink) { run(link.targetTimestamp) }
}
