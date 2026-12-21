import CueStore
import Foundation

extension TaskBoard {
    /// 排成卡要的那些事实，一次读齐：看板活着的部分与"更早做完的"列表各读各的卡，卡长什么样同一份规则。
    nonisolated struct ItemParts {
        private let projects: [UUID: Project]
        private let steps: [UUID: TaskProgress]
        private let leaves: [UUID: Card]
        private let boards: [UUID: CueBoardItem]
        private let agents: [String: SessionListItem]
        private let said: [UUID: String]
        private let shots: [UUID: CueShown]

        /// `finished` 是要配成果图的那几件，`launching` 是会话还没开成时拿要说的那句当名字的那几件（进行中的总算在内）。
        init(_ store: isolated CueStore, tally: CueTally, cards: [Card], finished: [Card], launching: [Card]) throws {
            projects = Dictionary(uniqueKeysWithValues: try store.projects().map { ($0.id, $0) })
            let steps = try store.subtaskProgress()
            self.steps = steps
            var leaves: [UUID: Card] = [:]
            for task in cards + tally.advancing.map(\.task) where steps[task.id] != nil && task.status == .inProgress {
                leaves[task.id] = try store.workingLeaf(of: task.id)
            }
            self.leaves = leaves
            let boards = Dictionary((tally.advancing + (try store.boardItems(cards))).map { ($0.id, $0) }) { first, _ in first }
            self.boards = boards
            agents = try store.sessionItems(sessionIDs: boards.values.compactMap(\.session?.sessionID))
            said = try store.launchPrompts(of: (launching + tally.advancing.map(\.task)).filter { $0.piSessionID == nil }.map(\.id))
            let results = try store.cueResultShots(of: finished)
            let previews = try store.previews(Set(results.values.joined().map(\.preview)))
            shots = results.compactMapValues { shots in shots.lazy.compactMap { shot in previews[shot.preview].map { CueShown(preview: $0, look: shot.look) } }.first }
        }

        func item(_ task: Card) -> Item {
            let progress = steps[task.id]
            let board = boards[task.id]
            return Item(
                task: task, project: projects[task.projectID], steps: progress, leaf: progress == nil ? task : leaves[task.id],
                agent: board?.session.flatMap { agents[$0.sessionID] }, reaching: board?.reaching ?? false, said: said[task.id])
        }

        func finished(_ task: Card) -> Item {
            var done = item(task)
            done.shot = shots[task.id]
            return done
        }
    }
}
