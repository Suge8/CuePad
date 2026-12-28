import CueStore
import QuartzCore
import SwiftUI

/// 圈画成两层夹着 Cue：远的那半圈从它身后过，近的从它脚下过，过界的那一刻换层。
struct CueOrbitView: View {
    let orbit: CueOrbit
    let front: Bool
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale

    var body: some View {
        CueOrbitLayer(front: front, moons: orbit.moons, clock: orbit.clock, dark: palette.dark, scale: scale).readerHidden(true)
    }
}

/// 一颗：同 Cue 一样的贴纸，纸心、粗墨边、外面一圈纸边。纸不分外观都是亮的，项目的颜色取亮的那一套。
private struct CueMoon: View {
    let project: Project?
    @Environment(\.palette) private var palette

    private static let glyph: CGFloat = 15
    // 外沿到墨边、到纸心：与 Cue 身上那两圈的粗细同一个比例
    private static let edge: CGFloat = 2, inked: CGFloat = 5

    var body: some View {
        Image(ProjectGlyph.icon(project)).font(Glyph.project(Self.glyph))
            .foregroundStyle(project.map { Palette(dark: false).project($0.color) } ?? palette.cueInk)
            .frame(width: CueOrbit.side, height: CueOrbit.side)
            .background { Circle().fill(palette.cueCard).padding(Self.inked) }
            .background { Circle().fill(palette.cueInk).padding(Self.edge) }
            .background(palette.cueCard, in: .circle)
    }
}

private struct CueOrbitLayer: Equatable {
    let front: Bool
    let moons: [CueOrbit.Moon]
    let clock: CueOrbit.Clock
    let dark: Bool
    let scale: CGFloat

    private func image(_ project: Project?) -> CGImage? {
        let renderer = ImageRenderer(content: CueMoon(project: project).environment(\.colorScheme, dark ? .dark : .light).withPalette())
        renderer.scale = scale
        return renderer.cgImage
    }

    final class Host: LoopHost {
        private typealias Track = CueOrbit.Track

        private let track = CAShapeLayer()
        private var shown: CueOrbitLayer?
        private var drawn: [UUID: (layer: CALayer, project: Project?)] = [:]
        /// 转一圈烘一份，几颗共用，各从自己那一处起放
        private var laps: [CAKeyframeAnimation] = []
        private var laid = CGSize.zero

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            track.fillColor = nil
            track.lineWidth = 2
            track.lineCap = .round
            root.addSublayer(track)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ view: CueOrbitLayer, track color: CGColor) {
            guard shown != view else { return }
            if shown?.dark != view.dark || shown?.scale != view.scale { clear() }
            shown = view
            track.strokeColor = color
            place()
        }

        override func place() {
            guard let shown, bounds.width > 0 else { return }
            let first = laid == .zero
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if laid != bounds.size { bake(shown.front) }
            for id in drawn.keys where !shown.moons.contains(where: { $0.id == id }) { drawn.removeValue(forKey: id)?.layer.removeFromSuperlayer() }
            // 在哪只看时刻，重挂一遍接得上：不记哪颗变了
            for moon in shown.moons { draw(moon, shown) }
            let opacity: Float = shown.moons.allSatisfy(\.leaving) ? 0 : shown.front ? 0.9 : 0.4
            if !first, track.opacity != opacity {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = track.opacity
                fade.duration = Motion.Fade.duration
                fade.timingFunction = Motion.Fade.timing
                track.add(fade, forKey: "fade")
            }
            track.opacity = opacity
            CATransaction.commit()
        }

        private func clear() {
            for (layer, _) in drawn.values { layer.removeFromSuperlayer() }
            drawn = [:]
        }

        private func bake(_ front: Bool) {
            clear()
            laid = bounds.size
            let size = laid, half = CGMutablePath(), span = 60
            half.addLines(between: (0...span).map { Track.spot(angle: (Double($0) / Double(span) + (front ? 0 : 1)) * .pi, in: size).point })
            track.path = half
            laps = [
                LoopLayer.Host.lap("transform", every: Track.lap) { NSValue(caTransform3D: Self.transform(Track.spot(turn: $0, in: size))) },
                LoopLayer.Host.lap("opacity", every: Track.lap) { Self.opacity(Track.spot(turn: $0, in: size), front) },
            ]
        }

        private func draw(_ moon: CueOrbit.Moon, _ view: CueOrbitLayer) {
            let layer = drawn[moon.id]?.layer ?? CALayer(), clock = view.clock, size = laid, front = view.front, now = CACurrentMediaTime()
            func spot(at time: Double) -> CueOrbit.Spot { Track.spot(moon, clock, at: time, in: size) }
            func box(at time: Double) -> CGRect {
                let side = CueOrbit.side(among: view.moons, at: time, in: size)
                return CGRect(x: 0, y: 0, width: side, height: side)
            }
            if layer.superlayer == nil { root.addSublayer(layer) }
            if layer.contents == nil || drawn[moon.id]?.project != moon.project { layer.contents = view.image(moon.project) }
            drawn[moon.id] = (layer, moon.project)
            layer.zPosition = moon.raised.to
            layer.removeAllAnimations()
            // 走完来去之后停在哪；没停着的转圈盖在上面
            let rest = now + CueOrbit.Slide.length, end = spot(at: rest)
            layer.bounds = box(at: rest)
            layer.transform = Self.transform(end)
            layer.opacity = Self.opacity(end, front)
            if !moon.leaving, clock.frozen == nil {
                let start = moon.place.to * Track.lap - clock.lost
                for lap in laps {
                    lap.timeOffset = start - (start / Track.lap).rounded(.down) * Track.lap
                    layer.add(lap, forKey: lap.keyPath)
                }
            }
            // 来去、让位、大一圈的那一段盖在最上面，放完露出底下的
            let frames = Int(CueOrbit.Slide.length * 60)
            func trip(_ keyPath: String, _ value: (Double) -> Any) {
                let trip = CAKeyframeAnimation.steps(keyPath, (0..<frames).map { value(now + Double($0) / 60) }, over: CueOrbit.Slide.length)
                layer.add(trip, forKey: "trip.\(keyPath)")
            }
            if !moon.settled(at: now) {
                trip("transform") { NSValue(caTransform3D: Self.transform(spot(at: $0))) }
                trip("opacity") { Self.opacity(spot(at: $0), front) }
            }
            if !view.moons.allSatisfy({ $0.here.settled(at: now) }) { trip("bounds") { box(at: $0) } }
        }

        private static func transform(_ spot: CueOrbit.Spot) -> CATransform3D {
            CATransform3DScale(CATransform3DMakeTranslation(spot.point.x, spot.point.y, 0), spot.scale, spot.scale, 1)
        }

        private static func opacity(_ spot: CueOrbit.Spot, _ front: Bool) -> Float { (spot.near >= 0) == front ? Float(spot.opacity) : 0 }
    }
}

#if os(iOS)
extension CueOrbitLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(self, track: Palette(dark: dark).cueCard.resolve(in: context.environment).cgColor) }
}
#else
extension CueOrbitLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(self, track: Palette(dark: dark).cueCard.resolve(in: context.environment).cgColor) }
}
#endif
