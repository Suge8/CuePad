import CueStore
import Foundation
import Observation

@Observable
final class Launching {
    private struct Pressed: Equatable {
        let id: UUID
        let target: SendingTarget
        let answering: Workspace.Answering?
    }

    private var pressed: [Pressed] = []

    func contains(_ target: SendingTarget) -> Bool { pressed.contains { $0.target == target } }

    func begin(_ id: UUID, to target: SendingTarget, answering: Workspace.Answering? = nil) {
        pressed.append(Pressed(id: id, target: target, answering: answering))
    }

    /// 按下了、会话页还没读到的那次作答
    func answer(to question: Question) -> (id: UUID, picks: [String])? {
        pressed.last { $0.answering?.question.promptID == question.promptID && question.promptID != nil }.map { ($0.id, $0.answering?.picks ?? []) }
    }

    func holds(_ id: UUID) -> Bool { pressed.contains { $0.id == id } }

    func release(_ id: UUID) { pressed.removeAll { $0.id == id } }

    func observed(_ target: SendingTarget, seen: (UUID) -> Bool) {
        guard let last = pressed.lastIndex(where: { $0.target == target && seen($0.id) }) else { return }
        pressed = pressed.enumerated().filter { $0.offset > last || $0.element.target != target }.map(\.element)
    }
}

extension SendingTarget {
    init(_ session: SessionState) { self.init(host: session.hostID, target: session.target) }
    init(_ session: SessionAddress) { self.init(host: session.host, target: session.target) }
}
