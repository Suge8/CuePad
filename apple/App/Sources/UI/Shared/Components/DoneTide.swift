import SwiftUI

/// 做完那一列顶上的浪：日期是水面，上面是每天做完几件，底下是每天用掉多少 token，今天在最右；没有用量就只有上面那道。
/// 两道各按自己最高的那天画，不标刻度，准确的数写在各自那一侧：几件在山的上方，用掉多少在水下。按着横着划、指针移到哪天，就写哪天的数；松手或点一下翻到那天做完的。
/// 单独一页时是两周，上面写着今天几件；四列并排时矮一截、只画一周，今天几件在列头上写着。
struct DoneTide: View {
    let days: DoneDays
    let paged: Bool
    let jump: (Date) -> Void
    @Environment(\.palette) private var palette
    /// 手指停在哪一天
    @State private var held: Date?

    #if os(macOS)
    private static let low: CGFloat = 54, lowDeep: CGFloat = 40, brow: CGFloat = 0
    #else
    /// `brow`：山的上方留给划到那天的几件；Mac 的列头底下本来就空着这么多
    private static let low: CGFloat = 64, lowDeep: CGFloat = 44, brow: CGFloat = noted
    #endif

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if paged { line.padding(.bottom, days.hasTokens ? Spacing.tight : -Spacing.tight) }
                if !days.isEmpty { tide }
            }
            .frame(height: days.isEmpty ? nil : (paged ? LaneRoom.crown : Self.low + Self.axis) + deep + (paged && days.hasTokens ? Spacing.item : 0))
            if days.hasTokens { if paged { LaneLine(lead: shown.spent, ink: palette.signature).padding(.bottom, Spacing.item) } else { note(shown.spent, palette.signature).padding(.top, Spacing.tight) } }
        }
        // 四列并排时几件在列头上写着；划到哪天，那天几件浮在山的上方
        .overlay(alignment: .topLeading) {
            if !paged, held != nil { note(String(localized: "\(shown.count) 件"), palette.finished).offset(y: Spacing.tight - Self.noted) }
        }
        .padding(.top, paged ? 0 : Self.brow)
        .sensoryFeedback(.selection, trigger: held) { $1 != nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: lead))
        .accessibilityValue(Text(verbatim: days.isEmpty ? "" : days.hasTokens ? shown.spent : days.line))
        .accessibilityAddTraits(.isHeader)
    }

    private var tide: some View {
        let days = paged ? days : days.last(7), under = deep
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
                    // 到日期那一条断开，不从字上穿过去
                    VStack(spacing: Self.axis + 2 * Spacing.hair) {
                        palette.ink3
                        if under > 0 { palette.ink3.frame(height: under) }
                    }
                    .padding(.bottom, under > 0 ? 0 : Self.axis + Spacing.hair)
                    .frame(width: 1).offset(x: Self.edge + cell * (CGFloat(index) + 0.5))
                }
            }
            .contentShape(.rect)
            .modifier(Scrub { spot in
                let day = spot.x.map { days.days[min(max(Int(($0 - Self.edge) / cell), 0), days.days.count - 1)].date }
                if case .over = spot { held = day } else { held = nil }
                if case .picked = spot, let day { jump(day) }
            })
        }
    }

    /// 划到的那天，没在划时是今天
    private var shown: DoneDays.Day { days.days.first { $0.date == held } ?? days.days.last ?? .init(date: .distantPast, count: 0, tokens: 0) }

    private var line: some View {
        LaneLine(lead: lead, tail: days.isEmpty || days.hasTokens ? nil : days.line, ink: days.hasTokens ? palette.finished : nil)
    }

    private func note(_ text: String, _ ink: Color) -> some View {
        Text(verbatim: text).font(Typography.metaBold).foregroundStyle(ink)
            .lineLimit(1).minimumScaleFactor(0.7).contentTransition(.numericText())
            .padding(.horizontal, Self.edge).frame(maxWidth: .infinity, minHeight: Self.noted, alignment: .leading)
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

    /// 水面底下多高
    private var deep: CGFloat { !days.hasTokens ? 0 : paged ? 84 : Self.lowDeep }

    /// 一件两件、几百万 token 不顶到头：最高的那天不到这么多时，照这么多算
    private static let full = 4, fullTokens = 10_000_000
    private static let edge = Spacing.item
    private static let axis: CGFloat = 16, noted: CGFloat = 18

    private static func hills(_ values: [Int], full: Int, tone: CueNow.Tone, size: CGSize) -> GrainHills {
        let crest = GrainHills.crest(values, full: max(full, values.max() ?? 0), size: size, edge: edge)
        return GrainHills(size: size, crest: crest, deep: size.height * 0.63, tone: tone)
    }
}

/// 点一下、按着横着划，或指针移过：竖着的归页面滚动。
private struct Scrub: ViewModifier {
    enum Spot {
        case over(CGFloat), picked(CGFloat), left

        var x: CGFloat? {
            switch self {
            case .over(let x), .picked(let x): x
            case .left: nil
            }
        }
    }

    let at: (Spot) -> Void
    @State private var last: CGFloat = 0

    func body(content: Content) -> some View {
        let pointed = content.gesture(SpatialTapGesture().onEnded { at(.picked($0.location.x)) })
            .onContinuousHover { if case .active(let point) = $0 { at(.over(point.x)) } else { at(.left) } }
        #if os(iOS)
        pointed.gesture(HorizontalPan(allows: { _ in true }, changed: { _ in }, ended: { _, _ in at(.picked(last)) }, located: { last = $0; at(.over($0)) }))
        #else
        pointed.gesture(DragGesture(minimumDistance: 4).onChanged { at(.over($0.location.x)) }.onEnded { at(.picked($0.location.x)) })
        #endif
    }
}
