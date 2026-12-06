import SwiftUI

/// 头像 Cue 静止的样子（这一拍的 `CueLine.still`）：小组件、灵动岛、点子格与减弱动态时的 App 都画它，会动的那只（`CueLineRigView`）停着时与它一样。
struct CueLineFace: View {
    let beat: CueBeat
    @Environment(\.palette) private var palette

    init(_ beat: CueBeat) { self.beat = beat }

    /// 举着的手、小记号会伸到方框外面：画布四边各放出这么多（占边长），不被方框裁掉
    private static let bleed = 0.2

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size, side = min(size.width, size.height), bleed = side * Self.bleed
            Canvas { context, _ in
                context.translateBy(x: bleed + (size.width - side) / 2, y: bleed + (size.height - side) / 2)
                CueLine.draw(beat, at: CueLine.still(beat), in: &context, side: side, palette: palette)
            }
            .frame(width: size.width + 2 * bleed, height: size.height + 2 * bleed)
            .offset(x: -bleed, y: -bleed)
        }
    }
}

extension CueLine {
    static func draw(_ beat: CueBeat, at t: Double, in context: inout GraphicsContext, side: CGFloat, palette: Palette) {
        let tier = Tier(side: side), p = live(beat, t), drawing = drawing(p, base: p, tier: tier)
        context.scaleBy(x: side / tier.view.width, y: side / tier.view.width)
        context.translateBy(x: -tier.view.minX, y: -tier.view.minY)
        // 半透明（离开）是整只叠成一张再淡，各笔叠着的地方不透出底下那笔
        context.opacity = p[.alpha]
        context.drawLayer { context in draw(drawing, beat: beat, at: t, in: context, palette: palette) }
    }

    private static func draw(_ drawing: Drawing, beat: CueBeat, at t: Double, in context: GraphicsContext, palette: Palette) {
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
                    if stroke.paint == .ring, let lap = ringLap(beat), let ring = piece.ring {
                        // 颜色沿环流动的那几拍：一段一段取色
                        let n = ring.count - 1
                        for i in 0..<n {
                            let from = max(Double(i) / Double(n), piece.trim.lowerBound), to = min(Double(i + 1) / Double(n), piece.trim.upperBound)
                            guard to > from else { continue }
                            let color = palette.cueFlow(beat, at: (ring[i] + ring[i + 1]) / 2 / tau + t / lap)
                            c.stroke(whole.trimmedPath(from: from, to: to), with: .color(color), style: style)
                        }
                    } else {
                        c.stroke(path, with: .color(palette.cue(stroke.paint, beat)), style: style)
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
        case .ring:
            switch beat {
            case .resting: cueCalm
            case .hearing: cueHearing
            case .thinking: thinkingMid
            case .delegating: cueWorking[1]
            case .waiting: signal(.asks).fill
            case .done: signal(.done).fill
            case .failed: cueAlarm
            case .away: cueInk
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
