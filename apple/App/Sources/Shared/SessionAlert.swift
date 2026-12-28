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
    /// Cue 亲手留给他的
    let handed: Bool
    let change: StateChange.Kind
    /// 刚发生的。断网后追上来的照样说一声，但不响、不震
    let fresh: Bool

    init(_ item: SessionListItem, _ kind: AlertKind, cue: CueDuty?, left: CueLeft? = nil, handed: Bool = false, fresh: Bool) {
        self.left = left
        self.fresh = fresh
        self.handed = handed
        let state = item.state
        change = StateChange.Kind(stopOf: state)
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

extension CueDuty {
    /// 这一次 Cue 亲手新留给他的，按哪一停认。原来没值班的不算：值班起来时名单上的是早先留的
    nonisolated static func handed(from old: CueDuty?, to new: CueDuty?) -> [CueLeft] {
        guard let old, let new else { return [] }
        return new.left.filter { left in !old.left.contains { ($0.sessionID, $0.since) == (left.sessionID, left.since) } }
    }
}

struct SessionAlertTracker {
    /// 没选过档、Cue 也没留过话的值班：会话停下都归他
    private static let allYours = CueDuty(name: "")

    private var seen: [UUID: SessionState] = [:]
    /// 每条会话已经知道的那一停（不论归谁）：改档位、Cue 上岗让它归了他，不是它又停了一次
    private var stops: [UUID: Date] = [:]
    /// 上一次的值班；没值班是 nil
    private var duty: CueDuty?
    private var unanswered: [UUID: Unanswered] = [:]

    /// 停下了、答的那句还没到的那一停：到的时候照停下那一刻说它是不是刚发生
    private struct Unanswered {
        let since: Date
        let fresh: Bool
    }

    /// `fresh`：这一停（或 Cue 这一交）是不是刚发生的
    mutating func alerts(
        for live: [SessionListItem], cue: CueDuty?, since active: Date = .distantPast, fresh: (SessionState, _ handed: Bool) -> Bool = { _, _ in true }
    ) -> [SessionAlert] {
        let known = stops, justHanded = CueDuty.handed(from: duty, to: cue)
        defer {
            seen = Dictionary(live.map { ($0.id, $0.state) }, uniquingKeysWith: { _, last in last })
            for item in live where item.state.state == .known(.waitingForUser) || Self.allYours.leftToYou(item.state) || cue?.leftToYou(item.state) == true { stops[item.id] = item.state.stateSince }
            duty = cue
        }
        return live.compactMap { item -> SessionAlert? in
            let state = item.state
            // 每次先取走，对得上这一停才算数：不论从哪条路说出去，都不会再说一遍，也串不到下一停
            let pending = unanswered.removeValue(forKey: item.id).flatMap { $0.since == state.stateSince && $0.since >= active && state.state == .known(.settled) ? $0 : nil }
            guard let previous = seen[item.id] else { return nil }
            let handed = justHanded.contains { $0.holds(for: state) }, just = pending?.fresh ?? fresh(state, false)
            if let cue, cue.leftToYou(state), (known[item.id] != state.stateSince && state.stateSince >= active) || (handed && !state.waitsForYou(duty)) {
                return SessionAlert(item, state.leftAlert, cue: cue, left: CueLeft(stopOf: state), handed: handed, fresh: handed ? fresh(state, true) : just)
            }
            let kind = pending == nil ? state.stateSince >= active ? state.alert(since: previous) : nil : .settled
            if kind == .settled, !state.answered {
                unanswered[item.id] = Unanswered(since: state.stateSince, fresh: just)
                return nil
            }
            return kind.map { SessionAlert(item, $0, cue: cue, fresh: just) }
        }
    }
}
