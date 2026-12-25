import CueStore
import CueText
import SwiftUI

/// 你点名叫来的那一位（`HelperCall`），排在点名的那句话下面：谁、在做什么、做了多久；做完就写它的结论。点它进它自己的会话。
struct HelperCard: View {
    let call: HelperCall
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    private static let reach = Spacing.block + Spacing.item

    var body: some View {
        Button { if let session = call.session { workspace.openSession(session.id, sessionID: session.sessionID) } } label: {
            VStack(alignment: .leading, spacing: Spacing.hair) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                    Text("\(call.agent.mark.image) \(call.agent.name)").font(Typography.bodyStrong).foregroundStyle(palette.ink)
                    Text(call.label).font(Typography.meta).foregroundStyle(call.shown.labelTint(palette)).contentTransition(.opacity)
                    Spacer(minLength: Spacing.item)
                    clock.font(Typography.meta).foregroundStyle(palette.ink3)
                    if call.session != nil { Image(.forward).font(Typography.meta).foregroundStyle(palette.ink3) }
                }
                .lineLimit(1)
                Text(verbatim: call.line).font(Typography.secondary).foregroundStyle(palette.ink2)
                    .lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(call.line).transition(.opacity)
            }
            .padding(.leading, Self.reach).padding(.trailing, Spacing.block).padding(.vertical, Spacing.group)
            .background { StateGlow(shown: call.shown, reach: Self.reach, radius: Radius.card) }
            .paper()
            .contentShape(.rect(cornerRadius: Radius.card))
        }
        .buttonStyle(PressStyle(.button))
        .disabled(call.session == nil)
        .animation(Motion.fade, value: call.answer.stage)
        .transition(.arrival)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Dotted(call.agent.name, call.label, call.line).spoken)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("打开会话")
    }

    @ViewBuilder private var clock: some View {
        if call.isRunning {
            LiveText(style: SessionClock.running(since: call.at).live(.list))
        } else if let end = call.endedAt {
            Text(verbatim: SessionClock.duration(end.timeIntervalSince(call.at)))
        }
    }
}

nonisolated extension HelperCall {
    var isRunning: Bool { [.sending, .working, .answerPending].contains(answer.stage) }

    var shown: SessionShown {
        switch answer.stage {
        case .sending, .working, .answerPending: SessionShown(status: .working(.thinking))
        case .waitingForUser: SessionShown(status: .asking)
        case .failed, .notDelivered: SessionShown(status: .failed(.other))
        case .interrupted: SessionShown(status: .interrupted)
        case .answered, .noAnswer, .ended: SessionShown(status: .resting)
        }
    }

    var label: String {
        switch answer.stage {
        case .sending: String(localized: "正在叫它来")
        case .working, .answerPending: String(localized: "工作中")
        case .waitingForUser: String(localized: "等你回答")
        case .answered: String(localized: "已交回")
        case .noAnswer, .ended: String(localized: "没有回答")
        case .failed: String(localized: "失败")
        case .notDelivered: String(localized: "没能叫来")
        case .interrupted: String(localized: "被中断")
        }
    }

    /// 做着时写要它做什么，停下后写它说的第一句、它在问什么、为什么没成
    var line: String {
        let said = answer.stage == .answered ? MarkdownBlock.firstSentence(answer.reply) : answer.detail
        return said.flatMap { $0.isEmpty ? nil : $0 } ?? SessionProgress.firstLine(asked) ?? asked
    }
}
