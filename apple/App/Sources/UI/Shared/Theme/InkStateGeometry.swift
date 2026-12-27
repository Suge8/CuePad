import CoreGraphics

nonisolated enum InkStateGeometry {
    static let heartbeatStrokeRatio: CGFloat = 0.1

    static func heartbeat(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -10, y: 1))
        path.addLine(to: CGPoint(x: -7.05503385277, y: 1))
        path.addArc(center: CGPoint(x: -7.05503385277, y: -0.6), radius: 1.6, startAngle: 1.57079632679, endAngle: 0.404891786285, clockwise: true)
        path.addLine(to: CGPoint(x: -4.71758892212, y: -1.99229251504))
        path.addArc(center: CGPoint(x: -3.2469568741, y: -1.36202163732), radius: 1.6, startAngle: -2.7367008673, endAngle: -0.298498931586, clockwise: false)
        path.addLine(to: CGPoint(x: -0.174412235004, y: 3.18316023624))
        path.addArc(center: CGPoint(x: 1.35483417895, y: 2.7126228781), radius: 1.6, startAngle: 2.843093722, endAngle: 0.463647609001, clockwise: true)
        path.addLine(to: CGPoint(x: 3.5577708764, y: 1.8844582472))
        path.addArc(center: CGPoint(x: 4.988854382, y: 2.6), radius: 1.6, startAngle: -2.67794504459, endAngle: -1.57079632679, clockwise: false)
        path.addLine(to: CGPoint(x: 9, y: 1))
        let mapped = CGMutablePath()
        mapped.addPath(path, transform: CGAffineTransform(a: rect.width / 24, b: 0, c: 0, d: rect.height / 24, tx: rect.midX, ty: rect.midY))
        return mapped
    }

    static func question(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -4.6, y: -3.6))
        path.addLine(to: CGPoint(x: -4.47305686975, y: -4.36888320101))
        path.addArc(center: CGPoint(x: -0.174235143827, y: -3.65914486162), radius: 4.35701695449, startAngle: -2.97796803622, endAngle: -2.65071880147, clockwise: false)
        path.addLine(to: CGPoint(x: -3.98708165384, y: -5.76859208925))
        path.addArc(center: CGPoint(x: -0.160867677183, y: -3.7234381102), radius: 4.33849837999, startAngle: -2.65071880147, endAngle: -2.32346956672, clockwise: false)
        path.addLine(to: CGPoint(x: -3.07953004276, y: -6.93406779089))
        path.addArc(center: CGPoint(x: -0.107449850283, y: -3.76081006513), radius: 4.34773794802, startAngle: -2.32346956672, endAngle: -1.99622033197, clockwise: false)
        path.addLine(to: CGPoint(x: -1.84370628541, y: -7.74732551601))
        path.addArc(center: CGPoint(x: -0.0512648122268, y: -3.79132288387), radius: 4.34313288541, startAngle: -1.99622033197, endAngle: -1.66897109722, clockwise: false)
        path.addLine(to: CGPoint(x: -0.413124248067, y: -8.11983028843))
        path.addArc(center: CGPoint(x: 0.0128023047411, y: -3.79532542516), radius: 4.34542929304, startAngle: -1.66897109722, endAngle: -1.34172186247, clockwise: false)
        path.addLine(to: CGPoint(x: 1.06183611104, y: -8.01271499685))
        path.addArc(center: CGPoint(x: 0.0753522338023, y: -3.7819163848), radius: 4.34428444462, startAngle: -1.34172186247, endAngle: -1.01447262772, clockwise: false)
        path.addLine(to: CGPoint(x: 2.4238253232, y: -7.43726651875))
        path.addArc(center: CGPoint(x: 0.129446938838, y: -3.74760594417), radius: 4.34485527103, startAngle: -1.01447262772, endAngle: -0.687223392973, clockwise: false)
        path.addLine(to: CGPoint(x: 3.52867193361, y: -6.45447384395))
        path.addArc(center: CGPoint(x: 0.170273387902, y: -3.69830738634), radius: 4.34457067313, startAngle: -0.687223392973, endAngle: -0.359974158224, clockwise: false)
        path.addLine(to: CGPoint(x: 4.25893806489, y: -5.16875479288))
        path.addArc(center: CGPoint(x: 0.192695820361, y: -3.63832958181), radius: 4.34471257022, startAngle: -0.359974158224, endAngle: -0.0327249234749, clockwise: false)
        path.addLine(to: CGPoint(x: 4.53717685728, y: -3.7164987307))
        path.addArc(center: CGPoint(x: 0.194861209734, y: -3.57434603506), radius: 4.34464182319, startAngle: -0.0327249234749, endAngle: 0.294524311274, clockwise: false)
        path.addLine(to: CGPoint(x: 4.33502294461, y: -2.25579878599))
        path.addArc(center: CGPoint(x: 0.153775415092, y: -3.52416635741), radius: 4.36939208578, startAngle: 0.294524311274, endAngle: 0.621773546023, clockwise: false)
        path.addLine(to: CGPoint(x: 3.48109828519, y: -0.666050533909))
        path.addArc(center: CGPoint(x: 1.53026624217, y: -2.06399700639), radius: 2.4, startAngle: 0.621773546023, endAngle: 0.94568660318, clockwise: false)
        path.addLine(to: CGPoint(x: 0.995552997064, y: 1.2815578921))
        path.addArc(center: CGPoint(x: 2.4, y: 3.22771528962), radius: 2.4, startAngle: -2.19590605041, endAngle: -3.14159265359, clockwise: true)
        path.addLine(to: CGPoint(x: 0, y: 3.6))
        let mapped = CGMutablePath()
        mapped.addPath(path, transform: CGAffineTransform(a: rect.width / 24, b: 0, c: 0, d: rect.height / 24, tx: rect.midX, ty: rect.midY))
        return mapped
    }

    static func check(in rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: -8, y: 0))
        path.addLine(to: CGPoint(x: -3, y: 5))
        path.addLine(to: CGPoint(x: 8, y: -7))
        let mapped = CGMutablePath()
        mapped.addPath(path, transform: CGAffineTransform(a: rect.width / 24, b: 0, c: 0, d: rect.height / 24, tx: rect.midX, ty: rect.midY))
        return mapped
    }

    static func questionDot(in rect: CGRect) -> CGRect {
        CGRect(x: rect.midX + rect.width * -0.06, y: rect.midY + rect.height * 0.269166666667, width: rect.width * 0.12, height: rect.height * 0.12)
    }
}
