import CueStore
import SwiftUI

/// 一条会话此刻问的那一问：答到哪了、怎么选、怎么答。会话页的提问框（`SessionDock`）与看板上当场答的（`BoardAnswers`）是同一套。
@MainActor struct Asking {
    let session: SessionState
    let question: Question
    /// 答这一问的那条请求，读到了才有
    let request: DeliveryRequest?
    let workspace: Workspace

    var state: AskState {
        AskState(question, request: request, flying: workspace.launching.answer(to: question), picked: workspace.services.settings.draftAnswer(for: session.id).picked, at: workspace.services.speech)
    }

    func pick(_ picks: [String]) {
        let said = question.choices.filter { picks.contains($0.pick) }.map(\.label).formatted(.list(type: .and, width: .narrow))
        workspace.services.settings.pick(DraftAnswer.Picked(prompt: question.promptID, picks: picks, said: said), for: session.id)
    }

    /// 点一下就答：先当选好的记下，发不出去（它的 Mac 刚睡着）时还留着。
    func tap(_ value: AnswerValue) {
        pick([value.pick])
        workspace.answer(
            SessionAddress(session), Workspace.Answering(question: question, picks: [value.pick], tapped: true), from: workspace.services.settings.replyDraftBinding(for: session.id))
    }

    /// 点一下就答出去的钮露面、挪动、从盖着的一层底下露出来之后，这么久内不认点按与数字键：照着刚才的样子按下去，会替没看过的命令点了批准。
    /// Agent 并发调工具时答完一条下一条当场顶上来，看板上几问摞着、上一条走了底下的也顶上来，钮的字还一样。
    /// 同 Chromium 敏感弹窗的输入保护，取系统的双击间隔（Mac 跟系统设置走，默认 0.5 秒；手机没有这项，用同样的 0.5 秒）。
    static var settle: Duration {
        #if os(macOS)
        .seconds(NSEvent.doubleClickInterval)
        #else
        .milliseconds(500)
        #endif
    }
}

extension TaskBoard.Held.Ask {
    /// 在看板上就答得完的一问：一句话问完、几个短选项里挑一个，整句与选项都看得全。
    /// 长的、要写字的、能选几项的、选项另有说明的进去答：没看全的不许在这里点掉。
    var quick: Question? {
        guard let question = session.answerableQuestion, question.multiple != true, question.notes == nil,
              question.text.count <= 80, !question.text.contains(where: \.isNewline) else { return nil }
        let choices = question.choices
        return (1...3).contains(choices.count) && choices.allSatisfy { $0.label.count <= 12 } ? question : nil
    }
}
