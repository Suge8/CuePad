import SwiftUI

/// 做完那一列顶上的浪：日期是水面，上面是每天做完几件，底下是每天用掉多少 token，今天在最右；没有用量就只有上面那道。
/// 两道各按自己最高的那天画，不标刻度，准确的数写在上面。按着横着划，划到哪天写哪天的数，松手就翻到那天做完的；点一天也翻过去。
/// 单独一页时是两周，上面写着今天几件；四列并排时矮一截、只画一周，今天几件在列头上写着。
struct DoneTide: View {
    let days: DoneDays
    let paged: Bool
    let jump: (Date) -> Void
    @Environment(\.palette) private var palette
    /// 手指停在哪一天
    @State private var held: Date?

    #if os(macOS)
    private static let low: CGFloat = 54, lowDeep: CGFloat = 40
    #else
    private static let low: CGFloat = 64, lowDeep: CGFloat = 44
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if paged { line.padding(.bottom, days.hasTokens ? Spacing.tight : -Spacing.tight) } else if days.hasTokens { note }
            if !days.isEmpty { tide }
        }
        .frame(height: days.isEmpty ? nil : (paged ? LaneRoom.crown : Self.low + Self.axis) + deep + (paged && days.hasTokens ? Spacing.item : 0))
        .sensoryFeedback(.selection, trigger: held) { $1 != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: lead))
        .accessibilityValue(Text(verbatim: days.isEmpty ? "" : days.hasTokens ? shown.spent : days.line))
        .accessibilityAddTraits(.isHeader)
    }

    private var tide: some View {
        let days = paged ? days : days.last(7), under = max(0, deep - (paged ? 0 : Self.noted))
        return GeometryReader { box in
            let cell = (box.size.width - 2 * Self.edge) / CGFloat(days.days.count)
            VStack(spacing: Spacing.hair) {
                Self.hills(days.days.map(\.count), full: Self.full, tone: .done, size: CGSize(width: box.size.width, height: box.size.height - Self.axis - under))
                HStack(spacing: 0) {
                    ForEach(days.days, id: \.date) { day in mark(day, today: day == days.days.last).frame(width: cell) }
                }
                if under > 0 {
                    Self.hills(days.days.map(\.tokens), full: Self.fullTokens, tone: .moving, size: CGSize(width: box.size.width, height: under)).scaleEffect(y: -1)
                }
            }
            .background(alignment: .leading) {
                if let index = days.days.firstIndex(where: { $0.date == held }) {
                    Rectangle().fill(palette.ink3).frame(width: 1).offset(x: Self.edge + cell * (CGFloat(index) + 0.5))
                }
            }
            .contentShape(.rect)
            .modifier(Scrub { x, ends in
                let day = days.days[min(max(Int((x - Self.edge) / cell), 0), days.days.count - 1)].date
                held = ends ? nil : day
                if ends { jump(day) }
            })
        }
    }

    /// 划到的那天，没在划时是今天
    private var shown: DoneDays.Day { days.days.first { $0.date == held } ?? days.days.last ?? .init(date: .distantPast, count: 0, tokens: 0) }

    private var line: some View {
        LaneLine(lead: lead, tail: days.isEmpty ? nil : days.hasTokens ? shown.spent : days.line, inks: days.hasTokens ? (palette.finished, palette.signature) : nil)
    }

    /// 四列并排时几件在列头上写着，这里只写用掉多少；划到哪天两样都写
    private var note: some View {
        HStack(spacing: Spacing.item) {
            if held != nil { Text(verbatim: lead).foregroundStyle(palette.finished) }
            Text(verbatim: shown.spent).foregroundStyle(palette.signature)
            Spacer(minLength: 0)
        }
        .font(Typography.metaBold).lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
        .padding(.horizontal, Self.edge).frame(height: Self.noted)
    }

    private var lead: String {
        if shown.date == days.days.last?.date || held == nil { return shown.count == 0 ? String(localized: "今日暂无") : String(localized: "今天 \(shown.count) 件") }
        return String(localized: "\(DoneDays.name(shown.date)) \(shown.count) 件")
    }

    private func mark(_ day: DoneDays.Day, today: Bool) -> some View {
        let name = today && paged ? Text("今天") : paged ? Text(Calendar.current.component(.day, from: day.date), format: .number) : Text(day.date, format: .dateTime.weekday(.narrow))
        return name.font(today || day.date == held ? Typography.caption2Bold : Typography.caption2)
            .foregroundStyle(today || day.date == held ? palette.ink : palette.ink3)
            .lineLimit(1).fixedSize().dynamicTypeSize(...DynamicTypeSize.large)
            .frame(height: Self.axis)
    }

    /// 水面底下多高，连四列并排时顶上那一行小字
    private var deep: CGFloat { !days.hasTokens ? 0 : paged ? 84 : Self.lowDeep + Self.noted }

    /// 一件两件、几百万 token 不顶到头：最高的那天不到这么多时，照这么多算
    private static let full = 4, fullTokens = 10_000_000
    private static let edge = Spacing.item
    private static let axis: CGFloat = 16, noted: CGFloat = 18

    private static func hills(_ values: [Int], full: Int, tone: CueNow.Tone, size: CGSize) -> GrainHills {
        let cell = (size.width - 2 * edge) / CGFloat(values.count), most = CGFloat(max(full, values.max() ?? 0))
        let tops = values.enumerated().map { CGPoint(x: edge + cell * (CGFloat($0) + 0.5), y: CGFloat($1) / most * (size.height - Spacing.item)) }
        let crest = [CGPoint(x: 0, y: tops.first?.y ?? 0)] + tops + [CGPoint(x: size.width, y: tops.last?.y ?? 0)]
        return GrainHills(size: size, crest: crest, deep: size.height * 0.63, tone: tone)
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
