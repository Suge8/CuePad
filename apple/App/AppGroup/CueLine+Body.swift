import CoreGraphics
import Foundation

/// 身体与环的几何：卡片的尺寸与轮廓、身体里的点怎样摆到画布上、眼心与环上的点。
/// 画头像（`CueLine.drawing`）与空态插图的道具向这里要位置，不各自写死
nonisolated extension CueLine {
    /// 卡片宽、高、右上折角的边长、圆角半径，卡片底边中点在画布上的位置
    static let (cardW, cardH, fold, corner, x0, y0) = (62.0, 62.0, 22.0, 17.0, 50.0, 84.0)
    /// 出错时环断开的两处（环上的参数）
    static let breaks = (0.6 * Double.pi, 1.35 * Double.pi)

    /// 卡片的宽高：身体里的点以卡片底边中点为原点、y 朝下，头顶是 (0, -card.height)
    static var card: CGSize { CGSize(width: cardW, height: cardH) }

    /// 卡片的轮廓：身体里的各角（右上切掉的一角是耳朵）与各角的圆角半径，`roundPoly` 画
    static var cardCorners: (points: [CGPoint], radii: [Double]) {
        let hw = cardW / 2
        return ([CGPoint(x: -hw, y: 0), CGPoint(x: -hw, y: -cardH), CGPoint(x: hw - fold, y: -cardH), CGPoint(x: hw, y: -cardH + fold), CGPoint(x: hw, y: 0)],
                [corner, corner, 2.5, 2.5, corner])
    }

    /// 身体里的点照 p 摆到画布上：先横竖缩放、斜切，再转，再挪
    static func canvas(_ q: CGPoint, _ p: Params) -> CGPoint {
        let s = tan(p[.skew] * .pi / 180), a = p[.rot] * .pi / 180
        let u = q.x * p[.sx] - q.y * p[.sy] * s, v = q.y * p[.sy]
        return CGPoint(x: x0 + p[.tx] + u * cos(a) - v * sin(a), y: y0 + p[.ty] + u * sin(a) + v * cos(a))
    }

    /// 眼的中心在身体里的位置：side 是 -1 左眼、1 右眼
    static func eye(_ side: Double, _ p: Params) -> CGPoint { CGPoint(x: side * p[.eyeGap] + p[.gazeX], y: p[.eyeY] + p[.gazeY]) }

    /// 环心在画布上的位置
    static func ringCenter(_ p: Params) -> CGPoint { CGPoint(x: p[.ringX] + p[.tx] * p[.ringFollow], y: p[.ringY] + p[.ty] * p[.ringFollow]) }

    /// 环上参数 t（弧度，π/2 是前中点）在画布上的位置
    static func ring(_ t: Double, _ p: Params) -> CGPoint {
        let c = ringCenter(p), a = p[.ringTilt] * .pi / 180, x = p[.ringRadiusX] * cos(t), y = p[.ringRadiusY] * sin(t)
        return CGPoint(x: c.x + x * cos(a) - y * sin(a), y: c.y + x * sin(a) + y * cos(a))
    }
}
