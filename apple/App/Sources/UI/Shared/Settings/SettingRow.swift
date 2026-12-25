import SwiftUI

/// 设置页的一行（三端同一个）：左边名字，名字下面只写现状（按 `tone` 着色，`busy` 时句前一个小转圈）；行尾是控件，说明进名字后的问号气泡。
/// 行尾控件只有四种：开关、选择菜单（`MenuButton` 套 `SettingPick`）、小按钮（`ControlButtonStyle(size: .compact)`）、键帽；明细进气泡（`bubble`）。
/// 行名本身就是现状时（同步行）给 `titleIsState`：着色与转圈落在名字上，下面那句是说明。`icon` 只给接入面板那种带品牌图形的行，设置页的行不带。
struct SettingRow<Control: View, Help: View>: View {
    let title: LocalizedStringResource
    var icon: Image?
    var tone = StatusTone.calm
    var busy = false
    var status: Dotted?
    var titleIsState = false
    @ViewBuilder var control: Control
    @ViewBuilder var help: Help
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 20

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.item)) : AnyLayout(HStackLayout(spacing: Spacing.group))
        let lead = icon == nil ? 0 : iconWidth + Spacing.group
        layout {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
                if icon != nil { mark.frame(width: iconWidth) }
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    HStack(spacing: Spacing.hair) {
                        stateful(spins: titleIsState || status == nil) {
                            Text(verbatim: String(localized: title)).font(Typography.body).foregroundStyle(titleIsState ? palette.color(tone, muted: true) : palette.ink)
                        }
                        if Help.self != EmptyView.self { HelpButton(kind: .icon, size: .inline) { help }.padding(.vertical, -Spacing.tight) }
                    }
                    if let status {
                        stateful(spins: !titleIsState) {
                            Text(unwidowed: status).foregroundStyle(titleIsState ? palette.ink3 : palette.color(tone, muted: true))
                        }
                        .id(status)
                        .transition(.handOff)
                    }
                }
                .font(Typography.meta)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            control
                .padding(.leading, stacked ? lead : 0)
        }
        .frame(minHeight: ControlSize.target)
        .animation(Motion.fade, value: tone)
        .animation(Motion.fade, value: busy)
        .animation(Motion.fade, value: status)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    /// 没有图标的行，转圈挨在现状那句前面。
    private func stateful(spins: Bool, @ViewBuilder _ text: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
            if spins, busy, icon == nil { Spinner(.mini).transition(.handOff) }
            text()
        }
    }

    private var mark: some View {
        ZStack {
            if busy {
                Spinner(.small).transition(.handOff)
            } else if let icon {
                icon.foregroundStyle(palette.color(tone))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.handOff)
            }
        }
    }
}

extension SettingRow where Help == EmptyView {
    init(
        title: LocalizedStringResource, icon: Image? = nil, tone: StatusTone = .calm, busy: Bool = false, status: Dotted? = nil,
        titleIsState: Bool = false, @ViewBuilder control: () -> Control
    ) {
        self.init(title: title, icon: icon, tone: tone, busy: busy, status: status, titleIsState: titleIsState, control: control) { EmptyView() }
    }
}

/// 设置的一组：不上卡、不画线，靠标题与留白分组。宽处标题在左一栏、几行在右；窄处标题在上。说明给了时问号挨在标题后。
struct SettingsGroup<Content: View, Help: View>: View {
    var title: LocalizedStringResource?
    @ViewBuilder var content: Content
    @ViewBuilder var help: Help
    @Environment(\.palette) private var palette
    @Environment(\.settingsWide) private var wide

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.block)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.tight))
        layout {
            if let title {
                HStack(spacing: Spacing.hair) {
                    Text(verbatim: String(localized: title)).font(Typography.bodyStrong).foregroundStyle(palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    if Help.self != EmptyView.self { HelpButton(kind: .icon, size: .inline) { help } }
                }
                .frame(minHeight: ControlSize.target)
                .frame(width: wide ? SettingsLayout.titleColumn : nil, alignment: .leading)
            } else if wide {
                Color.clear.frame(width: SettingsLayout.titleColumn, height: 0)
            }
            Group(subviews: content) { rows in
                VStack(spacing: Spacing.group) {
                    ForEach(rows) { $0 }
                }
                .frame(maxWidth: SettingsLayout.rows)
                .animation(Motion.fade, value: rows.map(\.id))
            }
        }
    }
}

extension SettingsGroup where Help == EmptyView {
    init(title: LocalizedStringResource? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, content: content) { EmptyView() }
    }
}

nonisolated enum SettingsLayout {
    /// 宽处左边标题那一栏。
    static let titleColumn: CGFloat = 128
    /// 行区最宽到这里：名字与控件不隔半屏。
    static let rows: CGFloat = 560
    /// 窄于它时标题在上、Cue 的头像变小。
    static let wideFrom: CGFloat = 560
}

extension EnvironmentValues {
    @Entry var settingsWide = false
}

/// 设置里气泡的内容：一行标题，下面是明细。
struct SettingBubble<Content: View>: View {
    let title: LocalizedStringResource
    var width: CGFloat = 360
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            Text(verbatim: String(localized: title)).font(Typography.bodyStrong).foregroundStyle(palette.ink)
            content
        }
        .font(Typography.secondary)
        .foregroundStyle(palette.ink2)
        .lineLimit(nil)
        .padding(Spacing.block)
        .frame(width: width, alignment: .leading)
    }
}

/// 行尾选择菜单的样子：现在选的那个加展开箭头，同旁边的小按钮一样大。
struct SettingPick: View {
    let value: String

    var body: some View {
        HStack(spacing: Spacing.tight) {
            Text(verbatim: value).lineLimit(1)
            Chevron(.expand)
        }
        .modifier(ControlSurface(size: .compact))
    }
}

extension View {
    /// 行尾的小按钮。
    func settingAction() -> some View { buttonStyle(ControlButtonStyle(size: .compact)) }
}
