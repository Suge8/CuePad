import CueStore
import Foundation

/// 一问答到哪了，只在这里算：没答时是选好的几项，按下后是按下的那次，会话页读到它之后是那条请求。提问框与回复框都照它画，不各看一份。
nonisolated struct AskState: Equatable {
    /// 画成选上的几项（`AnswerValue.pick`）；自己写的回答没有
    let picks: [String]
    /// 还没答、上一次没成的是 nil
    let trip: Speech.Trip?
    /// 上一次为什么没成
    let failure: String?

    var answered: Bool { trip != nil }

    init(_ question: Question, request: DeliveryRequest?, flying: (id: UUID, picks: [String])?, picked: DraftAnswer.Picked?, at moment: Speech.Moment) {
        let sent: [String] = switch request?.answer?.value {
        case .options(let several): several
        case let value?: [value.pick]
        case nil: []
        }
        let trip = request.map { Speech.trip($0, at: moment) }, mine = picked.flatMap { $0.prompt == question.promptID ? $0.picks : nil }
        let picks: [String]
        if let flying, flying.id != request?.id {
            (picks, self.trip, failure) = (flying.picks, .sending, nil)
        } else if let trip, trip.failure == nil {
            (picks, self.trip, failure) = (sent, trip, nil)
        } else {
            // 几项一起发的没送到，选的还在，改了再发；点一下就答的再点一次就是
            (picks, self.trip, failure) = (mine ?? (question.multiple == true ? sent : []), nil, trip?.failure?.text)
        }
        let choices = question.choices.map(\.pick)
        self.picks = picks.filter(choices.contains)
    }
}
