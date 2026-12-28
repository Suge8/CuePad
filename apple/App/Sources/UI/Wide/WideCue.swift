import SwiftUI

struct CueButton: View {
    let fits: Bool
    var shown = false
    @Environment(Workspace.self) private var workspace

    #if os(macOS)
    static let reserve: CGFloat = Spacing.page + ControlMetrics.height + Spacing.item
    #endif

    var body: some View {
        let cue = workspace.cue
        Button {
            if shown { workspace.hideCue(fits: fits) } else { workspace.showCue() }
        } label: {
            avatar
                .cornerDot { CueDot() }
                .frame(width: ControlMetrics.height, height: ControlMetrics.height)
                .pressFace(.circle)
        }
        .buttonStyle(PressStyle(.button))
        .glass(in: .circle)
        .help(shown ? "收起 \(cue.name)" : fits ? "显示 \(cue.name)" : "看 \(cue.name)")
        .accessibilityLabel(cue.name)
        .accessibilityValue(shown ? Text("已展开") : Text("已收起"))
    }

    @ViewBuilder private var avatar: some View {
        if shown { CueAvatar(workspace.cue.beat, size: .row) } else { CueAvatar(workspace.cue.beat, size: .row).relaySpot(cue: .entry) }
    }
}

extension View {
    func cuePanel() -> some View { modifier(CuePanel()) }
}

/// Cue 在右栏时直接待在窗口的天上，没有板；右栏放不下、拉出来盖在纸上时（抽屉）是浮着的一块，带着自己那一块天（`SkyGround`）。
/// 两种都往里收一圈，里面排得一样；没有板的那种收的是安全区，不是框：对话照样滚到窗口边，不在天上被一条直线切断。
struct CuePanel: ViewModifier {
    static let float = Spacing.item
    private static let shape = RoundedRectangle(cornerRadius: Radius.sheet)
    @Environment(\.skyGround) private var ground
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        if ground == .drawer {
            content.clipShape(Self.shape).background { Self.shape.fill(palette.desk).elevation(.panel) }.padding(Self.float)
        } else {
            content.safeAreaPadding(Self.float)
        }
    }
}

struct CueDock<Column: View>: View {
    let sizes: WideMetrics
    let focus: WideFocus
    @ViewBuilder let column: (_ fits: Bool) -> Column
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let open = !sizes.cueFits && workspace.cueDrawer
        let shown = sizes.cueFits ? sizes.cue : open ? WideMetrics.cue : 0
        ZStack(alignment: .trailing) {
            if open { DrawerCatcher { workspace.hideCue(fits: false) }.transition(.identity) }
            WideColumnHost(slot: .cue, focus: focus, origin: sizes.window - shown, width: WideMetrics.cue, shape: WideMetrics.Shape(rail: -1, cue: shown), hidden: shown == 0) {
                column(sizes.cueFits)
                    .environment(\.skyGround, sizes.cueFits ? .window : .drawer)
                    .pageActive(shown > 0)
            }
            .frame(width: WideMetrics.cue)
            .padding(.trailing, shown - WideMetrics.cue)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .ignoresSafeArea([.container, .keyboard], edges: .vertical)
    }
}
