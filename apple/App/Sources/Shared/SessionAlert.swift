import CueStore
import CueSync
import Foundation

struct SessionAlert: Equatable, Identifiable {
    let id = UUID()
    let session: UUID
    let kind: AlertKind
    let name: TaskName
    let question: String?
    let reply: String?
    let failure: String?
    let status: SessionShown.Status

    init(_ item: SessionListItem, _ kind: AlertKind, cue: CueDuty?) {
        let state = item.state
        session = state.id
        self.kind = kind
        name = item.name(at: .always())
        question = SessionProgress.firstLine(state.question?.text)
        reply = state.answered ? SessionProgress.firstSentence(state.lastReply) : nil
        failure = state.state == .known(.error) ? SessionProgress.firstLine(state.detail) : nil
        status = SessionShown(state, delivery: item.delivery, cue: cue, at: .always()).status
    }

    var content: (title: String, body: String) {
        AlertText.content(title: name.title, question: question, reply: reply, failure: failure, kind: kind, status: status)
    }

    var text: Dotted { Dotted("\(content.title)：\(content.body)") }
}

struct SessionAlertTracker {
    private var seen: [UUID: SessionState] = [:]
    private var left: Set<UUID> = []
    private var unanswered: Set<UUID> = []

    mutating func alerts(for live: [SessionListItem], cue: CueDuty?, since active: Date = .distantPast) -> [SessionAlert] {
        let nowLeft = Set(live.filter { cue?.leftToYou($0.state) == true }.map(\.id))
        defer {
            seen = Dictionary(live.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
            left = nowLeft
        }
        return live.compactMap { item -> SessionAlert? in
            guard let previous = seen[item.id] else { return nil }
            if nowLeft.contains(item.id), !left.contains(item.id) {
                return item.state.leftAlert.map { SessionAlert(item, $0, cue: cue) }
            }
            var kind = item.state.stateSince >= active ? item.state.alert(since: previous) : nil
            let settled = item.state.state == .known(.settled)
            if kind == .settled, !item.state.answered {
                unanswered.insert(item.id)
                kind = nil
            } else if kind == nil, settled, item.state.answered, unanswered.contains(item.id) {
                kind = .settled
            }
            if kind != nil || !settled { unanswered.remove(item.id) }
            return kind.map { SessionAlert(item, $0, cue: cue) }
        }
    }
}
