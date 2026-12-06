import SwiftUI

/// 空态插图：头像 Cue（`CueLine.draw`，同一份几何）摆个姿势，环变成这一幅的道具。
/// 道具在 Cue 的画布单位里画（100×100、y 朝下），线宽、贴边取 Cue 这一档的（`CueLine.Tier`），头像的画法变了道具跟着变
enum Mascot: CaseIterable {
    /// 还没说过话：环变成一个只有省略号的话泡，它竖起耳朵等你开口
    case welcome
    /// 还没记住什么：身后斜着一张虚线画的空卡片（一叠里下一张的位置还空着），它歪头回看
    case empty
    /// 没找到：环举到眼前成了放大镜，镜里那只眼变大
    case search
    /// 废纸篓是空的：它从空桶里探出半截，桶盖歪戴在头上，环套在桶身上
    case trash
    /// 都收拾好了：环擦得发亮，四周闪着
    case clean
    /// 出错：环断了，冒汗
    case error
    /// 第一次见面：歪过来眨一只眼，旁边一颗小星
    case hello
}

struct MascotArt: View {
    let mascot: Mascot
    @Environment(\.palette) private var palette

    init(_ mascot: Mascot) { self.mascot = mascot }

    var body: some View {
        Canvas { context, size in
            let view = CGRect(origin: mascot.origin, size: CGSize(width: Mascot.side, height: Mascot.side)), k = min(size.width, size.height) / Mascot.side
            context.translateBy(x: (size.width - view.width * k) / 2, y: (size.height - view.height * k) / 2)
            context.scaleBy(x: k, y: k)
            context.translateBy(x: -view.minX, y: -view.minY)
            Pen(context: context, scale: k, palette: palette, beat: mascot.beat).draw(mascot)
        }
    }
}

private extension Mascot {
    /// 环的颜色取这一拍的：没事的蓝是平常（空着、搜索、空桶、打招呼），在听、做完、出错各说各的
    var beat: CueBeat {
        switch self {
        case .welcome: .hearing
        case .empty, .search, .trash, .hello: .resting
        case .clean: .done
        case .error: .failed
        }
    }

    /// 七幅取景一样大（Cue 的画布单位），Cue 在一排里一样大；各幅只挪取景的左上角
    static let side = 114.0

