import CueStore
import CueSync
import SwiftUI

/// 你说的一句，从在途到落进对话是同一个视图：点开着的、量过的，落下时都留着。
struct SpeechBubble: View {
    /// 在途的、没送到的：说给谁、到哪了（`said`），退回来的字放回哪个输入框（`box`）
    struct Underway {
        let said: Said
        let box: Binding<ComposerDraft>
    }

    let id: UUID
    let text: String
    let underway: Underway?
    var showsDelivered = true
    var session: SessionState?
    var fromCue = false
    var caller: ChatCaller?
    var marksTransit = true
    let look: BubbleLook
    var acts = Acts.platform
    let actions: (Speech.Trip?) -> MessageActions
    @State private var confirmingAgain = false
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        let trip = underway?.said.trip(at: services.speech)
        let shown = if let underway, let trip { bubble(underway, trip) } else { BubbleTrip.arrived }
        VStack(alignment: .trailing, spacing: look.statusSpacing) {
            UserBubble(
                id: id, stored: text, look: look, trip: shown, fromCue: fromCue, caller: caller, marksTransit: marksTransit,
                menu: acts == .menu ? actions(trip) : nil)
            if let underway, let trip { status(underway, trip) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        #if os(macOS)
        .gapBar(acts == .bar ? actions(trip) : nil)
        #endif
    }

    @ViewBuilder private func status(_ underway: Underway, _ trip: Speech.Trip) -> some View {
        let said = underway.said
        if case .preparing(let reason) = trip {
            line(reason) { $0.ink3 }
            button(String(localized: "撤回")) { workspace.remove(said) }
        } else if let reason = trip.unconfirmedReason {
            line(reason) { $0.ink3 }
            button(String(localized: "重发…")) { confirmingAgain = true }
                .dialog("要重发吗？", isPresented: $confirmingAgain, message: "上一条可能已经执行，重发可能让 Agent 重复操作。原消息会保留。", buttons: [
                    DialogButton(title: "重发") { workspace.sayAgain(said, restoringInto: underway.box) },
                ])
        } else if case .failed(let undelivered) = bubble(underway, trip) {
            line(undelivered.reason) { $0.failure }.alwaysSelectable()
            button(String(localized: "重发"), action: undelivered.resend)
        } else if trip == .sending, !services.speech.reaches(said.host) {
            // 同步不通、到不了 Mac：这句停在“发送中”不会自己失败，说清为什么、怎么办。没开 iCloud 的给一个去设置的钮
            let status = services.syncing.state.status
            line(SyncSummary(status).held) { $0.ink2 }
            if status == .noAccount { button(SyncSummary.settingsTitle) { openURL(SyncSummary.settings) } }
        } else if trip.inTransit, case .cue(_, let host?) = said, services.speech.knowsAsleep(host) {
            line(String(localized: "那台 Mac 离线，消息会在它上线后自动送达")) { $0.ink2 }
        }
    }

    private func bubble(_ underway: Underway, _ trip: Speech.Trip) -> BubbleTrip {
        let said = underway.said
        return switch trip {
        case .sending, .sent:
            if case .request(let request) = said { .sending(.of(request, session: session, trip: trip)) } else { .sending(trip == .sent ? .sent : .sending) }
        case .preparing: .arrived
        case .unconfirmed: .sending(.unconfirmed)
        case .delivered: showsDelivered ? .delivered(said.roundTrip.map { SessionClock.duration(Double($0.components.seconds)) }) : .arrived
        case .failed(let failure):
            .failed(Undelivered(reason: failure.text, resend: { workspace.resend(said, restoringInto: underway.box) }, remove: { workspace.remove(said) }))
        }
    }

    /// 气泡下面说它怎么了的那一句：会话页挨着气泡的右沿；Cue 页写在天上（`OnSky`），颜色照天上那一套。
    private func line(_ text: String, color: @escaping (Palette) -> Color) -> some View {
        Group {
            if look == .session { written(text, color(palette)) } else { OnSky { written(text, color($0)) } }
        }
    }

    private func written(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .font(Typography.caption).foregroundStyle(color)
    }

    /// 那一句底下的钮有自己的底，不写在天上：天上是一颗玻璃，同 Cue 开口时给的那几颗。
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(ControlButtonStyle(kind: look == .session ? .secondary : .glass, size: .inline))
    }
}

nonisolated extension Speech.Failure {
    var text: String { switch self { case .reported(let reason): reason } }
}
