import SwiftUI

struct AppearanceRows: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        SettingRow(title: "外观", icon: Image(.appearance)) { ThemeMenu() }
        LanguageRow()
        SettingRow(title: "音效", icon: Image(.sounds), note: Dotted(String(localized: "通知的提示音与操作音"))) {
            Toggle("音效", isOn: $settings.sounds).labelsHidden().toggleStyle(.switch)
                .onChange(of: settings.sounds) { settings.play(.check) }
        }
    }
}

private struct ThemeMenu: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private static let themes: [(AppSettings.Theme, LocalizedStringResource)] = [(.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")]

    var body: some View {
        let current = services.settings.theme
        let name = Self.themes.first { $0.0 == current }!.1
        MenuButton(sections: [section(current)], accessibilityLabel: "外观", value: String(localized: name)) {
            HStack(spacing: Spacing.tight) {
                Text(name).lineLimit(1)
                Chevron(.expand)
            }
            .foregroundStyle(palette.ink2)
        }
    }

    private func section(_ current: AppSettings.Theme) -> ChoiceMenu.Section {
        ChoiceMenu.Section(choices: Self.themes.map { theme, title in
            ChoiceMenu.Choice(title: title, checked: theme == current) { services.settings.theme = theme }
        })
    }
}

/// 当前语言以进程的 Bundle 为准，重开后才更新。
private struct LanguageRow: View {
    @Environment(AppServices.self) private var services
    @Environment(\.openURL) private var openURL

    var body: some View {
        #if os(macOS)
        SettingRow(title: "语言", icon: Image(.language), status: Dotted(String(localized: "更改后需重新打开 CuePad"))) {
            button
        } help: {
            SettingBubble(title: "语言") {
                Text("在「语言与地区」的「应用程序」中添加或选择 CuePad，再选择语言；移除 CuePad 可恢复跟随系统")
                Text("会话回复框的文字与批注会保留；其他未发送内容请先保存或发出")
            }
        }
        #else
        SettingRow(title: "语言", icon: Image(.language), status: Dotted(String(localized: "重开后生效")), note: Dotted(String(localized: "退出不保留草稿中的卡片和图片"))) {
            button
        }
        #endif
    }

    private var button: some View {
        Button(AppLanguage.name, action: openSettings)
            .settingAction()
            .help("打开语言与地区设置")
            .accessibilityHint("打开系统设置")
    }

    private func openSettings() {
        services.settings.flush()
        openURL(AppLanguage.settings)
    }
}