    var origin: CGPoint {
        switch self {
        case .welcome: CGPoint(x: 3, y: -13)
        case .empty: CGPoint(x: -4, y: -8)
        case .search: CGPoint(x: 0, y: -4)
        case .trash: CGPoint(x: -7, y: 2)
        case .clean: CGPoint(x: -6, y: -8)
        case .error: CGPoint(x: -12, y: -1)
        case .hello: CGPoint(x: -4, y: -8)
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
        ground(under: p)
        cue(p)
        let c = CGPoint(x: 88, y: 9)
        let bubble = Path(ellipseIn: CGRect(x: c.x - 21, y: c.y - 15, width: 42, height: 30)).cgPath
        let tail = CGMutablePath()
        tail.addLines(between: [CGPoint(x: c.x + 2, y: c.y + 11), CGPoint(x: c.x + 15, y: c.y + 27), CGPoint(x: c.x + 12, y: c.y + 7)])
        tail.closeSubpath()
        sticker([Part(path: bubble.union(tail), fill: paper, line: ring)])
        dots((-1...1).map { (CGPoint(x: c.x + Double($0) * 10, y: c.y), tier.fine * 0.6) })
        shine(from: 1.1 * .pi) { t in CGPoint(x: c.x + 21 * cos(t), y: c.y + 15 * sin(t)) }
    }

    private func empty() {
        let (points, radii) = CueLine.cardCorners
        let outline = CueLine.roundPoly(points, radii)
        var place = CGAffineTransform(rotationAngle: -3 * .pi / 180).concatenating(CGAffineTransform(translationX: 76, y: 64))
        context.stroke(Path(outline.copy(using: &place)!), with: .color(palette.ink3),
                       style: StrokeStyle(lineWidth: tier.width, lineCap: .round, lineJoin: .round, dash: [tier.width * 1.1, tier.width * 1.2]))
        let p = CueLine.still(of: .resting).with([.rot: -8, .tx: -6, .gazeX: 3, .gazeY: -3, .browShown: 1])
        ground(under: p)
        cue(p)
        shine { CueLine.ring($0, p) }
    }

    private func search() {
        let p = CueLine.still(of: .resting).with([.ringArc: 0, .earLift: 1, .gazeX: 3, .eyeLength: 10])
        ground(under: p)
        cue(p)
        let eye = CueLine.canvas(CueLine.eye(1, p), p)
        let c = CGPoint(x: eye.x + 4, y: eye.y - 1), r = 16.0, w = tier.width
        let handle = CGMutablePath(), d = CGPoint(x: cos(Double.pi / 4), y: sin(Double.pi / 4))
        handle.addLines(between: [CGPoint(x: c.x + d.x * (r + w / 2), y: c.y + d.y * (r + w / 2)), CGPoint(x: c.x + d.x * (r + 18), y: c.y + d.y * (r + 18))])
        let rim = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        casing([(handle, w * 1.3), (rim.cgPath, w)])
        var glass = context
        glass.clip(to: rim)
        glass.translateBy(x: c.x, y: c.y)
        glass.scaleBy(x: 1.6, y: 1.6)
        glass.translateBy(x: -eye.x, y: -eye.y)
        Pen(context: glass, scale: scale * 1.6, palette: palette, beat: beat).cue(p)
        var catchlight = Path()
        catchlight.addArc(center: c, radius: 4.5, startAngle: .degrees(195), endAngle: .degrees(250), clockwise: false)
        context.stroke(catchlight, with: .color(palette.onFill), style: StrokeStyle(lineWidth: tier.fine * 0.6, lineCap: .round))
        context.stroke(Path(handle), with: .color(ink), style: StrokeStyle(lineWidth: w * 1.3, lineCap: .round))
        context.stroke(rim, with: .color(ring), lineWidth: w)
        let inner = r - w / 2
        context.stroke(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: 2 * inner, height: 2 * inner)), with: .color(ink), lineWidth: tier.fine * 0.45)
        shine(from: 1.1 * .pi) { t in CGPoint(x: c.x + r * cos(t), y: c.y + r * sin(t)) }
    }

    private func trash() {
        let p = CueLine.still(of: .resting).with([.ringArc: 0, .ty: 2, .rot: 4, .earLift: 1, .eyeLength: 11, .gazeX: -2, .gazeY: 1])
        let rim = CGPoint(x: 50, y: 63), rx = 35.0, ry = 6.5, bottom = 108.0, foot = 25.0
        func edge(_ t: Double) -> CGPoint { CGPoint(x: rim.x + rx * cos(t), y: rim.y + ry * sin(t)) }
        let mouth = Path(ellipseIn: CGRect(x: rim.x - rx, y: rim.y - ry, width: 2 * rx, height: 2 * ry)).cgPath
        let can = CGMutablePath()
        can.addLines(between: (0...30).map { edge(.pi - .pi * Double($0) / 30) })
        can.addLine(to: CGPoint(x: rim.x + foot + 1, y: bottom - 5))
        can.addQuadCurve(to: CGPoint(x: rim.x + foot - 5, y: bottom), control: CGPoint(x: rim.x + foot, y: bottom))
        can.addLine(to: CGPoint(x: rim.x - foot + 5, y: bottom))
        can.addQuadCurve(to: CGPoint(x: rim.x - foot - 1, y: bottom - 5), control: CGPoint(x: rim.x - foot, y: bottom))
        can.closeSubpath()
        let ribs = CGMutablePath()
        for dx in [-12.0, 0, 12] { ribs.addLines(between: [CGPoint(x: rim.x + dx, y: rim.y + ry + 8), CGPoint(x: rim.x + dx * 0.8, y: bottom - 8)]) }
        func hoop(_ t: Double) -> CGPoint { CGPoint(x: rim.x + 40 * cos(t), y: 88 + 7 * sin(t) - 3 * cos(t)) }
        let back = CueLine.line((0...30).map { hoop(.pi + .pi * Double($0) / 30) }), front = CueLine.line((0...30).map { hoop(.pi * Double($0) / 30) })

        ground(at: CGPoint(x: rim.x, y: bottom), rx: rx + 6)
        sticker([Part(path: mouth, fill: palette.cueFlap, line: ink)])
        cue(p)
        sticker([Part(path: back, line: ring)])
        sticker([Part(path: can, fill: paper, line: ink)])
        context.stroke(Path(ribs), with: .color(ink), style: StrokeStyle(lineWidth: tier.fine, lineCap: .round))
        sticker([Part(path: front, line: ring)])
        shine(hoop)

        let band = Path(ellipseIn: CGRect(x: -27, y: -11, width: 54, height: 15)).cgPath
        let lid = Path(ellipseIn: CGRect(x: -27, y: -16, width: 54, height: 15)).cgPath
        let knob = CueLine.roundPoly([CGPoint(x: -6, y: -8), CGPoint(x: -6, y: -19), CGPoint(x: 6, y: -19), CGPoint(x: 6, y: -8)], [1, 3.5, 3.5, 1])
        let head = CueLine.canvas(CGPoint(x: -8, y: -CueLine.card.height), p)
        var worn = CGAffineTransform(rotationAngle: -14 * .pi / 180).concatenating(CGAffineTransform(translationX: head.x, y: head.y + 4))
        sticker([Part(path: band.copy(using: &worn)!, fill: palette.cueFlap, line: ink), Part(path: lid.copy(using: &worn)!, fill: paper, line: ink), Part(path: knob.copy(using: &worn)!, fill: palette.cueFlap, line: ink)])
        shine(from: 1.05 * .pi) { t in CGPoint(x: 27 * cos(t), y: -8.5 + 7.5 * sin(t)).applying(worn) }
    }

    private func clean() {
        let p = CueLine.still(of: .done).with([.ty: -3, .burst: 0, .legLength: 9, .ringX: 50, .ringY: 57, .ringRadiusX: 41, .ringRadiusY: 10, .ringTilt: -10, .ringFollow: 1])
        ground(under: p)
        cue(p)
        shine { CueLine.ring($0, p) }
        stars([(CGPoint(x: 90, y: 16), 10), (CGPoint(x: 8, y: 30), 7), (CGPoint(x: 95, y: 44), 5)])
    }

    private func error() {
        let p = CueLine.still(of: .failed).with([.ringHang: 20])
        ground(under: p)
        cue(p)
        shine(from: 0.42 * .pi, backward: true) { CueLine.ring($0, p) }
        let drop = CGMutablePath(), d = CueLine.canvas(CGPoint(x: -CueLine.card.width / 2 - 9, y: -CueLine.card.height + 2), p)
        drop.move(to: CGPoint(x: d.x, y: d.y - 10))
        drop.addCurve(to: CGPoint(x: d.x, y: d.y + 7), control1: CGPoint(x: d.x + 8, y: d.y), control2: CGPoint(x: d.x + 8, y: d.y + 7))
        drop.addCurve(to: CGPoint(x: d.x, y: d.y - 10), control1: CGPoint(x: d.x - 8, y: d.y + 7), control2: CGPoint(x: d.x - 8, y: d.y))
        sticker([Part(path: drop, fill: palette.cueCalm, line: ink, width: tier.fine)])
        context.stroke(Path(CueLine.line([CGPoint(x: d.x - 2.4, y: d.y - 1), CGPoint(x: d.x - 2.4, y: d.y + 2.5)])), with: .color(palette.onFill),
                       style: StrokeStyle(lineWidth: tier.fine * 0.45, lineCap: .round))
    }

    private func hello() {
        let p = CueLine.still(of: .resting).with([.rot: -9, .ty: -2, .earLift: 1.7, .earTwist: -10, .eyeLength: 12, .eyeScaleR: 0, .ringY: 64, .ringTilt: -4])
        ground(under: p)
        cue(p)
        shine { CueLine.ring($0, p) }
        let shut = CueLine.pose(.done), a = p[.rot] * .pi / 180
        let arc = CueLine.stick(shut[.eyeLength], shut[.eyeAngle], shut[.eyeBend], shut[.eyeSharp])
        // 右眼缩到长度 0 时 CueLine 仍画出一个圆点（圆头线帽）：眨眼那道弧的顶点压在它上面盖住
        let eye = CueLine.canvas(CueLine.eye(1, p), p), apex = arc[arc.count / 2]
        let wink = arc.map { q in
            let d = CGPoint(x: q.x - apex.x, y: q.y - apex.y - 1.5)
            return CGPoint(x: eye.x + d.x * cos(a) - d.y * sin(a), y: eye.y + d.x * sin(a) + d.y * cos(a))
        }
        context.stroke(Path(CueLine.line(wink)), with: .color(ink), style: StrokeStyle(lineWidth: tier.eye, lineCap: .round, lineJoin: .round))
        stars([(CGPoint(x: 97, y: 38), 7)])
    }

    // MARK: 笔

    /// 脚下一块实色的地影：插图站在页面上，不浮着
    private func ground(at c: CGPoint, rx: Double) {
        let ry = tier.width * 0.65
        context.fill(Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - ry + tier.width * 0.3, width: 2 * rx, height: 2 * ry)), with: .color(palette.cueGround))
    }

    /// Cue 站在地面上：地影的中心在身体底边中点的正下方，宽同卡片
    private func ground(under p: CueLine.Params) {
        ground(at: CGPoint(x: CueLine.canvas(.zero, p).x, y: CueLine.ground), rx: CueLine.card.width / 2)
    }

    /// 粗线（环、镜框、话泡、桶盖）上的高光：一长一短两道白，光从左上来。along 是这条线上参数 t 处的点，t 从 from 起往 t 增大走（backward 往回走）
    private func shine(from: Double = 0.62 * .pi, backward: Bool = false, _ along: (Double) -> CGPoint) {
        let sign = backward ? -1.0 : 1
        let long = (0...10).map { along(from + sign * 0.12 * .pi * Double($0) / 10) }
        let short = (0...3).map { along(from + sign * (0.16 + 0.03 * Double($0) / 3) * .pi) }
        for stroke in [long, short] {
            context.stroke(Path(CueLine.line(stroke)), with: .color(palette.onFill), style: StrokeStyle(lineWidth: tier.width * 0.3, lineCap: .round))
        }
    }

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
