import CueStore
import Foundation

nonisolated struct ProjectPageData: Sendable, Equatable {
    var project: Project?
    var cards: [Card]
    var tasks: TaskTree
    var done: [Card]
    var doneCount: Int
    var subtasks: [UUID: TaskProgress]
    var entries: [UUID: CardEntry]

    /// 已完成一次多露几件（`ProjectTasks` 的「还有 N 条」）；库里多读一页，点开时下一页已在手上
    static let donePage = 5

    /// 认这一页读到哪：换项目或已完成多露一页都重读
    struct Reading: Equatable {
        let project: UUID
        let doneShown: Int
    }

    static func read(_ project: UUID, doneShown: Int = donePage, from store: isolated CueStore) throws -> ProjectPageData {
        let tasks = try store.projectTasks(in: project, doneLimit: doneShown + donePage)
        let cards = try store.cards(in: project)
        return ProjectPageData(
            project: try store.project(project),
            cards: cards,
            tasks: TaskTree(tasks.trees.filter { $0.completedAt == nil }, all: tasks.trees),
            done: tasks.done,
            doneCount: tasks.doneCount,
            subtasks: tasks.progress,
            entries: Dictionary(uniqueKeysWithValues: cards.map { ($0.id, CardEntry($0)) }))
    }
}
