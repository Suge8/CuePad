import SwiftUI

/// 空态插图：头像 Cue（`CueLine.draw`，同一份几何）摆个姿势，环变成这一幅的道具。
/// 道具在 Cue 的画布单位里画（100×100、y 朝下），线宽、贴边取 Cue 这一档的（`CueLine.Tier`），头像的画法变了道具跟着变
enum Mascot: CaseIterable {
    /// 还没说过话：环变成一个只有省略号的话泡，它竖起耳朵等你开口
    case welcome
    /// 还没记住什么：抬头看头上一朵空着的想法云
    case empty
    /// 没找到：环举到眼前成了放大镜
    case search
    /// 废纸篓是空的：环套在空桶上，它靠着睡
    case trash
    /// 都收拾好了：环擦得发亮，四周闪着
    case clean
    /// 出错：环断了，冒汗
    case error
    /// 第一次见面：蹦起来欢呼，耳朵竖着
    case hello
}

struct MascotArt: View {
    let mascot: Mascot
    @Environment(\.palette) private var palette

    init(_ mascot: Mascot) { self.mascot = mascot }

    var body: some View {
        Canvas { context, size in
            let view = mascot.view, k = min(size.width / view.width, size.height / view.height)
            context.translateBy(x: (size.width - view.width * k) / 2, y: (size.height - view.height * k) / 2)
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -view.minX, y: -view.minY)
            Pen(context: context, scale: k, palette: palette, beat: mascot.beat).draw(mascot)
        }
    }
}

private extension Mascot {
    /// 环的颜色取这一拍的
    var beat: CueBeat {
        switch self {
        case .welcome: .hearing
        case .empty: .thinking
        case .search: .resting
        case .trash: .away
        case .clean: .done
        case .error: .failed
        case .hello: .waiting
        }
    }

    /// 取景（Cue 的画布单位），放进方框里居中
    var view: CGRect {
        switch self {
        case .welcome: CGRect(x: -4, y: -15, width: 120, height: 114)
        case .empty: CGRect(x: -12, y: -23, width: 116, height: 121)
        case .search: CGRect(x: 2, y: 8, width: 100, height: 92)
        case .trash: CGRect(x: -36, y: -4, width: 140, height: 104)
        case .clean: CGRect(x: -4, y: 4, width: 108, height: 96)
        case .error: CGRect(x: -10, y: 6, width: 112, height: 96)
        case .hello: CGRect(x: -4, y: -8, width: 108, height: 104)
        }
    }
}

private struct Pen {
    var context: GraphicsContext
    /// 一个画布单位多少 pt
    let scale: Double
    let palette: Palette
    let beat: CueBeat

    /// Cue 画出来的边长是取景的宽（`Tier.view`）乘 scale，档位按它定，与 `CueLine.draw` 自己算的一致
    var tier: CueLine.Tier { CueLine.Tier(side: scale * CueLine.Tier(side: scale * 100).view.width) }
    var ink: Color { palette.cueInk }
    var paper: Color { palette.cueCard }
    var ring: Color { palette.cue(.ring, beat) }

    func draw(_ mascot: Mascot) {
        switch mascot {
        case .welcome: welcome()
        case .empty: empty()
        case .search: search()
        case .trash: trash()
        case .clean: clean()
        case .error: error()
        case .hello: hello()
        }
    }

    // MARK: 七幅

    private func welcome() {
        let p = CueLine.still(of: .hearing).with([.waves: 0, .ringArc: 0, .eyeLength: 12])
        cue(p)
        let c = CGPoint(x: 88, y: 8)
        let bubble = Path(ellipseIn: CGRect(x: c.x - 21, y: c.y - 16, width: 42, height: 32)).cgPath
        let tail = CGMutablePath()
        tail.addLines(between: [CGPoint(x: c.x + 2, y: c.y + 11), CGPoint(x: c.x + 15, y: c.y + 27), CGPoint(x: c.x + 12, y: c.y + 7)])
        tail.closeSubpath()
        sticker([Part(path: bubble.union(tail), fill: paper, line: ring)])
        dots((-1...1).map { (CGPoint(x: c.x + Double($0) * 10, y: c.y), tier.fine * 0.6) })
    }

    private func empty() {
        let p = CueLine.still(of: .thinking).with([.rot: -5, .tx: 4, .ringX: 50, .ringY: 57, .ringRadiusX: 41, .ringRadiusY: 10, .ringTilt: -10])
        cue(p)
        let c = CGPoint(x: 18, y: 0)
        let puffs: [(Double, Double, Double)] = [(-13, 3, 9), (0, -4, 11.5), (13, 2, 9.5), (-5, 7, 8), (6, 7, 8)]
        let cloud = puffs.dropFirst().reduce(circle(CGPoint(x: c.x + puffs[0].0, y: c.y + puffs[0].1), puffs[0].2)) { cloud, puff in
            cloud.union(circle(CGPoint(x: c.x + puff.0, y: c.y + puff.1), puff.2))
        }
        sticker([Part(path: cloud, fill: paper, line: ink)])
        dots([(CGPoint(x: 37, y: 23), tier.fine * 0.5), (CGPoint(x: 30.5, y: 16.5), tier.fine * 0.7)])
    }

