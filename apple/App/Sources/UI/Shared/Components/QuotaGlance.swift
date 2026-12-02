import CueStore
import SwiftUI

struct QuotaRing: View, Animatable {
    private var left: Double
    private let level: UsageLevel
    @Environment(\.palette) private var palette

    private static let line: CGFloat = 1.5

    init(_ window: QuotaMeter.Window) {
        left = window.left
        level = window.level
    }

    var animatableData: Double {
        get { left }
        set { left = newValue }
    }

    /// 两段描边（不用 Canvas：第一次进有它的页时一张画布就要几毫秒）。
    var body: some View {
        let ring = Circle().inset(by: Self.line / 2)
        ZStack {
            ring.stroke(palette.track, lineWidth: Self.line)
            if left > 0 {
                ring.trim(from: 0, to: min(left, 1))
                    .stroke(level.ink(palette), style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

/// 额度收起时那颗钮（侧栏底、菜单栏面板）：每家提供方一段"标志 + 剩余"，栏里放得下几家放几家、最多三家。
struct QuotaGlance: View {
    let open: Bool
    let height: CGFloat
    var cell = false
    let action: () -> Void
    @Environment(AppServices.self) private var services

    private static let limit = 3

    var body: some View {
        let quotas = services.accountQuotas.items
        Group {
            if cell { button(quotas).buttonStyle(RowStyle(selected: open, cell: true)) } else { button(quotas).buttonStyle(PressStyle()) }
        }
        .layoutPriority(1)
        .accessibilityExpanded(open)
        .accessibilityHint(open ? "收起" : quotas.isEmpty ? "看怎么才会有额度" : "看每个窗口还剩多少、几时重置")
    }

    /// 放不下时留最紧的几家，次序照旧：先让出去的是宽裕的
    static func tightest(_ count: Int, of entries: [QuotaMeter.Glance]) -> ArraySlice<QuotaMeter.Glance> {
        let kept = Set(entries.indices.sorted { entries[$0].window.left < entries[$1].window.left }.prefix(count))
        return ArraySlice(entries.indices.filter(kept.contains).map { entries[$0] })
    }

    private func button(_ quotas: [AccountQuota]) -> some View {
        Button(action: action) {
            Moments(next: quotas.nextReset(after:)) { now in
                let entries = QuotaMeter.glance(quotas, inUse: services.quotasInUse, at: now)
                ViewThatFits(in: .horizontal) {
                    ForEach((1...Self.limit).reversed(), id: \.self) { count in QuotaGlanceFace(entries: Self.tightest(count, of: entries), spoken: entries.prefix(Self.limit)) }
                }
            }
            .padding(.horizontal, Spacing.item)
            .frame(height: height)
            .contentShape(.rect)
        }
    }
}

/// 收起钮里的字：每家"标志 + 剩余"，告急的那家整段用 failure；一家也没有时写"额度"。读屏念 `spoken` 里的每一家。
/// 手机页头不写 %：多那一个字，"项目""进展"两个字就放不下。
struct QuotaGlanceFace: View {
    let entries: ArraySlice<QuotaMeter.Glance>
    let spoken: ArraySlice<QuotaMeter.Glance>
    var percent = true
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.item) {
            if entries.isEmpty { Text("额度").font(Typography.metaBold).foregroundStyle(palette.ink3).fixedSize() }
            ForEach(entries, id: \.provider) { entry in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.hair) {
                    Provider(id: entry.provider).mark?.image.font(Glyph.small)
                    Text(verbatim: "\(entry.window.points)").font(Typography.secondaryBold)
                        .contentTransition(.numericText(value: Double(entry.window.points)))
                    if percent { Text(verbatim: "%").font(Typography.caption2Bold).foregroundStyle(palette.ink3) }
                }
                .foregroundStyle(entry.window.level == .critical ? palette.failure : palette.ink)
                .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("额度")
        .accessibilityValue(Dotted(spoken.map { String(localized: "\(Provider(id: $0.provider).account) \($0.window.name)剩 \($0.window.percent)") }).spoken)
    }
}
