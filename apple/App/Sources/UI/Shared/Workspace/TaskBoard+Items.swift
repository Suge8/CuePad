import CueStore
import Foundation

extension TaskBoard {
    /// 排成卡要的那些事实，一次读齐：看板活着的部分与今天以前做完的各读各的卡，卡长什么样同一份规则。
    nonisolated struct ItemParts {
        private let projects: [UUID: Project]
        private let steps: [UUID: TaskProgress]
        private let leaves: [UUID: Card]
        private let boards: [UUID: CueBoardItem]
        private let agents: [String: SessionListItem]
        private let results: [UUID: CueResult]
        private let previews: [UUID: PreviewItem]

        /// `finished` 是要配结果（结论与成果图）的那几件。
        init(_ store: isolated CueStore, tally: CueTally, cards: [Card], finished: [Card]) throws {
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
            results = try store.cueResults(of: finished)
            previews = try store.previews(Set(results.values.flatMap(\.shots).map(\.preview)))
        }

        func item(_ task: Card) -> Item {
            let progress = steps[task.id]
            let board = boards[task.id]
            return Item(
                task: task, project: projects[task.projectID], steps: progress, leaf: progress == nil ? task : leaves[task.id],
                agent: board?.session.flatMap { agents[$0.sessionID] }, reaching: board?.reaching ?? false, launch: board?.launch)
        }

        func finished(_ task: Card) -> Item {
            var done = item(task)
            guard let result = results[task.id] else { return done }
            done.evidence = result.evidence
            done.shot = result.shots.lazy.compactMap { shot in previews[shot.preview].map { CueShown(preview: $0, look: shot.look) } }.first
            return done
        }
    }
}
