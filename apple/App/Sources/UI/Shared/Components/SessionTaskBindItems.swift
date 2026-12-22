import CueStore
import SwiftUI

struct SessionTaskBindItems: View {
    let session: SessionState
    let link: SessionTaskLink
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let using = link.tasks.filter { $0.task.piSessionID == session.sessionID }
        Menu(LocalizedStringResource("并入已有任务", table: "Menu"), icon: .link) {
            ForEach(using) { item in
                let name = TaskName(task: item.parent ?? item.task, step: item.task, session: session.title)
                MenuCheck(isOn: .constant(true)) { Text(verbatim: Dotted(name.title, name.step).visible) }
            }
            ForEach(link.bindable) { item in
                Button(Dotted(item.parent?.title, item.task.title).visible) {
                    let (sessionID, task) = (session.sessionID, item.task.id)
                    workspace.perform { try await $0.bindSession(sessionID, to: task) }
                }
            }
            if using.isEmpty, link.bindable.isEmpty {
                Button(LocalizedStringResource("本项目没有可并入的任务", table: "Menu")) {}.disabled(true)
            }
        }
    }
}
