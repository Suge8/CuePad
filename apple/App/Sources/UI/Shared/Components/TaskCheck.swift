import CueStore
import SwiftUI

extension Workspace {
    func toggle(_ task: Card) {
        let id = task.id
        attempt { if task.status == .done { try await self.reopen(id) } else { try await self.confirmComplete(id) } }
    }
}

/// Mac 上不用 Button（`ListPress`）：成百上千地出现在任务行里，每颗 Button 一套焦点、按键与读屏的机器，150 条任务点开"还有 N 条"多约 55M 指令。
struct TaskCheckButton: View {
    let task: Card
    var subtasks: TaskProgress?
    var next: TaskNext?
    let size: CGFloat
    let target: CGSize
    /// 点进没激活的窗口的那一下落到哪（Mac，同系统按钮不接首击、落到下面的行上）。
    var rowTap: () -> Void = {}
    @Environment(Workspace.self) private var workspace

    var body: some View {
        trigger
        .accessibilityLabel(TaskSpeech.toggle(done: task.status == .done))
        .completionAsks(claiming: task.id)
    }

    private var ring: some View {
        TaskRingView(status: task.status, size: size, steps: subtasks, running: next?.isRunning ?? false)
            .relaySpot(task: task.id)
            .frame(width: target.width, height: target.height)
            .pressFace(.circle)
    }

    #if os(macOS)
    private var trigger: some View { ring.modifier(ListPress(slop: target.width, action: tap, firstClick: rowTap)) }
    #else
    private var trigger: some View { Button(action: tap) { ring }.buttonStyle(PressStyle(.button)) }
    #endif

    private func tap() { workspace.toggle(task) }
}

struct GoalCheck: View {
    let task: Card
    var subtasks: TaskProgress?

    var body: some View {
        TaskCheckButton(
            task: task, subtasks: subtasks, size: TaskMetrics.titleRing,
            target: CGSize(width: TaskMetrics.chipTarget, height: TaskMetrics.chipTarget))
    }
}
