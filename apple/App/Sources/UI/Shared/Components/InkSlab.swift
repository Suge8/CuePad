import SwiftUI

/// 额度表的一格墨块：实心墨的长度是剩余比例，边是硬的；剩余百分数压在左下，被墨盖住的部分反白。
/// 数字可以被墨边切开，小号的 % 与右上那一个时刻整个落在墨内或墨外（`InkFace` 排）。读数不确定时整格铺网点，旧数淡着写。
struct InkSlab: View {
    let window: QuotaMeter.Window?
    let certain: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var grown = false

    static var unknown: InkSlab { InkSlab(window: nil, certain: false) }

    var body: some View {
        let slab = RoundedRectangle(cornerRadius: Radius.block, style: .continuous)
        let fill = certain && grown ? window?.left ?? 0 : 0
        ZStack {
            if certain {
                slab.fill(palette.fill)
                face(on: false, fill: fill)
                InkFill(fraction: fill).fill(inkColor)
                face(on: true, fill: fill).mask { InkFill(fraction: fill) }
            } else {
                HalftoneDots().fill(palette.track)
                if window != nil { face(on: false, fill: 0) }
            }
        }
        .clipShape(slab)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.spatial(Motion.travel, reduceMotion: reduceMotion), value: window?.left)
        .onAppear {
            guard certain else { return }
            if reduceMotion { grown = true } else { withAnimation(Motion.travel) { grown = true } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.map { Text($0.spoken) } ?? Text("没有读数"))
    }

    private var critical: Bool { window?.level == .critical }
    private var inkColor: Color { critical ? palette.failure : palette.ink }

    private func face(on ink: Bool, fill: Double) -> some View {
        let points = certain && !grown ? 0 : window?.points ?? 0
        let numberInk = ink ? palette.paper : certain ? palette.ink : palette.ink3
        return InkFace(fraction: fill) {
            Text(verbatim: "\(points)").font(Typography.quotaNumber).contentTransition(.numericText(value: Double(points)))
                .foregroundStyle(numberInk)
            Text(verbatim: "%").font(Typography.captionBold).foregroundStyle(numberInk)
            if certain, let due = window?.due { dueText(due, ink: ink) } else { Color.clear.frame(width: 0, height: 0) }
        }
        .lineLimit(1)
    }

    private func dueText(_ due: QuotaMeter.Window.Due, ink: Bool) -> some View {
        let text: String, tone: Color
        switch due {
        case .runsOut(let at): (text, tone) = (at, critical ? palette.failure : palette.waiting)
        case .returns(let at): (text, tone) = (at, palette.ink)
        case .resets(let at): (text, tone) = (at, palette.ink3)
        }
        return Text(verbatim: text).font(Typography.caption2Bold)
            .foregroundStyle(ink ? palette.paper : tone)
            .minimumScaleFactor(0.7)
    }
}

/// 墨：从左边长到 `fraction`，右端是小圆角的硬边；格子的大圆角由外面裁
nonisolated private struct InkFill: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = rect.width * min(max(fraction, 0), 1)
        return UnevenRoundedRectangle(bottomTrailingRadius: Radius.chip, topTrailingRadius: Radius.chip, style: .continuous)
            .path(in: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
    }
}

/// 格里的字（数字、%、时刻三件）：数字的基线贴左下，% 紧跟其后、墨边正好落在它身上时挪到墨外；
/// 时刻在右上，墨外放得下就靠格子右端，否则放进墨里、靠墨的右端，两边都放不下就放进宽的一边、字缩一点。
/// 墨内墨外两层字按同一个 `fraction` 排，墨的遮罩把落在哪一边的取哪一边的颜色。
private struct InkFace: Layout {
    let fraction: Double

    private static let gap = Spacing.glyph
    private static let top = Spacing.glyph
    private static let baseline = Spacing.item + Spacing.hair

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let inset = QuotaRowMetrics.inset
        let edge = bounds.width * min(max(fraction, 0), 1)
        let base = bounds.maxY - Self.baseline
        let number = subviews[0].dimensions(in: .unspecified)
        subviews[0].place(at: CGPoint(x: bounds.minX + inset, y: base - number[VerticalAlignment.lastTextBaseline]), proposal: .unspecified)
        let percent = subviews[1].dimensions(in: .unspecified)
        var x = inset + number.width + Spacing.hair
        if x < edge && edge < x + percent.width { x = edge + Spacing.hair }
        subviews[1].place(at: CGPoint(x: bounds.minX + x, y: base - percent[VerticalAlignment.lastTextBaseline]), proposal: .unspecified)
        let due = subviews[2].sizeThatFits(.unspecified)
        let outside = bounds.width - inset - edge - Self.gap, inside = edge - Self.gap - inset
        let (trailing, width): (CGFloat, CGFloat) =
            due.width <= outside ? (bounds.width - inset, due.width)
            : due.width <= inside ? (edge - Self.gap, due.width)
            : inside > outside ? (edge - Self.gap, max(inside, 0)) : (bounds.width - inset, max(outside, 0))
        subviews[2].place(at: CGPoint(x: bounds.minX + trailing, y: bounds.minY + Self.top), anchor: .topTrailing, proposal: ProposedViewSize(width: width, height: nil))
    }
}

/// 网点：读数不确定的格子铺一层，阈值查全 App 唯一的那张表（`Halftone`）
nonisolated private struct HalftoneDots: Shape {
    private static let dot: CGFloat = 2
    private static let coverage = 0.25

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let columns = Int((rect.width / Self.dot).rounded(.up)), rows = Int((rect.height / Self.dot).rounded(.up))
        for y in 0..<rows {
            for x in 0..<columns where Halftone.bayer(x, y) < Self.coverage {
                path.addRect(CGRect(x: rect.minX + CGFloat(x) * Self.dot, y: rect.minY + CGFloat(y) * Self.dot, width: Self.dot, height: Self.dot))
            }
        }
        return path
    }
}
