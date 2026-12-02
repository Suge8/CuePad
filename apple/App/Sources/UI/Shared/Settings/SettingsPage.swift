import SwiftUI

/// 设置：三端同一页（Mac 与 iPad 宽屏在页那一块，栏头是 `WideColumnHead`；手机是推入页）。宽屏时内容居中、宽到阅读宽度为止。
struct SettingsPage: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.section) {
                SettingsGroup(title: .verbatim("Cue")) { CueSettingsRows() }
                #if os(macOS)
                SettingsGroup(title: .verbatim("Agent")) { AgentRows() }
                #endif
                SettingsGroup(title: "iCloud 同步") { SyncRows() }
                if let alerts = services.alerts, NotificationRows.shown(services) { SettingsGroup(title: "通知") { NotificationRows(alerts: alerts) }.task { await alerts.refresh() } }
                SettingsGroup(title: "外观") { AppearanceRows() }
                #if os(macOS)
                SettingsGroup(title: "快捷键") { ShortcutRows() }
                SettingsGroup(title: "这台 Mac") {
                    if services.location.touchesRealWorld { LoginItemRow() }
                    CommandLineToolRow()
                    UpdateRow()
                }
                #endif
                if DiagnosticRows.shown(services) { SettingsGroup(title: "诊断") { DiagnosticRows() } }
                Text(verbatim: "CuePad \(AppServices.version)").font(Typography.meta).foregroundStyle(palette.ink3)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: Spacing.reading)
            .padding(.horizontal, Spacing.page)
            .padding(.bottom, Spacing.section)
            .frame(maxWidth: .infinity)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .floatingHeader("设置")
        #else
        .safeAreaPadding(.top, Bars.contentGap)
        .underGlass()
        #endif
    }
}
