"""看板列头（`BoardLaneMark`）自绘的那几条中线，与同名图标同一份几何。"""
from .geometry import G, Line
from .rounded import base, statuses
from .rounded.shared import WIDTH


def swift_geometry():
    """静动共用同一份中线，生成编译期 CoreGraphics；没有运行时 SVG 解析。"""
    fmt = lambda n: f"{n:.12g}"
    paths = {"heartbeat":base.centerlines("session")[0],"question":[statuses.question()],"check":base.centerlines("done")[0]}
    result = ["import CoreGraphics","",
              "nonisolated enum InkStateGeometry {",f"    static let heartbeatStrokeRatio: CGFloat = {fmt(WIDTH['Regular']/24)}",""]
    for name,opened in paths.items():
        result += [f"    static func {name}(in rect: CGRect) -> CGPath {{","        let path = CGMutablePath()"]
        for path in opened:
            x,y = path[0].start()
            result.append(f"        path.move(to: CGPoint(x: {fmt(x/G)}, y: {fmt(y/G)}))")
            for s in path:
                if isinstance(s,Line):
                    result.append(f"        path.addLine(to: CGPoint(x: {fmt(s.b[0]/G)}, y: {fmt(s.b[1]/G)}))")
                else:
                    result.append(f"        path.addArc(center: CGPoint(x: {fmt(s.c[0]/G)}, y: {fmt(s.c[1]/G)}), radius: {fmt(s.r/G)}, startAngle: {fmt(s.a0)}, endAngle: {fmt(s.a0+s.sweep)}, clockwise: {str(s.sweep<0).lower()})")
        result += ["        let mapped = CGMutablePath()","        mapped.addPath(path, transform: CGAffineTransform(a: rect.width / 24, b: 0, c: 0, d: rect.height / 24, tx: rect.midX, ty: rect.midY))","        return mapped","    }",""]
    # 圆点与符号 fill 使用同一来源，而不是把圆轮廓再描一遍变成空心点。
    dot_ = statuses.fills("question",WIDTH["Regular"])[0][0]
    x,y,r = dot_.c[0]/G,dot_.c[1]/G,dot_.r/G
    result += ["    static func questionDot(in rect: CGRect) -> CGRect {",
               f"        CGRect(x: rect.midX + rect.width * {fmt((x-r)/24)}, y: rect.midY + rect.height * {fmt((y-r)/24)}, width: rect.width * {fmt(2*r/24)}, height: rect.height * {fmt(2*r/24)})",
               "    }",""]
    result[-1:] = ["}", ""]
    return "\n".join(result)
