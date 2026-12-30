import SwiftUI

/// 设置页的一行（三端同一个）：左边名字，名字下面只写现状（按 `tone` 着色，`busy` 时句前一个小转圈）；行尾是控件。名字自己说清这一行管什么，不带说明。
/// 行尾控件只有四种：开关、选择菜单（`MenuButton` 套 `SettingPick`）、小按钮（`ControlButtonStyle(size: .compact)`）、键帽；明细进气泡（`bubble`）。
/// 行名本身就是现状时（同步行）给 `titleIsState`：着色与转圈落在名字上，下面那句是说明。`icon` 只给接入面板那种带品牌图形的行，设置页的行不带。
struct SettingRow<Control: View>: View {
    let title: LocalizedStringResource
    var icon: Image?
    var tone = StatusTone.calm
    var busy = false
    var status: Dotted?
    var titleIsState = false
    @ViewBuilder var control: Control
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
                    stateful(spins: titleIsState || status == nil) {
                        Text(verbatim: String(localized: title)).font(Typography.body).foregroundStyle(titleIsState ? palette.color(tone, muted: true) : palette.ink)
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

extension EnvironmentValues {
    /// 设置的宽处：标题自己一列在左，内容在右；窄处标题在内容上面。
    @Entry var settingsTitlesAside = false
}

/// 设置的一组：图标与标题，和它的行。
struct SettingsGroup<Content: View>: View {
    let title: LocalizedStringResource
    let icon: Icon
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette
    @Environment(\.settingsTitlesAside) private var aside
    @ScaledMetric(relativeTo: .headline) private var iconWidth: CGFloat = 20

    var body: some View {
        let layout = aside
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SettingsLayout.columnGap)) : AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.item))
        layout {
            HStack(spacing: Spacing.item) {
                Image(icon).font(Glyph.controlBold).foregroundStyle(palette.signature).frame(width: iconWidth)
                Text(verbatim: String(localized: title)).font(Typography.bodyStrong).foregroundStyle(palette.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            .frame(width: aside ? SettingsLayout.titles : nil, alignment: .leading)
            .frame(minHeight: aside ? nil : ControlSize.target)
            Group(subviews: content) { rows in
                VStack(spacing: SettingsLayout.rowGap) {
                    ForEach(rows) { $0 }
                }
                .animation(Motion.fade, value: rows.map(\.id))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

nonisolated enum SettingsLayout {
    /// 页有这么宽才给标题单独一列。
    static let wideFrom: CGFloat = 680
    static let titleAscent: CGFloat = 14
    static let narrow: CGFloat = 520
    static let titles: CGFloat = 148
    static let columnGap = Spacing.part
    static let wide = titles + columnGap + narrow
    #if os(iOS)
    static let rowGap = Spacing.tight
    #else
    static let rowGap = Spacing.item
    #endif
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

/// 出错的原文，发给开发者时能整段复制。
struct SettingDetails: View {
    let text: String
    @State private var shown = BubbleSwitch()

    var body: some View {
        Button("详情") { shown.toggle() }.settingAction()
            .bubble($shown) { SettingBubble(title: "详情") { Text(text).font(Typography.caption.monospaced()).alwaysSelectable() } }
    }
}

/// 几张并排、挑一张的卡：差在哪直接画在卡上，点哪张就是哪张，选中的描墨色粗边。
struct ChoiceCard<Content: View>: View {
    let chosen: Bool
    let choose: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.palette) private var palette

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.block)
        Button(action: choose) {
            content
                .fixedSize(horizontal: false, vertical: true)
                .padding(Spacing.group)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(chosen ? palette.signatureWash : palette.paper, in: shape)
                .overlay { shape.strokeBorder(chosen ? palette.ink : palette.hair, lineWidth: chosen ? 2 : 1) }
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityAddTraits(chosen ? .isSelected : [])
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
    /// 一组里打头的是图不是字：图的上沿与标题的字齐平（宽处组标题与内容按首行的基线对齐）。
    func settingPicture() -> some View { alignmentGuide(.firstTextBaseline) { $0[.top] + SettingsLayout.titleAscent } }

    /// 行尾的小按钮。
    func settingAction() -> some View { buttonStyle(ControlButtonStyle(size: .compact)) }
}
