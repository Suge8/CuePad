import CueStore
import QuartzCore
import SwiftUI

/// 一趟接力的光，三段连着：触发的那张边上的光收拢到出口，沿弧飞过去，收到的那张从入口往两边亮一圈。
/// 两头每一帧现量：卡和行在路上换位、换列、收成一行，光都落在它此刻的边上。认定的那一处没了（收起、滚走），改去离它最近的一处，差的那一截在路上化掉。
/// 只看得见一头、或减弱动态效果时不飞，看得见的各亮一圈。
/// 不交给渲染服务放：它要先写好终点。逐帧画只在这一秒多里，平时没有。
final class RelayRun {
    enum Head {
        case cue, end(RelayEnd), point(CGPoint)
    }

    struct Place {
        let frame: CGRect
        let anchor: RelayAnchorView?
    }

    static let most = 3
    private static let stagger = 0.09
    private static let gather = 0.2
    static let flight = 0.62
    /// 起步到落下
    static let landing = gather + flight
    private static let ring = 0.42
    private static let holds = 0.12
    private static let fades = 0.6
    private static let slips = 0.22
    private static let ease = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.42, y: 0), endControlPoint: UnitPoint(x: 0.3, y: 1))
    private static let tail: CGFloat = 150
    private static let joints = 22
    /// 光头晕开的那一圈
    private static let glow: CGFloat = 12

    private struct Held {
        weak var anchor: RelayAnchorView?
        var frame: CGRect
        /// 原来认的那一处没了，退到这里的
        var fell = false
    }

    private struct Rim {
        let head: Head
        let start: CFTimeInterval
        let opens: Bool
    }

    private let from, to: Head
    private let tone: CueNow.Tone, palette: Palette, beat: CueBeat
    private let root: CALayer, window: PlatformWindow, scale: CGFloat
    private let start: CFTimeInterval
    private let landed: () -> Void
    private var frames: FrameLink?
    private var comet: GrainPatch?
    private var rims: [Rim] = []
    private var patches: [ObjectIdentifier: (anchor: RelayAnchorView, patch: GrainPatch)] = [:]
    private var source: Held?, target: Held?
    private var last: (exit: CGPoint, entry: CGPoint)?
    private var slip: (by: CGPoint, at: CFTimeInterval)?
    private var bend: CGFloat?
    private var begun = false, arrived = false, over = false
    private var waiter: CheckedContinuation<Void, Never>?

    /// `since` 是事情发生的时刻：Cue 停在起飞那一拍的时长也从它算起（`CueWatch`）。
    @discardableResult init(from: Head, to: Head, order: Int = 0, tone: CueNow.Tone, palette: Palette, beat: CueBeat, on view: PlatformView, since: Date, landed: @escaping () -> Void = {}) {
        (self.from, self.to, self.tone, self.palette, self.beat, self.landed) = (from, to, tone, palette, beat, landed)
        window = view.window!
        root = FlightAnchor.rootLayer(of: window)!
        #if os(iOS)
        scale = window.traitCollection.displayScale
        #else
        scale = window.backingScaleFactor
        #endif
        // 从钮上起飞的没有边可收拢
        let lead = if case .point = from { Self.gather } else { 0.0 }
        start = CACurrentMediaTime() + since.timeIntervalSinceNow + Double(order) * Self.stagger - lead
        frames = FrameLink(on: view) { tick in self.tick(at: tick) }
    }

    private func finish() {
        frames?.stop()
        frames = nil
        comet = nil
        patches = [:]
        over = true
        waiter?.resume()
        waiter = nil
    }

    func done() async { if !over { await withCheckedContinuation { waiter = $0 } } }

    private func tick(at time: CFTimeInterval) {
        let now = time - start
        guard now >= 0 else { return }
        if !begun {
            begun = true
            pair()
            guard source != nil, target != nil, !Motion.reduced else {
                if source != nil { light(from, at: now, opens: true) }
                if target != nil { light(to, at: now, opens: true) }
                arrived = true
                landed()
                return draw(now, nil)
            }
            light(from, at: 0, opens: false)
        }
        guard source != nil, target != nil, !Motion.reduced else { return draw(now, nil) }
        let gates = gates(at: now)
        if now >= Self.landing, !arrived {
            arrived = true
            light(to, at: Self.landing, opens: true)
            landed()
        }
        fly(now, gates)
        draw(now, gates)
    }

    // MARK: 两头

    private func places(_ head: Head) -> [Place] {
        switch head {
        case .cue: RelayAnchorView.all(in: window).compactMap { anchor in if case .cue = anchor.role { anchor.frame(in: root).map { Place(frame: $0, anchor: nil) } } else { nil } }
        case .point(let point): [Place(frame: CGRect(origin: point, size: .zero), anchor: nil)]
        case .end(let end):
            RelayAnchorView.all(in: window).compactMap { anchor in
                guard case .end(let spot, _) = anchor.role, spot.stands(end), let frame = anchor.frame(in: root, seesThrough: true), frame.height > Self.sliver else { return nil }
                return Place(frame: frame, anchor: anchor)
            }
        }
    }

    /// 滚出去只剩这么一条的不算看得见
    private static let sliver: CGFloat = 8

    /// 先认整张卡、整行；都没有才认一个记号、一行标题；再没有才认它的项目
    private func best(_ head: Head) -> [Place] {
        let all = places(head), rank = all.map { $0.anchor?.rank ?? 0 }.min()
        return all.filter { ($0.anchor?.rank ?? 0) == rank }
    }

    /// 两头都可能有几份（会话条、看板、两处 Cue）：挑挨得最近的一对
    private func pair() {
        let from = best(from), to = best(to)
        let pairs = from.flatMap { a in to.map { b in (a, b) } }
        let near = pairs.min { Self.far($0.0.frame, $0.1.frame) < Self.far($1.0.frame, $1.1.frame) }
        source = (near?.0 ?? from.first).map { Held(anchor: $0.anchor, frame: $0.frame) }
        target = (near?.1 ?? to.first).map { Held(anchor: $0.anchor, frame: $0.frame) }
    }

    private static func far(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }

    /// 认定的那一处此刻的框；它在路上没了就退到最近的一处，都没了、或光已经落下，停在最后看见它的地方。
    /// 起飞时先认了项目、新开的那一行这才展开的，转去那一行；退下来的不转：别处还有一份时会横穿过去
    private func follow(_ held: Held, _ head: Head) -> Held {
        func near(_ places: [Place]) -> Place? { places.min { Self.far($0.frame, held.frame) < Self.far($1.frame, held.frame) } }
        let all = places(head), best = best(head)
        let here = all.first { $0.anchor != nil && $0.anchor === held.anchor }
        let stays = held.fell || best.contains { $0.anchor === held.anchor }
        guard let next = here.map({ stays ? $0 : near(best) ?? $0 }) ?? (arrived ? nil : near(all)) else { return held }
        return Held(anchor: next.anchor, frame: next.frame, fell: held.fell || here == nil)
    }

    private func gates(at now: CFTimeInterval) -> (exit: CGPoint, entry: CGPoint) {
        let was = target!.anchor
        source = follow(source!, from)
        target = follow(target!, to)
        let next = (exit: gate(source!.frame, facing: target!.frame.center, of: from), entry: gate(target!.frame, facing: source!.frame.center, of: to))
        if let last, was !== target!.anchor { slip = (CGPoint(x: last.entry.x - next.entry.x, y: last.entry.y - next.entry.y), now) }
        let left = slip.map { pow(max(0, 1 - (now - $0.at) / Self.slips), 2) } ?? 0, by = slip?.by ?? .zero
        let gates = (exit: next.exit, entry: CGPoint(x: next.entry.x + by.x * left, y: next.entry.y + by.y * left))
        last = gates
        return gates
    }

    /// 边上朝着另一头的那一点；头像是它的环朝前的那一点
    private func gate(_ frame: CGRect, facing other: CGPoint, of head: Head) -> CGPoint {
        if case .cue = head { return CueRing(beat, in: frame, up: root.up).front }
        let center = frame.center, dx = other.x - center.x, dy = other.y - center.y
        guard frame.width > 0, dx != 0 || dy != 0 else { return center }
        let part = min(dx == 0 ? .infinity : frame.width / 2 / abs(dx), dy == 0 ? .infinity : frame.height / 2 / abs(dy))
        return CGPoint(x: center.x + dx * part, y: center.y + dy * part)
    }

    // MARK: 画

    private func fly(_ now: CFTimeInterval, _ gates: (exit: CGPoint, entry: CGPoint)) {
        let part = (now - Self.gather) / Self.flight, fade = 1 - max(0, now - Self.landing) / Motion.Fade.duration
        guard part > 0, fade > 0 else {
            if part > 0 { comet = nil }
            return
        }
        let (a, b) = gates, length = max(hypot(b.x - a.x, b.y - a.y), 1)
        let normal = CGPoint(x: (a.y - b.y) / length, y: (b.x - a.x) / length)
        // 往哪边弯起飞时定下：竖着飞的往窗口里弯，横着飞的往上拱
        if bend == nil { bend = (abs(normal.x) < 0.2 ? normal.y * root.up < 0 : normal.x * (root.bounds.midX - (a.x + b.x) / 2) < 0) ? -1 : 1 }
        let out = min(max(length * 0.2, 18), 90) * bend!
        let mid = CGPoint(x: (a.x + b.x) / 2 + normal.x * out, y: (a.y + b.y) / 2 + normal.y * out)
        let head = Self.ease.value(at: min(part, 1)), tail = min(Self.tail / length, 0.6)
        let points = (0...Self.joints).map { joint in
            let t = min(max(head - Double(joint) / Double(Self.joints) * tail, 0), 1), s = 1 - t
            return CGPoint(x: s * s * a.x + 2 * s * t * mid.x + t * t * b.x, y: s * s * a.y + 2 * s * t * mid.y + t * t * b.y)
        }
        let box = points.dropFirst().reduce(CGRect(origin: points[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        // 层一路一样大，只挪位置：换大小就要换一批画布
        let side = Self.tail + 4 * Self.glow
        if comet == nil { comet = GrainPatch(on: root, ramp: GrainLight.Ramp(tone, palette), scale: scale) }
        comet!.draw(.trail(points, fade: fade), in: CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side))
    }

    private func light(_ head: Head, at start: CFTimeInterval, opens: Bool) {
        switch head {
        case .cue:
            let held = if case .cue = from { source } else { target }
            CueRing(beat, in: held!.frame, up: root.up).flash(in: root, color: palette.grain(tone)[2].resolve(in: EnvironmentValues()).cgColor)
        case .end: rims.append(Rim(head: head, start: start, opens: opens))
        case .point: break
        }
    }

    /// 同一件事在会话条、看板各有一份时一起亮；一个记号、一个项目只亮认定的那一处
    private func draw(_ now: CFTimeInterval, _ gates: (exit: CGPoint, entry: CGPoint)?) {
        rims.removeAll { now - $0.start > ($0.opens ? Self.ring + Self.holds + Self.fades : Self.gather) }
        guard !rims.isEmpty || now < Self.landing + Motion.Fade.duration && gates != nil else { return finish() }
        var lit = Set<ObjectIdentifier>()
        for rim in rims {
            let age = now - rim.start, spread = min(max(age / (rim.opens ? Self.ring : Self.gather), 0), 1)
            let fade = rim.opens ? 1 - max(0, age - Self.ring - Self.holds) / Self.fades : 1
            for place in places(rim.head) {
                guard let anchor = place.anchor, anchor.rank == 0 || anchor === source?.anchor || anchor === target?.anchor else { continue }
                #if os(iOS)
                let layer = anchor.layer
                #else
                guard let layer = anchor.layer else { continue }
                #endif
                let bounds = layer.bounds, id = ObjectIdentifier(anchor)
                let patch = patches[id]?.patch ?? GrainPatch(on: layer, ramp: anchor.onSky ? .sky(tone) : GrainLight.Ramp(tone, palette), scale: scale)
                patches[id] = (anchor, patch)
                lit.insert(id)
                let gate = gates.map { root.convert(rim.opens ? $0.entry : $0.exit, to: layer) } ?? CGPoint(x: bounds.minX, y: bounds.midY)
                patch.draw(.edge(bounds, radius: anchor.radius ?? bounds.height / 2, gate: CGPoint(x: min(max(gate.x, bounds.minX), bounds.maxX), y: min(max(gate.y, bounds.minY), bounds.maxY)),
                                 spread: Motion.reduced ? 1 : Self.ease.value(at: rim.opens ? spread : 1 - spread), fade: fade), in: bounds)
            }
        }
        patches = patches.filter { lit.contains($0.key) }
    }
}

/// 头像的环在窗口里的位置：光从它朝前的那一点出、入，到了它亮一下、弹一下。
private struct CueRing {
    private let spot: CueLine.RingSpot, avatar: CGRect, up: CGFloat

    init(_ beat: CueBeat, in avatar: CGRect, up: CGFloat) {
        (spot, self.avatar, self.up) = (CueLine.ringSpot(beat, side: min(avatar.width, avatar.height)), avatar, up)
    }

    var front: CGPoint { place(spot.front) }

    /// 头像方框里的点（y 朝下）换到这层坐标里
    private func place(_ point: CGPoint) -> CGPoint {
        let side = min(avatar.width, avatar.height)
        return CGPoint(x: avatar.midX - side / 2 + point.x, y: avatar.midY - up * (point.y - side / 2))
    }

    private static let lasts = 0.6

    func flash(in root: CALayer, color: CGColor) {
        let shape = CAShapeLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { shape.removeFromSuperlayer() }
        shape.path = CGPath(ellipseIn: CGRect(x: -spot.radii.width, y: -spot.radii.height, width: 2 * spot.radii.width, height: 2 * spot.radii.height), transform: nil)
        shape.position = place(spot.center)
        shape.zPosition = 10_000
        shape.setAffineTransform(CGAffineTransform(rotationAngle: -up * spot.angle))
        (shape.fillColor, shape.strokeColor, shape.lineWidth) = (nil, color, spot.width)
        (shape.shadowColor, shape.shadowOpacity, shape.shadowOffset, shape.shadowRadius) = (color, 1, .zero, spot.width * 1.5)
        shape.opacity = 0
        root.addSublayer(shape)
        let light = CAKeyframeAnimation(keyPath: "opacity"), bounce = CAKeyframeAnimation(keyPath: "transform.scale"), group = CAAnimationGroup()
        (light.values, light.keyTimes) = ([0, 1, 1, 0], [0, 0.12, 0.5, 1])
        (bounce.values, bounce.keyTimes) = (Motion.reduced ? [1, 1] : [1.2, 1, 1], Motion.reduced ? [0, 1] : [0, 0.3, 1])
        group.animations = [light, bounce]
        group.duration = Self.lasts
        shape.add(group, forKey: nil)
        CATransaction.commit()
    }
}

extension CGRect {
    nonisolated var center: CGPoint { CGPoint(x: midX, y: midY) }
}
