import CueStore
import Foundation
import Observation

@Observable
final class Launching {
    private struct Pressed: Equatable {
        let id: UUID
        let target: SendingTarget
        let answering: Workspace.Answering?
        /// 说的话；答一问的不摆成水滴，是 nil
        let said: String?
    }

    private var pressed: [Pressed] = []
    /// 重发的顶替了哪一句
    private var replaced: [UUID: UUID] = [:]

    func contains(_ target: SendingTarget) -> Bool { pressed.contains { $0.target == target } }

    func begin(_ id: UUID, to target: SendingTarget, answering: Workspace.Answering? = nil, said: String? = nil, replacing old: UUID? = nil) {
        replaced[id] = old
        pressed.append(Pressed(id: id, target: target, answering: answering, said: said))
    }

    /// 输入框上挂着的几颗：库里读到的（`stored`），加上按下了、还没读到的（`known` 是读到的）。
    /// 重发的就是原来那一颗：旧的从库里收走要过一会儿才读到，两句一起摆就是两颗
    func drops(_ stored: [SpokenDrop], to target: SendingTarget, besides known: some Collection<UUID>) -> [SpokenDrop] {
        let gone = Set(replaced.values)
        let fresh = pressed.filter { $0.target == target && !known.contains($0.id) }.compactMap { press in
            press.said.map { SpokenDrop(id: press.id, text: $0, stage: .underway) }
        }
        return (stored + fresh).filter { !gone.contains($0.id) }.map { drop in
            var drop = drop
            while let old = replaced[drop.place] { drop.place = old }
            return drop
        }
    }

    /// 按下了、会话页还没读到的那次作答
    func answer(to question: Question) -> (id: UUID, picks: [String])? {
        pressed.last { $0.answering?.question.promptID == question.promptID && question.promptID != nil }.map { ($0.id, $0.answering?.picks ?? []) }
    }

    func holds(_ id: UUID) -> Bool { pressed.contains { $0.id == id } }

    func release(_ id: UUID) { pressed.removeAll { $0.id == id } }

    /// 没写成：它顶替的那句还在的话照旧摆出来
    func undo(_ id: UUID) {
        replaced[id] = nil
        release(id)
    }

    func observed(_ target: SendingTarget, seen: (UUID) -> Bool) {
        guard let last = pressed.lastIndex(where: { $0.target == target && seen($0.id) }) else { return }
        pressed = pressed.enumerated().filter { $0.offset > last || $0.element.target != target }.map(\.element)
    }
}

extension SendingTarget {
    init(_ session: SessionState) { self.init(host: session.hostID, target: session.target) }
    init(_ session: SessionAddress) { self.init(host: session.host, target: session.target) }
}
