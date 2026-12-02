import SwiftUI

/// 设置：三端同一页（Mac 与 iPad 宽屏在页那一块，栏头是 `WideColumnHead`；手机是推入页）。宽屏时内容居中、宽到阅读宽度为止。
struct SettingsPage: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var wide = false

    private nonisolated static let wideFrom: CGFloat = 560

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.section) {
                SettingsGroup { CueSettingsRows() }
                #if os(macOS)
                SettingsGroup(title: .verbatim("Agent")) { AgentRows() }
                #endif
                SettingsGroup(title: "iCloud 同步") { SyncRows() }
                if let alerts = services.alerts, NotificationRows.shown(services) { SettingsGroup(title: "通知") { NotificationRows(alerts: alerts) }.task { await alerts.refresh() } }
                SettingsGroup(title: "通用") { AppearanceRows() }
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
                    .padding(.leading, wide ? SettingsGroup<EmptyView>.titleColumn + Spacing.block : 0)
            }
            .frame(maxWidth: Spacing.reading + (wide ? SettingsGroup<EmptyView>.titleColumn + Spacing.block : 0))
            .environment(\.settingsWide, wide)
            .padding(.horizontal, Spacing.page)
            .padding(.bottom, Spacing.section)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.wideFrom } action: { wide = $0 }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .floatingHeader("设置")
        #else
        .safeAreaPadding(.top, Bars.contentGap)
        .underGlass()
        #endif
    }
}