    private func search() {
        let p = CueLine.still(of: .resting).with([.ringArc: 0, .earLift: 1, .gazeX: -1, .eyeLength: 10])
        cue(p)
        let c = CGPoint(x: 62, y: 53), r = 16.0, w = tier.width
        let handle = CGMutablePath(), d = CGPoint(x: cos(Double.pi / 4), y: sin(Double.pi / 4))
        handle.addLines(between: [CGPoint(x: c.x + d.x * (r + w / 2), y: c.y + d.y * (r + w / 2)), CGPoint(x: c.x + d.x * (r + 20), y: c.y + d.y * (r + 20))])
        let rim = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        casing([(handle, w * 1.3), (rim.cgPath, w)])
        var glass = context
        glass.clip(to: rim)
        glass.translateBy(x: c.x, y: c.y)
        glass.scaleBy(x: 1.6, y: 1.6)
        glass.translateBy(x: -c.x, y: -c.y)
        Pen(context: glass, scale: scale * 1.6, palette: palette, beat: beat).cue(p)
        var shine = Path()
        shine.addArc(center: c, radius: 4.5, startAngle: .degrees(195), endAngle: .degrees(250), clockwise: false)
        context.stroke(shine, with: .color(palette.onFill), style: StrokeStyle(lineWidth: tier.fine * 0.6, lineCap: .round))
        context.stroke(Path(handle), with: .color(ink), style: StrokeStyle(lineWidth: w * 1.3, lineCap: .round))
        context.stroke(rim, with: .color(ring), lineWidth: w)
    }

    private func trash() {
        let p = CueLine.still(of: .away).with([.ringArc: 0, .rot: -7, .tx: 8])
        let x = -4.0, ringY = 70.0
        let hoop = { (t: Double) in CGPoint(x: x + 25 * cos(t), y: ringY + 7 * sin(t) - 2.5 * cos(t)) }
        let back = CGMutablePath(), front = CGMutablePath()
        back.addLines(between: (0...30).map { hoop(.pi + .pi * Double($0) / 30) })
        front.addLines(between: (0...30).map { hoop(.pi * Double($0) / 30) })
        let body = CueLine.roundPoly([CGPoint(x: x - 19, y: 48), CGPoint(x: x + 19, y: 48), CGPoint(x: x + 15, y: CueLine.ground), CGPoint(x: x - 15, y: CueLine.ground)], [3, 3, 7, 7])
        let lid = CueLine.roundPoly([CGPoint(x: x - 22, y: 48), CGPoint(x: x - 21, y: 40), CGPoint(x: x + 21, y: 40), CGPoint(x: x + 22, y: 48)], [2, 4, 4, 2])
        let knob = CueLine.roundPoly([CGPoint(x: x - 7, y: 40), CGPoint(x: x - 7, y: 33), CGPoint(x: x + 7, y: 33), CGPoint(x: x + 7, y: 40)], [1, 3.5, 3.5, 1])
        let ribs = CGMutablePath()
        for dx in [-7.0, 7] { ribs.addLines(between: [CGPoint(x: x + dx, y: 56), CGPoint(x: x + dx * 0.85, y: 84)]) }
        sticker([Part(path: back, line: ring)])
        sticker([Part(path: knob, fill: palette.cueFlap, line: ink), Part(path: body, fill: paper, line: ink), Part(path: lid, fill: palette.cueFlap, line: ink)])
        context.stroke(Path(ribs), with: .color(ink), style: StrokeStyle(lineWidth: tier.fine, lineCap: .round))
        sticker([Part(path: front, line: ring)])
        cue(p)
    }

    private func clean() {
        let p = CueLine.still(of: .done).with([.ty: -3, .burst: 0, .legLength: 9, .ringX: 50, .ringY: 57, .ringRadiusX: 41, .ringRadiusY: 10, .ringTilt: -10, .ringFollow: 1])
        cue(p)
        let center = CGPoint(x: p[.ringX] + p[.tx], y: p[.ringY] + p[.ty]), tilt = p[.ringTilt] * .pi / 180
        func on(_ t: Double) -> CGPoint {
            let q = CGPoint(x: p[.ringRadiusX] * cos(t), y: p[.ringRadiusY] * sin(t))
            return CGPoint(x: center.x + q.x * cos(tilt) - q.y * sin(tilt), y: center.y + q.x * sin(tilt) + q.y * cos(tilt))
        }
        let glint = CGMutablePath()
        glint.addLines(between: (0...8).map { on(0.62 * .pi + 0.1 * .pi * Double($0) / 8) })
        glint.move(to: on(0.78 * .pi))
        glint.addLines(between: (0...4).map { on(0.78 * .pi + 0.035 * .pi * Double($0) / 4) })
        context.stroke(Path(glint), with: .color(palette.onFill), style: StrokeStyle(lineWidth: tier.width * 0.32, lineCap: .round))
        stars([(CGPoint(x: 90, y: 16), 10), (CGPoint(x: 8, y: 30), 7), (CGPoint(x: 95, y: 44), 5)])
    }

