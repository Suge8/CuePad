import CueStore
import CueSync
import Foundation

struct SessionAlert: Equatable, Identifiable {
    let id = UUID()
    let session: UUID
    let kind: AlertKind
    let name: TaskName
    let body: String?
    let status: SessionShown.Status
    /// 留给他的那一停；别的提示没有
    let left: CueLeft?

    init(_ item: SessionListItem, _ kind: AlertKind, cue: CueDuty?, left: CueLeft? = nil) {
        self.left = left
        let state = item.state
        session = state.id
        self.kind = kind
        name = item.name(at: .always())
        body = switch state.state {
        case .known(.error): SessionProgress.firstLine(state.detail)
        case .known(.settled) where !state.answered: nil
        default: state.awaited?.line
        }
        status = SessionShown(state, talk: item.talk, cue: cue, at: .always()).status
    }

    var content: (title: String, body: String) {
        AlertText.content(title: name.title, body: body, kind: kind, status: status)
    }

    var text: Dotted { Dotted("\(content.title)：\(content.body)") }
}

struct SessionAlertTracker {
    /// 没选过档、Cue 也没留过话的值班：会话停下都归他
    private static let allYours = CueDuty(name: "")

    private var seen: [UUID: SessionState] = [:]
    /// 每条会话已经知道的那一停（不论归谁）：改档位、Cue 上岗让它归了他，不是它又停了一次
    private var stops: [UUID: Date] = [:]
    /// Cue 亲手留给他的；没值班是 nil
    private var handed: [CueLeft]?
    private var unanswered: Set<UUID> = []

    mutating func alerts(for live: [SessionListItem], cue: CueDuty?, since active: Date = .distantPast) -> [SessionAlert] {
        let known = stops, justHanded = handed.map { before in cue?.left.filter { !before.contains($0) } ?? [] } ?? []
        defer {
            seen = Dictionary(live.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
            for item in live where Self.allYours.leftToYou(item.state) || cue?.leftToYou(item.state) == true { stops[item.id] = item.state.yourStop.since }
            handed = cue?.left
        }
        return live.compactMap { item -> SessionAlert? in
            guard let previous = seen[item.id] else { return nil }
            if let cue, cue.leftToYou(item.state),
                known[item.id] != item.state.yourStop.since || (cue.tier(of: item.state) != .yours && justHanded.contains { $0.holds(for: item.state) }) {
                return item.state.leftAlert.map { SessionAlert(item, $0, cue: cue, left: CueLeft(stopOf: item.state)) }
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
