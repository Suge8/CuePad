import SwiftUI

/// 设置：三端同一页（Mac 与 iPad 宽屏在页那一块，栏头是 `WideColumnHead`；手机是推入页）。宽屏时内容居中，行区封顶 `SettingsLayout.rows`。
struct SettingsPage: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var wide = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.section) {
                CueHero()
                #if os(macOS)
                SettingsGroup(title: .verbatim("Agent")) { AgentDock() } help: { AgentDock.Help() }
                #endif
                SettingsGroup(title: "iCloud 同步") { SyncRows() }
                if let alerts = services.alerts, NotificationRows.shown(services) { SettingsGroup(title: "通知") { NotificationRows(alerts: alerts) }.task { await alerts.refresh() } }
                SettingsGroup(title: "通用") {
                    AppearanceRows()
                    LicensesRow()
                }
                #if os(macOS)
                SettingsGroup(title: "快捷键") { ShortcutRows() }
                SettingsGroup(title: "这台 Mac") {
                    RemoteControlRow()
                    if services.location.touchesRealWorld { LoginItemRow() }
                    CommandLineToolRow()
                    UpdateRow()
                    FootprintRow()
                }
                #endif
                SettingsGroup(title: "我的数据") { MyDataRows() }
                if DiagnosticRows.shown(services) { SettingsGroup(title: "诊断") { DiagnosticRows() } }
                HStack(spacing: Spacing.group) {
                    Text(verbatim: "CuePad \(AppServices.version)").foregroundStyle(palette.ink3)
                    Link("反馈问题", destination: AppServices.feedback)
                        .foregroundStyle(palette.ink2)
                        .buttonStyle(PressStyle(.inline))
                }
                .font(Typography.meta)
                .padding(.leading, wide ? SettingsLayout.titleColumn + Spacing.block : 0)
            }
            .frame(maxWidth: SettingsLayout.rows + (wide ? SettingsLayout.titleColumn + Spacing.block : 0))
            .environment(\.settingsWide, wide)
            .padding(.horizontal, Spacing.page)
            .padding(.bottom, Spacing.section)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(DebugHooks.args.settingsBottom ? .bottom : nil)
        .defaultScrollAnchor(DebugHooks.args.settingsBottom ? .bottom : nil, for: .sizeChanges)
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
