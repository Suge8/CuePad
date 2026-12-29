import SwiftUI

/// 做完那一列顶上的浪：每天做完几件，今天在最右。点一天、按着横着划到一天，松手就翻到那天做完的。
/// 单独一页时是两周，上面写着今天几件；四列并排时矮一截、只画一周，今天几件在列头上写着。
struct DoneTide: View {
    let days: DoneDays
    let paged: Bool
    let jump: (Date) -> Void
    @Environment(\.palette) private var palette
    /// 手指停在哪一天
    @State private var held: Date?

    #if os(macOS)
    private static let low: CGFloat = 54
    #else
    private static let low: CGFloat = 64
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if paged { line.padding(.bottom, -Spacing.tight) }
            if !days.isEmpty { tide }
        }
        .frame(height: days.isEmpty ? nil : paged ? LaneRoom.crown : Self.low + Self.axis)
        .sensoryFeedback(.selection, trigger: held) { $1 != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: lead))
        .accessibilityValue(Text(verbatim: days.isEmpty ? "" : days.line))
        .accessibilityAddTraits(.isHeader)
    }

    private var tide: some View {
        let shown = paged ? days : days.last(7)
        return GeometryReader { box in
            let cell = (box.size.width - 2 * Self.edge) / CGFloat(shown.days.count)
            VStack(spacing: Spacing.hair) {
                Self.hills(shown, size: CGSize(width: box.size.width, height: box.size.height - Self.axis), edge: Self.edge)
                HStack(spacing: 0) {
                    ForEach(shown.days, id: \.date) { day in mark(day, today: day == shown.days.last).frame(width: cell) }
                }
            }
            .contentShape(.rect)
            .modifier(Scrub { x, ends in
                let day = shown.days[min(max(Int((x - Self.edge) / cell), 0), shown.days.count - 1)].date
                held = ends ? nil : day
                if ends { jump(day) }
            })
        }
    }

    private var line: some View {
        let day = days.days.first { $0.date == held }
        return LaneLine(
            lead: day.map { $0.date == days.days.last?.date ? lead : String(localized: "\(DoneDays.name($0.date)) \($0.count) 件") } ?? lead,
            tail: days.isEmpty ? nil : days.line)
    }

    private var lead: String { days.today == 0 ? String(localized: "今日暂无") : String(localized: "今天 \(days.today) 件") }

    private func mark(_ day: DoneDays.Day, today: Bool) -> some View {
        let name = today && paged ? Text("今天") : paged ? Text(Calendar.current.component(.day, from: day.date), format: .number) : Text(day.date, format: .dateTime.weekday(.narrow))
        return name.font(today || day.date == held ? Typography.caption2Bold : Typography.caption2)
            .foregroundStyle(today || day.date == held ? palette.ink : palette.ink3)
            .lineLimit(1).fixedSize().dynamicTypeSize(...DynamicTypeSize.large)
            .frame(height: Self.axis)
    }

    /// 一件两件不顶到头：最高的那天不到这么多件时，照这么多算
    private static let full = 4
    private static let edge = Spacing.item
    private static let axis: CGFloat = 16

    /// 只有那道浪：进展总览里也画它（`BoardTile`）
    static func hills(_ days: DoneDays, size: CGSize, edge: CGFloat = 0) -> GrainHills {
        let cell = (size.width - 2 * edge) / CGFloat(days.days.count)
        let most = max(Self.full, days.days.map(\.count).max() ?? 0)
        let tops = days.days.enumerated().map { CGPoint(x: edge + cell * (CGFloat($0) + 0.5), y: CGFloat($1.count) / CGFloat(most) * (size.height - Spacing.item)) }
        let crest = [CGPoint(x: 0, y: tops.first?.y ?? 0)] + tops + [CGPoint(x: size.width, y: tops.last?.y ?? 0)]
        return GrainHills(size: size, crest: crest, deep: size.height * 0.63)
    }
}

/// 点一下，或按着横着划：竖着的归页面滚动。
private struct Scrub: ViewModifier {
    /// 在哪、是不是松手了
    let at: (CGFloat, Bool) -> Void
    @State private var last: CGFloat = 0

    func body(content: Content) -> some View {
        let tapped = content.gesture(SpatialTapGesture().onEnded { at($0.location.x, true) })
        #if os(iOS)
        tapped.gesture(HorizontalPan(allows: { _ in true }, changed: { _ in }, ended: { _, _ in at(last, true) }, located: { last = $0; at($0, false) }))
        #else
        tapped.gesture(DragGesture(minimumDistance: 4).onChanged { at($0.location.x, false) }.onEnded { at($0.location.x, true) })
        #endif
    }
}
