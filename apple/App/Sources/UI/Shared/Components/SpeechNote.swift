import CueStore
import CueSync
import SwiftUI

/// 一句还没读到，走不动、没送到时说为什么、怎么办。在途的不说：气泡自己看得出。
struct SpeechNote: View {
    let said: Said
    let stage: SpeechStage
    /// 退回来的字放回哪个输入框
    let box: Binding<ComposerDraft>
    let look: BubbleLook
    @State private var confirmingAgain = false
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch stage {
        case .underway, .asleep: EmptyView()
        case .queued: line(String(localized: "做完手上这一步就读"))
        case .offline:
            let status = services.syncing.state.status
            if stage.speaks(status) { line(SyncSummary(status).title) }
            if status == .noAccount { button(SyncSummary.settingsTitle) { openURL(SyncSummary.settings) } }
        case .preparing(let reason):
            line(reason)
            button(String(localized: "撤回")) { workspace.remove(said) }
        case .unconfirmed(let reason):
            line(reason)
            button(String(localized: "重发…")) { confirmingAgain = true }
                .dialog("要重发吗？", isPresented: $confirmingAgain, message: "上一条可能已经执行，重发可能让 Agent 重复操作。", buttons: [
                    DialogButton(title: "重发") { workspace.resend(said, restoringInto: box) },
                ])
        case .failed(let reason):
            line(reason).alwaysSelectable()
            button(String(localized: "重发")) { workspace.resend(said, restoringInto: box) }
        }
    }

    /// 会话页挨着气泡的右沿；Cue 页的对话里写在天上（`OnSky`），颜色照天上那一套。
    @ViewBuilder private func line(_ text: String) -> some View {
        if look == .session { NoteWords(text: text, failed: stage.failed) } else { OnSky { NoteWords(text: text, failed: stage.failed, palette: $0) } }
    }

    /// 自己有底，不写在天上：天上是一颗玻璃，同 Cue 开口时给的那几颗。
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(ControlButtonStyle(kind: look == .session ? .secondary : .glass, size: .inline))
            #if os(iOS)
            // 排版按看得见的那一颗，点得到的那一圈伸在外面：算进来的话钮底下空出一截
            .padding(.vertical, (ControlSize.inline.height - ControlSize.target) / 2)
            #endif
    }
}

/// 等着连上、等那台 Mac 醒的，跟在那句话后面的记号；为什么念给读屏。
struct SpeechMark: View {
    let stage: SpeechStage?
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        switch stage {
        case .offline: Image(.syncOff).font(Glyph.small).foregroundStyle(palette.ink3).frame(width: Self.side).iconLabel(SyncSummary(services.syncing.state.status).held)
        case .asleep: AwayGlyph(remoteOff: false, side: Self.side).iconLabel(String(localized: "那台 Mac 离线，消息会在它上线后自动送达"))
        default: EmptyView()
        }
    }

    static let gap = Spacing.item
    private static let side: CGFloat = 17

    /// 在字旁边占多宽（`BubbleWidth.aside`）
    static func room(_ stage: SpeechStage?) -> CGFloat { stage?.waits == true ? gap + side : 0 }
}

private struct NoteWords: View {
    let text: String
    let failed: Bool
    var palette: Palette?
    @Environment(\.palette) private var around

    var body: some View {
        let palette = palette ?? around
        Text(verbatim: text)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .font(Typography.caption).foregroundStyle(failed ? palette.failure : palette.ink2)
    }
}
