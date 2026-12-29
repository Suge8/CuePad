import CueEditor
import CueStore
import CueText
import Foundation

extension CueSelectionAction {
    static func convertToTasks(from card: Card, workspace: Workspace) -> CueSelectionAction {
        CueSelectionAction(title: String(localized: "转为任务", table: "Menu"), icon: .task) { stored in workspace.convertToTasks(stored, in: card.projectID) }
    }
}

extension Workspace {
    /// 只写这回改的那几个：别处同时填的别的变量不动。
    func saveVariables(_ values: [String: String], since old: [String: String], of card: Card) {
        let id = card.id, edited = values.filter { old[$0.key] != $0.value && card.variableValues[$0.key] != $0.value }
        guard !edited.isEmpty else { return }
        perform { try await $0.updateCard(id) { $0.variableValues.merge(edited) { $1 } } }
    }

    func convertToTasks(_ stored: String, in project: UUID) {
        let lines = CueLines.taskLines(stored), store = services.store
        attempt {
            for line in lines.reversed() { _ = try await store.createTask(line, in: project) }
            self.say(lines.isEmpty ? "选中的部分没有文字" : "已转为 \(lines.count) 个任务", tone: lines.isEmpty ? .failure : .done)
        }
    }
}
