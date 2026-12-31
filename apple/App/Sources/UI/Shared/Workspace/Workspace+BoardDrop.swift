import CueStore
import Foundation

extension Workspace {
    func drop(_ drop: TaskBoard.Drop) {
        switch drop {
        case .place(let id, let move?): self.move(id, to: move.slot, after: move.after)
        case .place(_, nil): break
        case .backToTodo(let id, let move): perform { try await $0.returnToTodo(id, to: move?.slot, after: move?.after) }
        case .start(let task):
            let sent = start(task)
            answer { _ in await sent?.value }
        case .finish(let item): answer { try await $0.confirmComplete(item.id, anchored: false) }
        }
    }

    var asksAboutDrop: Bool { sessionAsk != nil || answering > 0 }

    func declineDrop() { dropDeclines += 1 }

    func answer(_ work: @escaping @MainActor (Workspace) async throws -> Void) {
        answering += 1
        attempt {
            defer { self.answering -= 1 }
            try await work(self)
        }
    }

}
