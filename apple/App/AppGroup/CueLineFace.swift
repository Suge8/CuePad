import SwiftUI

/// 头像 Cue 静止的样子（这一拍的 `CueLine.still`）：小组件、灵动岛、点子格与减弱动态时的 App 都画它，会动的那只（`CueLineRigView`）停着时与它一样。
struct CueLineFace: View {
    let beat: CueBeat
    @Environment(\.palette) private var palette

    init(_ beat: CueBeat) { self.beat = beat }

    var body: some View {
        Canvas { context, size in
            CueLine.draw(beat, at: CueLine.still(beat), in: &context, side: min(size.width, size.height), palette: palette)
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
                    if stroke.paint == .ring, beat == .thinking, let ring = piece.ring {
                        // 在想的光环：颜色沿环流动（蓝→紫→玫→紫→蓝），一段一段取色
                        let n = ring.count - 1
                        for i in 0..<n {
                            let color = palette.cueThinking(at: (ring[i] + ring[i + 1]) / 2 / tau + t / thinkingFlow)
                            c.stroke(whole.trimmedPath(from: Double(i) / Double(n), to: Double(i + 1) / Double(n)), with: .color(color), style: style)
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
            case .delegating: signal(.moving).fill
            case .waiting: signal(.asks).fill
            case .done: signal(.done).fill
            case .failed: cueAlarm
            case .thinking: thinkingMid
            case .resting, .hearing, .away: cueInk
            }
        }
    }

    /// 在想的光环上 x（0..<1 一圈）处的颜色：蓝→紫→玫→紫→蓝
    func cueThinking(at x: Double) -> Color {
        let x = x - floor(x)
        return thinking(x < 0.5 ? x * 2 : 2 - x * 2)
    }
}