    private func error() {
        let p = CueLine.still(of: .failed).with([.ringHang: 20])
        cue(p)
        let drop = CGMutablePath(), d = CGPoint(x: 14, y: 28)
        drop.move(to: CGPoint(x: d.x, y: d.y - 10))
        drop.addCurve(to: CGPoint(x: d.x, y: d.y + 7), control1: CGPoint(x: d.x + 8, y: d.y), control2: CGPoint(x: d.x + 8, y: d.y + 7))
        drop.addCurve(to: CGPoint(x: d.x, y: d.y - 10), control1: CGPoint(x: d.x - 8, y: d.y + 7), control2: CGPoint(x: d.x - 8, y: d.y))
        sticker([Part(path: drop, fill: palette.cueCalm, line: ink, width: tier.fine)])
    }

    private func hello() {
        cue(CueLine.still(of: .resting).with([.ty: -10, .rot: -6, .legLength: 7, .legSplay: 3, .legLiftL: 3, .earLift: 1.7, .earTwist: 20, .eyeLength: 12, .gazeY: -1,
                                              .burst: 1, .ringFollow: 0.25, .ringTilt: -16]))
    }

    // MARK: 笔

    /// 照 p 画 Cue：画布单位换回 `CueLine.draw` 要的 pt，它再按自己的取景缩回来
    func cue(_ p: CueLine.Params) {
        var c = context
        c.translateBy(x: tier.view.minX, y: tier.view.minY)
        c.scaleBy(x: 1 / scale, y: 1 / scale)
        CueLine.draw(p, beat, at: CueLine.still(beat), in: &c, side: scale * tier.view.width, palette: palette)
    }

    private struct Part {
        let path: CGPath
        var fill: Color?
        let line: Color
        var width: Double?
    }

    /// 一组贴在一起的形状：先一圈纸色贴边（整组一起，组内不互相切开），再各自填色、描线
    private func sticker(_ parts: [Part]) {
        casing(parts.map { ($0.path, $0.width ?? tier.width) })
        for part in parts {
            let path = Path(part.path)
            if let fill = part.fill { context.fill(path, with: .color(fill)) }
            context.stroke(path, with: .color(part.line), style: StrokeStyle(lineWidth: part.width ?? tier.width, lineCap: .round, lineJoin: .round))
        }
    }

    private func casing(_ paths: [(CGPath, Double)]) {
        for (path, width) in paths {
            context.stroke(Path(path), with: .color(paper), style: StrokeStyle(lineWidth: width + 2 * tier.casing, lineCap: .round, lineJoin: .round))
        }
    }

    private func circle(_ c: CGPoint, _ r: Double) -> CGPath {
        Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).cgPath
    }

    /// 实心墨点，外面一圈贴边
    private func dots(_ dots: [(CGPoint, Double)]) {
        for (c, r) in dots { context.fill(Path(circle(c, r + tier.casing)), with: .color(paper)) }
        for (c, r) in dots { context.fill(Path(circle(c, r)), with: .color(ink)) }
    }

    /// 四角的闪光：实心墨色，外面一圈贴边
    private func stars(_ stars: [(CGPoint, Double)]) {
        let paths = stars.map { c, r in
            let path = CGMutablePath(), pinch = r * 0.16
            let tips = [CGPoint(x: 0, y: -r), CGPoint(x: r, y: 0), CGPoint(x: 0, y: r), CGPoint(x: -r, y: 0)]
            let waists = [CGPoint(x: pinch, y: -pinch), CGPoint(x: pinch, y: pinch), CGPoint(x: -pinch, y: pinch), CGPoint(x: -pinch, y: -pinch)]
            path.move(to: CGPoint(x: c.x + tips[0].x, y: c.y + tips[0].y))
            for i in 0..<4 {
                let next = tips[(i + 1) % 4]
                path.addQuadCurve(to: CGPoint(x: c.x + next.x, y: c.y + next.y), control: CGPoint(x: c.x + waists[i].x, y: c.y + waists[i].y))
            }
            path.closeSubpath()
            return Path(path)
        }
        for path in paths { context.stroke(path, with: .color(paper), style: StrokeStyle(lineWidth: 2 * tier.casing + tier.fine * 0.6, lineJoin: .round)) }
        for path in paths {
            context.fill(path, with: .color(ink))
            context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: tier.fine * 0.6, lineJoin: .round))
        }
    }
}

private extension CueLine.Params {
    func with(_ pairs: [Key: Double]) -> Self {
        var p = self
        for (key, value) in pairs { p[key] = value }
        return p
    }
}
