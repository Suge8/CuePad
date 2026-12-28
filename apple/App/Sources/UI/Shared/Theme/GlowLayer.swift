import QuartzCore
import SwiftUI

/// Cue 刚记下的那一条记忆，左沿透进来的一片网点光：从左沿往里散成一粒粒，不动。
struct GlowLayer {
    let color: Color

    private static let levels: [Float] = [0, 0.38, 1]

    /// 光源在左沿外、半高处：近处一片亮，往里、往上下两头散开
    private static func draw(color: Color.Resolved, columns: Int, rows: Int, pixels: Int) -> CGImage {
        DotField.paint(columns: columns, rows: rows, pixels: pixels, color: color, levels: levels) { x, y in
            let off = abs((Double(y) + 0.5) / Double(rows) * 2 - 1), depth = (Double(x) + 0.5) / (Double(columns) * 0.9 * (1 - 0.8 * pow(off, 2.2)))
            guard depth < 1 else { return nil }
            let level = DotField.level(1.15 * pow(1 - depth, 1.35), x, y)
            return level > 0 ? level : nil
        }
    }

    final class Host: LoopHost {
        private let ground = CALayer()
        private var color: Color.Resolved?
        /// 图是按多少格画的；换了颜色要重画时是 nil
        private var drawn: (columns: Int, rows: Int)?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            ground.magnificationFilter = .nearest
            root.addSublayer(ground)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ color: Color.Resolved) {
            guard color != self.color else { return }
            self.color = color
            drawn = nil
            setNeedsLayout()
        }

        override func place() {
            guard let color, bounds.width > 0, bounds.height > 0 else { return }
            let columns = Int(bounds.width / DotField.cell), rows = Int(bounds.height / DotField.cell)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let size = CGSize(width: CGFloat(columns) * DotField.cell, height: CGFloat(rows) * DotField.cell)
            ground.frame = CGRect(origin: CGPoint(x: 0, y: ((bounds.height - size.height) / 2 * displayScale).rounded() / displayScale), size: size)
            if let drawn, drawn == (columns, rows) { return }
            drawn = (columns, rows)
            ground.contents = GlowLayer.draw(color: color, columns: columns, rows: rows, pixels: Int(DotField.cell * displayScale))
        }
    }
}

#if os(iOS)
extension GlowLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(color.resolve(in: context.environment)) }
}
#else
extension GlowLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(color.resolve(in: context.environment)) }
}
#endif
