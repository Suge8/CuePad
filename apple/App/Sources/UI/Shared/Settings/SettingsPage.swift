import SwiftUI

/// 设置：三端同一页（Mac 与 iPad 宽屏在页那一块，栏头是 `WideColumnHead`；手机是推入页）。顶上是 Cue，下面一组一张纸，宽处排两列。
struct SettingsPage: View {
    @Environment(AppServices.self) private var services
    @State private var cue = CueSettingsModel()
    @State private var wide = false

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: Spacing.part) {
                    CueHero(model: cue, wide: wide)
                    SettingsColumns(wide: wide) { groups(scroll) }
                    SettingsFooter()
                }
                .cueSettings(cue)
                .frame(maxWidth: wide ? SettingsLayout.twoColumns : SettingsLayout.oneColumn)
                .padding(.horizontal, Spacing.page)
                .frame(maxWidth: .infinity)
            }
            .contentMargins(.bottom, Spacing.section, for: .scrollContent)
            .defaultScrollAnchor(DebugHooks.settingsBottom ? .bottom : nil)
            .defaultScrollAnchor(DebugHooks.settingsBottom ? .bottom : nil, for: .sizeChanges)
            .onGeometryChange(for: Bool.self) { $0.size.width >= SettingsLayout.wideFrom } action: { wide = $0 }
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            .floatingHeader("设置")
            #else
            .safeAreaPadding(.top, Bars.contentGap)
            .underGlass()
            #endif
        }
    }

    /// 写的先后就是窄处从上到下的先后；宽处标了 `trailingColumn` 的在右。
    @ViewBuilder private func groups(_ scroll: ScrollViewProxy) -> some View {
        SettingsGroup(title: "打电话", icon: .call) { CallRows(model: cue) }
        #if os(macOS)
        SettingsGroup(title: .verbatim("Agent"), icon: .agent) {
            AgentDock()
            CommandLineToolRow()
        } help: { AgentDock.Help() }
        .trailingColumn()
        #endif
        if let alerts = services.alerts, NotificationRows.shown(services) {
            SettingsGroup(title: "通知", icon: .alertsOn) { NotificationRows(alerts: alerts) }
                .task { await alerts.refresh() }
                #if os(iOS)
                .trailingColumn()
                #endif
        }
        #if os(macOS)
        SettingsGroup(title: "快捷键", icon: .hotkey) { ShortcutRows() }
        #endif
        SettingsGroup(title: "界面", icon: .appearance) { AppearanceRows() }
        #if os(macOS)
        SettingsGroup(title: "这台 Mac", icon: .mac) {
            if services.location.touchesRealWorld { LoginItemRow() }
            UpdateRow()
            RemoteControlRow()
            FootprintRow()
        }
        .trailingColumn()
        #endif
        SettingsGroup(title: "我的数据", icon: .synced) {
            SyncRows()
            MyDataRows(scroll: scroll)
        }
        .id(MyDataRows.cardID)
        .trailingColumn()
        if DiagnosticRows.shown(services) {
            SettingsGroup(title: "诊断", icon: .tool) { DiagnosticRows() }.trailingColumn()
        }
    }
}

/// 页脚：版本、开源许可、反馈。
private struct SettingsFooter: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.block) {
            Text(verbatim: "CuePad \(AppServices.version)").foregroundStyle(palette.ink3)
            LicensesLink()
            Link("反馈问题", destination: AppServices.feedback)
        }
        .buttonStyle(PressStyle(.inline))
        .foregroundStyle(palette.ink2)
        .font(Typography.meta)
    }
}

/// 设置的几张纸怎么摆：窄处一列，宽处两列。哪张在哪一列写死、不找空位：卡里长出一行时，别的卡只往下让，不换列。
private struct SettingsColumns: Layout {
    let wide: Bool
    private static let gap = Spacing.block

    private func frames(_ width: CGFloat, _ groups: Subviews) -> [CGRect] {
        let column = wide ? (width - Self.gap) / 2 : width
        var next: [CGFloat] = [0, 0]
        return groups.map { group in
            let side = wide && group[TrailingColumn.self] ? 1 : 0
            let height = group.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
            defer { next[side] += height + Self.gap }
            return CGRect(x: CGFloat(side) * (column + Self.gap), y: next[side], width: column, height: height)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? SettingsLayout.oneColumn
        return CGSize(width: width, height: frames(width, subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (group, frame) in zip(subviews, frames(bounds.width, subviews)) {
            group.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

nonisolated private struct TrailingColumn: LayoutValueKey { static let defaultValue = false }

extension View {
    fileprivate func trailingColumn() -> some View { layoutValue(key: TrailingColumn.self, value: true) }
}
