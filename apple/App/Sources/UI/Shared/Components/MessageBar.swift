import SwiftUI

/// 一句话的操作（`MessageActions` 同一份）画成一排只有图标的小钮，图标的边对齐这句话的边
struct MessageBar: View {
    let actions: MessageActions
    var height = Self.height
    @Environment(\.skyPage) private var onSky

    static let above = Spacing.tight
    #if os(macOS)
    static let height: CGFloat = 28
    fileprivate static let glyph = Glyph.rowSize, font = Glyph.row
    #else
    static let height: CGFloat = 32
    fileprivate static let glyph = Glyph.controlSize, font = Glyph.control
    #endif
    /// 一轮末尾那一排比没有它时多占的高：它底下吃掉一份条与条之间的间距
    static let taken = above + height - below
    fileprivate static let below = Spacing.block
    fileprivate static let bleed = (ControlSize.target - glyph) / 2

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MessageMenu.sections(for: actions.kind).flatMap(\.self), id: \.self) { item in
                let action = MessageAction(item: item, message: actions, inBar: true)
                if item.worded { action.labelStyle(Worded()) } else { action }
            }
        }
        .labelStyle(.iconOnly).font(Self.font)
        .buttonStyle(BarButton(height: height))
        .skyInked(onSky)
        .frame(height: height)
        .padding(.horizontal, -Self.bleed)
        .accessibilityElement(children: .contain)
        .transition(.opacity)
    }
}

private struct Worded: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Spacing.tight) {
            configuration.icon
            configuration.title.font(Typography.meta).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, MessageBar.bleed)
    }
}

private struct BarButton: ButtonStyle {
    let height: CGFloat

    /// iOS 把点按区上下各再放宽约 12 点（iOS 27.0 模拟器上量的）：钮矮到放宽后正好占满这一排自己的地方，不碰上面最后一行字，也不进下一条
    private var reach: CGFloat {
        #if os(iOS)
        height - 2 * (12 - MessageBar.above)
        #else
        height
        #endif
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: ControlSize.target).frame(height: reach)
            .modifier(PressFeedback(pressed: configuration.isPressed, kind: .button))
            .contentShape(.rect)
    }
}

extension View {
    /// 一轮最后一条回复下面的那一排，靠左
    func roundBar(_ actions: MessageActions, _ reveal: BarReveal?, newest: Bool) -> some View { modifier(RoundBar(actions: actions, reveal: reveal, newest: newest)) }

    /// 长按或右键的菜单，与 `roundBar` 只留一条路：那一排出着就不出菜单。挂在里面那块字上，不挂在整条上：经过里的话有自己的菜单，抬起的也只该是这块字
    func roundMenu(_ actions: MessageActions) -> some View { modifier(RoundMenu(actions: actions)) }

    #if os(macOS)
    /// 自己那句下面靠右的一排，指针移上去才显：落在它与下一条之间已有的空里，不占高
    func gapBar(_ actions: MessageActions?) -> some View { modifier(GapBar(actions: actions)) }
    #endif
}

extension EnvironmentValues {
    /// 这条回复底下那一排出没出：没有它的（一轮中间的）、还没收尾的都算没出
    @Entry fileprivate var barOut = false
}

private struct RoundMenu: ViewModifier {
    let actions: MessageActions
    @Environment(\.barOut) private var barOut

    func body(content: Content) -> some View { content.contextMenu { if !barOut { actions } } }
}

private struct RoundBar: ViewModifier {
    let actions: MessageActions
    let reveal: BarReveal?
    #if os(macOS)
    @State private var hovering = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    #else
    private let hovering = true, voiceOver = false
    #endif
    /// 还在不在出字要等它排过一遍才报得上来：最新那条先当作在出字，不然这一排先露一下再收回去
    @State private var revealing: Bool

    init(actions: MessageActions, reveal: BarReveal?, newest: Bool) {
        self.actions = actions
        self.reveal = reveal
        _revealing = State(initialValue: newest)
    }

    func body(content: Content) -> some View {
        let out = reveal != nil && reveal != .waiting && !revealing
        // 藏着的一颗钮都不建，只留位置：一段对话里藏着几十颗，逐字说话时多 4.5% 的指令。旁白指不到，它开着时全摆出来
        let shown = out && (reveal == .always || hovering || voiceOver)
        VStack(alignment: .leading, spacing: 0) {
            content.environment(\.barOut, out).onPreferenceChange(StillRevealing.self) { [$revealing] in $revealing.wrappedValue = $0 }
            if reveal != nil {
                ZStack(alignment: .leading) {
                    if shown { MessageBar(actions: actions) }
                }
                .frame(height: MessageBar.height)
                .animation(Motion.fade, value: shown)
                .padding(.top, MessageBar.above)
            }
        }
        #if os(macOS)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .presetHover($hovering)
        #endif
        .padding(.bottom, reveal == nil ? 0 : -MessageBar.below)
    }
}

#if os(macOS)
private struct GapBar: ViewModifier {
    let actions: MessageActions?
    @State private var hovering = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static let height: CGFloat = 20
    /// 钮比图标高，往上收 1 点，图标才在两条之间的空里居中
    private static let reach = height - 1

    func body(content: Content) -> some View {
        content
            .padding(.bottom, Self.reach)
            .overlay(alignment: .bottomTrailing) {
                ZStack {
                    if let actions, hovering || voiceOver { MessageBar(actions: actions, height: Self.height) }
                }
                .animation(Motion.fade, value: hovering || voiceOver)
            }
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .presetHover($hovering)
            .padding(.bottom, -Self.reach)
    }
}
#endif
