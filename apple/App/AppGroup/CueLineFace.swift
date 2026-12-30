import SwiftUI

/// 头像 Cue 静止的样子（这一拍的 `CueLine.still`）：小组件、灵动岛、点子格与减弱动态时的 App 都画它，会动的那只（`CueLineRigView`）停着时与它一样。
/// pose：照这组参数画（颜色仍按 beat 取），不给就是这一拍静止的那一刻
struct CueLineFace: View {
    let beat: CueBeat
    let pose: CueLine.Params
    let ring: Color?
    @Environment(\.palette) private var palette

    /// ring：环不用这一拍自己的颜色（站在同色的底上时）
    init(_ beat: CueBeat, pose: CueLine.Params? = nil, ring: Color? = nil) { (self.beat, self.pose, self.ring) = (beat, pose ?? CueLine.still(of: beat), ring) }

    /// 小记号（回波、欢呼线、z）会伸到方框外面：画布四边各放出这么多（占边长），不被方框裁掉
    static let bleed = 0.2

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size, side = min(size.width, size.height), bleed = side * Self.bleed
            Canvas { context, _ in
                context.translateBy(x: bleed + (size.width - side) / 2, y: bleed + (size.height - side) / 2)
                CueLine.draw(pose, beat, at: CueLine.still(beat), in: &context, side: side, palette: palette, ring: ring)
            }
            .frame(width: size.width + 2 * bleed, height: size.height + 2 * bleed)
            .offset(x: -bleed, y: -bleed)
        }
    }
}

extension CueLine {
    /// p 照这组参数画；beat 取颜色，t 是环上流动的颜色走到哪
    static func draw(_ p: Params, _ beat: CueBeat, at t: Double, in context: inout GraphicsContext, side: CGFloat, palette: Palette, ring tint: Color? = nil) {
        let tier = Tier(side: side), drawing = drawing(p, base: p, tier: tier)
        context.scaleBy(x: side / tier.view.width, y: side / tier.view.width)
        context.translateBy(x: -tier.view.minX, y: -tier.view.minY)
        for piece in drawing.pieces where piece.trim.upperBound > piece.trim.lowerBound {
            var c = context
            c.concatenate(drawing.transform(piece.chain))
            let opacity = drawing.opacity(piece.chain)
            guard opacity > 0.001 else { continue }
            c.opacity = opacity
            let whole = Path(piece.path), path = piece.trim == 0...1 ? whole : whole.trimmedPath(from: piece.trim.lowerBound, to: piece.trim.upperBound)
            c.drawLayer { c in
                if let fill = piece.fill { c.fill(path, with: .color(palette.cue(fill, beat))) }
                for stroke in piece.strokes {
                    let style = StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round)
                    if stroke.paint == .ring, tint == nil, let lap = ringLap(beat), let ring = piece.ring {
                        // 颜色沿环流动的那几拍：一段一段取色
                        let n = ring.count - 1
                        for i in 0..<n {
                            let from = max(Double(i) / Double(n), piece.trim.lowerBound), to = min(Double(i + 1) / Double(n), piece.trim.upperBound)
                            guard to > from else { continue }
                            let color = palette.cueFlow(beat, at: (ring[i] + ring[i + 1]) / 2 / tau + t / lap)
                            c.stroke(whole.trimmedPath(from: from, to: to), with: .color(color), style: style)
                        }
                    } else {
                        c.stroke(path, with: .color(stroke.paint == .ring ? tint ?? palette.cue(.ring, beat) : palette.cue(stroke.paint, beat)), style: style)
                    }
                }
            }
        }
    }
}

extension Palette {
    func cue(_ paint: CueLine.Paint, _ beat: CueBeat) -> Color {
        switch paint {
        case .ink: cueInk
        case .paper: cueCard
        case .flap: cueFlap
        case .echo: signal(.asks).fill
        case .shine: onFill.opacity(0.92)
        case .mark: dark ? cueCard : cueInk
        case .markEdge: dark ? .clear : cueCard
        case .ring:
            switch beat {
            case .resting: cueCalm
            case .hearing: cueHearing
            case .thinking: thinkingMid
            case .delegating: cueWorking[1]
            case .waiting: signal(.asks).fill
            case .done: signal(.done).fill
            case .failed: cueAlarm
            case .away: cueAsleep
            }
        }
    }

    /// 环上流动的那圈颜色（`CueLine.ringLap` 的那几拍）在 x（0..<1 一圈）处：去一半回一半，首尾接得上
    func cueFlow(_ beat: CueBeat, at x: Double) -> Color {
        let x = x - floor(x), u = x < 0.5 ? x * 2 : 2 - x * 2
        guard beat == .delegating else { return thinking(u) }
        let s = u * Double(cueWorking.count - 1), i = min(Int(s), cueWorking.count - 2)
        return cueWorking[i].mix(with: cueWorking[i + 1], by: s - Double(i))
    }
}
