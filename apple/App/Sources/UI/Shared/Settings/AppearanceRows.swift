import SwiftUI

struct AppearanceRows: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        @Bindable var settings = services.settings
        ThemePreviews()
        LanguageRow()
        SettingRow(title: "音效") {
            Toggle("音效", isOn: $settings.sounds).labelsHidden()
                .onChange(of: settings.sounds) { settings.play(.check) }
        }
    }
}

/// 外观：三张小窗口示意（跟随系统、浅色、深色），按那种外观的色板画；跟随系统是浅深各半。点哪张是哪张，选中的描墨色粗边。
private struct ThemePreviews: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    private static let themes: [(AppSettings.Theme, LocalizedStringResource)] = [(.system, "跟随系统"), (.light, "浅色"), (.dark, "深色")]
    private static let width: CGFloat = 136

    var body: some View {
        let current = services.settings.theme
        HStack(alignment: .top, spacing: Spacing.group) {
            ForEach(Self.themes, id: \.0) { theme, title in
                let chosen = theme == current
                Button { services.settings.theme = theme } label: {
                    VStack(spacing: Spacing.glyph) {
                        preview(theme)
                            .aspectRatio(1.6, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: Radius.block))
                            .overlay {
                                RoundedRectangle(cornerRadius: Radius.block)
                                    .strokeBorder(chosen ? palette.ink : palette.hair, lineWidth: chosen ? 2 : 1)
                            }
                        Text(verbatim: String(localized: title)).font(chosen ? Typography.metaBold : Typography.meta).foregroundStyle(chosen ? palette.ink : palette.ink3)
                    }
                    .frame(maxWidth: Self.width)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle(.card))
                .accessibilityLabel(Text(title))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("外观")
    }

    @ViewBuilder private func preview(_ theme: AppSettings.Theme) -> some View {
        switch theme {
        case .light: Window(palette: Palette(dark: false))
        case .dark: Window(palette: Palette(dark: true))
        case .system:
            Window(palette: Palette(dark: false))
                .overlay { Window(palette: Palette(dark: true)).mask(DarkHalf()) }
        }
    }

    /// 一扇小窗口：铺满的天，会话条那一条蒙着雾，浮在上面的一块与它里面的一张纸、两道字。
    private struct Window: View {
        let palette: Palette

        var body: some View {
            GeometryReader { box in
                let w = box.size.width, h = box.size.height
                VStack(alignment: .leading, spacing: h * 0.08) {
                    Capsule().fill(palette.ink).frame(width: w * 0.26, height: h * 0.08)
                    RoundedRectangle(cornerRadius: Radius.chip).fill(palette.paper)
                        .overlay(alignment: .topLeading) {
                            Capsule().fill(palette.ink3).frame(width: w * 0.2, height: h * 0.06).padding(h * 0.08)
                        }
                }
                .padding(h * 0.11)
                .background(palette.desk, in: .rect(cornerRadius: Radius.chip))
                .padding([.vertical, .trailing], h * 0.07).padding(.leading, w * 0.27)
                .background(alignment: .leading) { palette.skyVeil.frame(width: w * 0.27) }
                .background(alignment: .bottomTrailing) {
                    Image(decorative: CueSky.period(dark: palette.dark).windowAsset).resizable().scaledToFill().frame(width: w, height: h, alignment: .bottomTrailing)
                }
            }
        }
    }

    /// 跟随系统那张右下的那一半（斜切）。
    nonisolated private struct DarkHalf: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.width * 0.62, y: 0))
                path.addLine(to: CGPoint(x: rect.width, y: 0))
                path.addLine(to: CGPoint(x: rect.width, y: rect.height))
                path.addLine(to: CGPoint(x: rect.width * 0.38, y: rect.height))
                path.closeSubpath()
            }
        }
    }
}

/// 当前语言以进程的 Bundle 为准，重开后才更新。
private struct LanguageRow: View {
    @Environment(AppServices.self) private var services
    @Environment(\.openURL) private var openURL

    var body: some View {
        SettingRow(title: "语言", status: Dotted(String(localized: "重开后生效"))) {
            button
        } help: {
            SettingBubble(title: "语言") {
                #if os(macOS)
                Text(verbatim: String(localized: "在「语言与地区」的「应用程序」中添加或选择 CuePad，再选择语言；移除 CuePad 可恢复跟随系统"))
                Text(verbatim: String(localized: "会话回复框的文字与批注会保留；其他未发送内容请先保存或发出"))
                #else
                Text("退出不保留草稿中的卡片和图片")
                #endif
            }
        }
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
