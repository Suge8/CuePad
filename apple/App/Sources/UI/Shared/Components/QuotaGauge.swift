import CueStore
import SwiftUI

/// 额度明细：一张墨块表，行是号、列是窗口时长。侧栏底、手机页顶、菜单栏面板三处共用。
struct QuotaDetail: View {
    @Environment(AppServices.self) private var services
    @State private var unfolded = false

    static let padding = Spacing.block
    static let width: CGFloat = BubblePlacement.maxWidth

    var body: some View {
        let quotas = services.accountQuotas.items
        VStack(alignment: .leading, spacing: Spacing.block) {
            if quotas.isEmpty {
                QuotaEmpty()
            } else {
                Moments(next: quotas.nextReset(after:)) { now in
                    let inUse = services.quotasInUse
                    QuotaBoard(meters: QuotaMeter.all(QuotaMeter.ordered(quotas, inUse: inUse, at: now), at: now), inUse: inUse, unfolded: $unfolded)
                }
            }
            QuotaRefreshNote()
        }
    }
}

private struct QuotaEmpty: View {
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Text("还没有额度").font(Typography.secondaryBold).foregroundStyle(palette.ink)
            Text(verbatim: String(localized: "连接 Agent 会话后，这里显示订阅额度与 API 余额"))
                .font(Typography.meta).foregroundStyle(palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct QuotaBoard: View {
    let meters: [QuotaMeter]
    let inUse: Set<UUID>
    @Binding var unfolded: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 超过这么多号时，没在用、读数确定又宽裕的收成最后一行
    private static let foldAbove = 5

    var body: some View {
        let gauged = meters.filter { !$0.readingOnly }, readings = meters.filter(\.readingOnly)
        let columns = Array(Set(gauged.flatMap { $0.windows.map(\.seconds) })).sorted()
        let folded = !unfolded && meters.count > Self.foldAbove ? gauged.filter { !inUse.contains($0.id) && $0.isRoomy } : []
        let shown = gauged.filter { meter in !folded.contains { $0.id == meter.id } }
        VStack(alignment: .leading, spacing: QuotaRowMetrics.gap) {
            if !columns.isEmpty { header(columns) }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, meter in
                QuotaAccountRows(meter: meter, columns: columns, inUse: inUse.contains(meter.id))
                    .padding(.top, Self.groupGap(before: index, in: shown))
            }
            if !folded.isEmpty {
                Button { withAnimation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)) { unfolded = true } } label: {
                    Text("还有 \(folded.count) 个号")
                        .font(Typography.secondaryBold).foregroundStyle(palette.ink3)
                        .padding(.leading, QuotaRowMetrics.nameInset)
                        .frame(maxWidth: .infinity, minHeight: ControlSize.target, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle(.wide))
                .accessibilityHint("展开")
            }
            ForEach(readings, id: \.id) { meter in
                QuotaReadingRow(meter: meter, inUse: inUse.contains(meter.id)).padding(.top, Spacing.tight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 换了一家产品，上面多空一档
    private static func groupGap(before index: Int, in shown: [QuotaMeter]) -> CGFloat {
        index > 0 && shown[index - 1].product != shown[index].product ? Spacing.tight : .zero
    }

    private func header(_ columns: [Int]) -> some View {
        QuotaRow {
            Color.clear.frame(height: 0)
        } cells: {
            ForEach(columns, id: \.self) { seconds in
                Text(QuotaMeter.windowName(seconds: seconds))
                    .font(Typography.captionBold).foregroundStyle(palette.ink3)
                    .padding(.leading, QuotaRowMetrics.inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .readerHidden(true)
    }
}

/// 表的一行：左栏名字，右边每列一格，列宽相等。
private struct QuotaRow<Name: View, Cells: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let cells: Cells
    @ScaledMetric(relativeTo: .body) private var nameWidth: CGFloat = QuotaRowMetrics.nameWidth

    var body: some View {
        HStack(spacing: QuotaRowMetrics.gap) {
            name.padding(.leading, QuotaRowMetrics.nameInset).frame(width: nameWidth, alignment: .leading)
            cells
        }
    }
}

nonisolated enum QuotaRowMetrics {
    static let gap = Spacing.glyph
    /// 格里的字离格边
    static let inset = Spacing.item + Spacing.hair
    static let nameInset = Spacing.tight
    /// 左栏：品牌图形一格、间隔、两行名字（最长的号名 "Antigravity" 粗体放得下；手机的字大一号）
    static let mark: CGFloat = 16
    static let markGap = Spacing.tight
    #if os(iOS)
    static let nameWidth: CGFloat = 116
    static let height: CGFloat = 56
    #else
    static let nameWidth: CGFloat = 96
    static let height: CGFloat = 50
    #endif
}

private struct QuotaAccountRows: View {
    let meter: QuotaMeter
    let columns: [Int]
    let inUse: Bool
    @Environment(\.palette) private var palette
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = QuotaRowMetrics.height

    var body: some View {
        let base = meter.windows.filter { !$0.isScoped }, scoped = meter.windows.filter(\.isScoped)
        VStack(alignment: .leading, spacing: QuotaRowMetrics.gap) {
            QuotaRow {
                QuotaName(meter: meter, inUse: inUse)
            } cells: {
                ForEach(columns, id: \.self) { seconds in cell(base.first { $0.seconds == seconds }, empty: base.isEmpty) }
            }
            .frame(height: height)
            .accessibilityElement(children: .combine)
            ForEach(scoped) { window in
                QuotaRow {
                    Text(verbatim: window.model ?? "").font(Typography.secondary).foregroundStyle(palette.ink3).lineLimit(1)
                        .padding(.leading, QuotaRowMetrics.mark + QuotaRowMetrics.markGap)
                } cells: {
                    ForEach(columns, id: \.self) { seconds in cell(seconds == window.seconds ? window : nil, empty: false) }
                }
                .frame(height: height)
                .accessibilityElement(children: .combine)
            }
        }
        .help(Dotted([meter.account] + [meter.updatedAt?.formatted(date: .abbreviated, time: .shortened)].compactMap { $0 }).visible)
    }

    /// 某号没有某个窗口那格留空；读数不确定的号一个窗口也没有时整排铺网点
    @ViewBuilder private func cell(_ window: QuotaMeter.Window?, empty: Bool) -> some View {
        if let window {
            InkSlab(window: window, certain: meter.isCertain)
        } else if empty && !meter.isCertain {
            InkSlab.unknown
        } else {
            Color.clear.frame(maxWidth: .infinity)
        }
    }
}

/// 左栏：品牌图形，产品名一行，套餐、别名、Mac 名或读数为什么不确定一行。名字与图形墨色深的是有会话在用的号。
private struct QuotaName: View {
    let meter: QuotaMeter
    let inUse: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let tone = inUse ? palette.ink : palette.ink3
        HStack(alignment: .firstTextBaseline, spacing: QuotaRowMetrics.markGap) {
            Provider(id: meter.provider).mark?.image.font(Glyph.row).foregroundStyle(tone)
                .frame(width: QuotaRowMetrics.mark)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Spacing.tight) {
                    Text(verbatim: meter.product).font(Typography.bodyBold).foregroundStyle(tone)
                    if let url = meter.usageURL {
                        Link(destination: url) { Label("管理用量", icon: .openInBrowser).labelStyle(.iconOnly) }
                            .font(Glyph.small).foregroundStyle(palette.ink3)
                            .buttonStyle(PressStyle(.mark))
                            .help(Text("管理用量"))
                    }
                }
                second.font(Typography.caption).foregroundStyle(palette.ink3)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder private var second: some View {
        switch meter.status {
        case .stale(let observedAt):
            LiveText(style: SessionClock.ago(observedAt).live(.list)) { Text($0) }
                .accessibilityLabel(Text("上次观测于 \(observedAt, format: .dateTime)"))
        case .failed: Text("查询失败").foregroundStyle(palette.failure)
        case .expired: Text("已过期")
        case .unobserved: Text("尚未观测")
        case .unsupported: Text(meter.usageURL != nil ? "暂无额度数据" : "不提供查询")
        case nil:
            let who = Dotted([meter.shownIdentity, meter.source, meter.plan].compactMap { $0 })
            if !who.isEmpty {
                Text(verbatim: who.visible).truncationMode(.middle)
            } else if meter.readingOnly {
                Text(meter.owes ? "欠费" : "余额").foregroundStyle(meter.owes ? palette.failure : palette.ink3)
            }
        }
    }
}

/// 只有余额或自定义读数的号：不画墨块，读数直接写在右边
private struct QuotaReadingRow: View {
    let meter: QuotaMeter
    let inUse: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.item) {
            QuotaName(meter: meter, inUse: inUse)
                .padding(.leading, QuotaRowMetrics.nameInset)
            Spacer(minLength: Spacing.item)
            VStack(alignment: .trailing, spacing: Spacing.hair) {
                if let balance = meter.balance {
                    Text(verbatim: balance).font(Typography.quotaReading).foregroundStyle(meter.owes ? palette.failure : palette.ink)
                }
                ForEach(Array(meter.values.enumerated()), id: \.offset) { _, value in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                        if meter.balance != nil || meter.values.count > 1 { Text(verbatim: value.name).font(Typography.caption).foregroundStyle(palette.ink3) }
                        Self.reading(value).font(Typography.quotaReading).foregroundStyle(palette.ink)
                    }
                }
            }
            .padding(.trailing, QuotaRowMetrics.inset)
        }
        .accessibilityElement(children: .combine)
    }

    private static func reading(_ value: QuotaDetails.Value) -> Text {
        if let display = value.display { return Text(verbatim: display) }
        if value.unlimited == true { return Text("不限量") }
        if let balance = value.balance { return Text("\(balance.formatted()) \(value.unit ?? "")") }
        if let used = value.used { return Text((1 - min(used, 1)).formatted(.percent.precision(.fractionLength(0)))) }
        return Text("尚未观测")
    }
}
