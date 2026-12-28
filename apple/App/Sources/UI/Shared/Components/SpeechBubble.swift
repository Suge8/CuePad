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
    var arrivesLate = false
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
                actions: acts == .menu ? actions(trip) : nil, acts: acts)
            if let underway, let trip { status(underway, trip) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        #if os(macOS)
        .gapBar(acts == .bar ? actions(trip) : nil)
        #endif
        .transition(arrivesLate ? .arrival : .entry)
    }

    @ViewBuilder private func status(_ underway: Underway, _ trip: Speech.Trip) -> some View {
        let said = underway.said
        if case .preparing(let reason) = trip {
            placed { palette in
                VStack(alignment: .trailing, spacing: Spacing.tight) {
                    Text(verbatim: reason)
                    Button("撤回") { workspace.remove(said) }.buttonStyle(PressStyle(.inline))
                }
                .font(Typography.caption).foregroundStyle(palette.ink3)
            }
        } else if let reason = trip.unconfirmedReason {
            placed { palette in
                VStack(alignment: .trailing, spacing: Spacing.tight) {
                    Text(verbatim: reason)
                    Button("再说一次…") { confirmingAgain = true }.buttonStyle(PressStyle(.inline))
                }
                .font(Typography.caption).foregroundStyle(palette.ink3)
            }
            .dialog("再说一次？", isPresented: $confirmingAgain, message: "上一句可能已经执行，再说一次可能让 Agent 重复操作。原请求会保留。", buttons: [
                DialogButton(title: "再说一次") { workspace.sayAgain(said, restoringInto: underway.box) },
            ])
        } else if case .failed(let undelivered) = bubble(underway, trip) {
            placed { failedLine(undelivered, $0) }
        } else if trip == .sending, !services.speech.reaches(said.host) {
            placed { heldLine(services.syncing.state.status, $0) }
        } else if trip.inTransit, case .cue(_, let host?) = said, services.speech.knowsAsleep(host) {
            placed { held(String(localized: "那台 Mac 没开：这句先留着，它一开就自动送到"), $0) }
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

    /// 气泡下面那几行：会话页挨着气泡的右沿；Cue 页写在天上（`OnSky`），颜色照天上那一套
    @ViewBuilder private func placed(@ViewBuilder _ line: @escaping (Palette) -> some View) -> some View {
        if look == .session { line(palette).padding(.trailing, look.statusInset) } else { OnSky(content: line) }
    }

    /// 同步不通、到不了 Mac：这句停在“发送中”不会自己失败，说清为什么、怎么办。没开 iCloud 的给一个去设置的钮。
    private func heldLine(_ status: SyncStatus, _ palette: Palette) -> some View {
        VStack(alignment: .trailing, spacing: Spacing.tight) {
            held(SyncSummary(status).held, palette)
            if status == .noAccount {
                Button(SyncSummary.settingsTitle) { openURL(SyncSummary.settings) }.emphasis(.bold).buttonStyle(PressStyle(.inline))
            }
        }
    }

    private func held(_ line: String, _ palette: Palette) -> some View {
        Text(verbatim: line)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .font(Typography.caption).foregroundStyle(palette.ink2)
    }

    private func failedLine(_ undelivered: Undelivered, _ palette: Palette) -> some View {
        VStack(alignment: .trailing, spacing: Spacing.tight) {
            Text(verbatim: undelivered.reason)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .alwaysSelectable()
            HStack(spacing: 0) {
                Text("未送达，")
                Button(String(localized: "重发"), action: undelivered.resend)
                    .emphasis(.bold)
                    .buttonStyle(PressStyle(.inline))
                    .contentShape(.rect.inset(by: -14))
            }
        }
        .font(Typography.caption).foregroundStyle(palette.failure)
    }
}

nonisolated extension Speech.Failure {
    var text: String { switch self { case .reported(let reason): reason } }
}
