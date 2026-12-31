import CueStore
import SwiftUI

/// iOS 是系统菜单（`MenuButton`），Mac 弹 AppKit 菜单（`ChoiceMenu`，SwiftUI 在 Mac 上丢掉菜单项里的产品标志）。
struct AgentCapsule: View {
    let pick: AgentPick
    #if os(macOS)
    @State private var anchor = PopUpAnchor()
    #endif

    var body: some View {
        if !pick.choosable {
            label.accessibilityElement(children: .ignore).accessibilityLabel("用 \(pick.name)")
        } else {
            #if os(macOS)
            Button { if let view = anchor.view { ChoiceMenu.popUp(pick.menu, below: view) } } label: { label }
                .buttonStyle(PressStyle())
                .popUpAnchor(anchor)
                .accessibilityLabel("Agent")
                .accessibilityValue(pick.name)
            #else
            MenuButton(sections: pick.menu, accessibilityLabel: "Agent", value: pick.name) { label }
            #endif
        }
    }

    private var label: some View {
        let badge = ModelBadge(mark: pick.current.mark, binding: nil).readerHidden(true), name = Text(verbatim: pick.name).lineLimit(1).contentTransition(.opacity)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: ModelPick.gap) { badge; name }.fixedSize()
            if pick.session != nil { HStack(spacing: ModelPick.gap) { badge; name } }
            badge
        }
        .chip(menu: pick.choosable)
        .help(pick.name)
        .animation(Motion.fade, value: pick.name)
    }
}


struct ModelBadge: View {
    let mark: BrandMark?
    let binding: QuotaMeter.Window?
    @ScaledMetric(relativeTo: .footnote) private var side: CGFloat = 20

    var body: some View {
        ZStack {
            if let binding {
                QuotaRing(binding)
                    .animation(Motion.nudge, value: binding)
            }
            mark?.image
                .font(.system(size: side * 0.52))
                .contentTransition(.opacity)
        }
        .frame(width: side, height: side)
    }
}


/// SwiftUI 的 repeatForever 每帧在 App 进程里重算，一直没送达时会话页静止也占约 9% CPU，所以一层胶囊底色盖在内容上一明一暗，交给渲染服务（`LoopLayer` 的 `pulse`）。
struct Breathing: ViewModifier {
    let active: Bool
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.overlay {
            if active, Motion.loops { LoopLayer(kind: .pulse, color: palette.fill).mask { content }.allowsHitTesting(false) }
        }
    }
}
