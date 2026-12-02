import SwiftUI

/// 设置页的一行（三端同一个）：图标、名字，名字下面只写现状（按 `tone` 着色）；行尾是控件，说明进问号气泡，问号挨在控件前。
/// 行尾控件只有四种：开关、带箭头的选择菜单（`MenuButton`）、小按钮（`ControlButtonStyle(size: .compact)`）、键帽；明细进气泡（`bubble`）。
struct SettingRow<Control: View, Help: View>: View {
    let title: LocalizedStringResource
    let icon: Image
    var tone = StatusTone.calm
    var busy = false
    var status: Dotted?
    @ViewBuilder var control: Control
    @ViewBuilder var help: Help
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 20

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.item)) : AnyLayout(HStackLayout(spacing: Spacing.group))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
                mark.frame(width: iconWidth)
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    HStack(spacing: Spacing.hair) {
                        Text(title).font(Typography.body).foregroundStyle(palette.ink)
                        if Help.self != EmptyView.self { HelpButton(kind: .icon, size: .inline) { help }.padding(.vertical, -Spacing.tight) }
                    }
                    if let status {
                        Text(status).foregroundStyle(palette.color(tone, muted: true))
                            .id(status)
                            .transition(.handOff)
                    }
                }
                .font(Typography.meta)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            control
                .padding(.leading, stacked ? iconWidth + Spacing.group : 0)
        }
        .frame(minHeight: ControlSize.target)
        .animation(Motion.fade, value: tone)
        .animation(Motion.fade, value: busy)
        .animation(Motion.fade, value: status)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var mark: some View {
        ZStack {
            if busy {
                Spinner(.small).transition(.handOff)
            } else {
                icon.foregroundStyle(palette.color(tone))
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.handOff)
            }
        }
    }
}

extension SettingRow where Help == EmptyView {
    init(
        title: LocalizedStringResource, icon: Image, tone: StatusTone = .calm, busy: Bool = false, status: Dotted? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.init(title: title, icon: icon, tone: tone, busy: busy, status: status, control: control) { EmptyView() }
    }
}

/// 设置的一组：不上卡、不画线，靠标题与留白分组。宽处标题在左一栏、几行在右；窄处标题在上。
struct SettingsGroup<Content: View>: View {
    var title: LocalizedStringResource?
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette
    @Environment(\.settingsWide) private var wide

    static var titleColumn: CGFloat { 128 }

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.block)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.tight))
        layout {
            if let title {
                Text(title).font(Typography.bodyStrong).foregroundStyle(palette.ink)
                    .frame(minHeight: ControlSize.target)
                    .frame(width: wide ? Self.titleColumn : nil, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            } else if wide {
                Color.clear.frame(width: Self.titleColumn, height: 0)
            }
            Group(subviews: content) { rows in
                VStack(spacing: Spacing.group) {
                    ForEach(rows) { $0 }
                }
                .animation(Motion.fade, value: rows.map(\.id))
            }
        }
    }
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
            Text(title).font(Typography.bodyStrong).foregroundStyle(palette.ink)
            content
        }
        .font(Typography.secondary)
        .foregroundStyle(palette.ink2)
        .lineLimit(nil)
        .padding(Spacing.block)
        .frame(width: width, alignment: .leading)
    }
}

extension View {
    /// 行尾的小按钮。
    func settingAction() -> some View { buttonStyle(ControlButtonStyle(size: .compact)) }
}
