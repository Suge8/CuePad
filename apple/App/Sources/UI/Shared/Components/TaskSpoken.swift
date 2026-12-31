import CueStore
import SwiftUI

extension View {
    func taskSpoken(
        _ task: Card, title: String, subtasks: TaskProgress?, next: TaskNext?, aside: String? = nil, open: @escaping () -> Void, follow: @escaping () -> Void,
        ringed: Bool = true, @ViewBuilder more: () -> some View = { EmptyView() }
    ) -> some View {
        modifier(TaskSpoken(task: task, title: title, subtasks: subtasks, next: next, aside: aside, open: open, follow: follow, ringed: ringed, more: more()))
    }
}

private struct TaskSpoken<More: View>: ViewModifier {
    let task: Card
    let title: String
    let subtasks: TaskProgress?
    let next: TaskNext?
    let aside: String?
    let open: () -> Void
    let follow: () -> Void
    /// 行首有那个圈的（任务行），激活是勾完成；没有的（看板卡）是打开
    let ringed: Bool
    let more: More
    @Environment(Workspace.self) private var workspace
    @Environment(\.taskStructure) private var structure


    func body(content: Content) -> some View {
        let done = task.status == .done
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Dotted(title, subtasks.map(TaskCopy.progress), next?.speech, aside).spoken)
            .accessibilityValue(TaskSpeech.value(done ? .done : task.status))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(ringed ? TaskSpeech.toggle(done: done) : "")
            .accessibilityAction { if ringed { workspace.toggle(task) } else { open() } }
            .accessibilityActions {
                if ringed { Button("打开", action: open) } else { Button(TaskSpeech.toggle(done: done)) { workspace.toggle(task) } }
                more
                switch next {
                case .start: Button("开始", action: follow)
                case .agent: Button("查看 Agent 进展", action: follow)
                case nil: EmptyView()
                }
                RowActionButtons(actions: TaskStructure.spoken.compactMap { $0.rowAction(on: task, in: workspace, structure: structure) }, place: .spoken)
            }
    }
}
