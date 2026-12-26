import SwiftUI

/// 设置：三端同一页（Mac 与 iPad 宽屏在页那一块，栏头是 `WideColumnHead`；手机是推入页）。顶上是 Cue，下面一组接一组：
/// 页本身已是一张纸，组不再铺底，靠留白与标题分。宽处标题一列、内容一列，Cue 的头像与名字也站在这两列上。
struct SettingsPage: View {
    @Environment(AppServices.self) private var services
    #if os(macOS)
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cue = CueSettingsModel()
    @State private var wide = false

    var body: some View {
        let aside = wide && !typeSize.isAccessibilitySize
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.section) {
                    CueHero(model: cue)
                    groups(scroll)
                    SettingsFooter()
                }
                .cueSettings(cue)
                .environment(\.settingsTitlesAside, aside)
                .frame(maxWidth: aside ? SettingsLayout.wide : SettingsLayout.narrow)
                .padding(.horizontal, Spacing.page)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(DebugHooks.settingsBottom ? .bottom : nil)
            .defaultScrollAnchor(DebugHooks.settingsBottom ? .bottom : nil, for: .sizeChanges)
            .onGeometryChange(for: Bool.self) { $0.size.width >= SettingsLayout.wideFrom } action: { wide = $0 }
            #if os(iOS)
            .contentMargins(.bottom, NarrowFloor.above, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .floatingHeader("设置")
            #else
            .contentMargins(.bottom, Spacing.section, for: .scrollContent)
            .safeAreaPadding(.top, Bars.contentGap)
            .underGlass()
            .onChange(of: workspace.settingsGroup, initial: true) { _, group in
                guard let group else { return }
                workspace.settingsGroup = nil
                withAnimation(Motion.spatial(Motion.fade, reduceMotion: reduceMotion)) { scroll.scrollTo(group, anchor: .center) }
            }
            #endif
        }
    }

    @ViewBuilder private func groups(_ scroll: ScrollViewProxy) -> some View {
        SettingsGroup(title: "打电话", icon: .call) { CallRows(model: cue) }
        #if os(macOS)
        SettingsGroup(title: .verbatim("Agent"), icon: .agent) {
            AgentDock()
            CommandLineToolRow()
        } help: { AgentDock.Help() }
        #endif
        if let alerts = services.alerts, NotificationRows.shown(services) {
            SettingsGroup(title: "通知", icon: .alertsOn) { NotificationRows(alerts: alerts) }
                .task { await alerts.refresh() }
        }
        #if os(macOS)
        SettingsGroup(title: "快捷键", icon: .hotkey) { ShortcutRows() }
        #endif
        SettingsGroup(title: "界面", icon: .appearance) { AppearanceRows() }
        #if os(macOS)
        SettingsGroup(title: "更新", icon: .updates) { UpdateRows() }.id(UpdateRows.group)
        SettingsGroup(title: "这台 Mac", icon: .mac) {
            if services.location.touchesRealWorld { LoginItemRow() }
            RemoteControlRow()
            FootprintRow()
        }
        #endif
        SettingsGroup(title: "我的数据", icon: .synced) {
            SyncRows()
            MyDataRows(scroll: scroll)
        }
        .id(MyDataRows.group)
        if DiagnosticRows.shown(services) {
            SettingsGroup(title: "诊断", icon: .tool) { DiagnosticRows() }
        }
    }
}

/// 页脚：开源许可、反馈，手机与 iPad 上还有版本（Mac 的在"更新"那一组）。
private struct SettingsFooter: View {
    @Environment(\.palette) private var palette
    @Environment(\.settingsTitlesAside) private var aside

    var body: some View {
        HStack(spacing: Spacing.block) {
            #if os(iOS)
            Text(verbatim: "CuePad \(AppServices.version)").foregroundStyle(palette.ink3)
            #endif
            LicensesLink()
            Link("反馈问题", destination: AppServices.feedback)
        }
        .padding(.leading, aside ? SettingsLayout.titles + SettingsLayout.columnGap : 0)
        .buttonStyle(PressStyle(.inline))
        .foregroundStyle(palette.ink2)
        .font(Typography.meta)
    }
}
