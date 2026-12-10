import CueStore
import SwiftUI

struct SessionTaskBindItems: View {
    let session: SessionState
    let link: SessionTaskLink
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let using = link.tasks.filter { $0.task.piSessionID == session.sessionID }
        Menu(LocalizedStringResource("绑定到任务", table: "Menu"), icon: .link) {
            ForEach(using) { item in
                Toggle(Dotted(item.parent?.title, item.task.title).visible, isOn: .constant(true))
            }
            ForEach(link.bindable) { item in
                Button(Dotted(item.parent?.title, item.task.title).visible) {
                    let (sessionID, task) = (session.sessionID, item.task.id)
                    workspace.perform { try await $0.bindSession(sessionID, to: task) }
                }
            }
            if using.isEmpty, link.bindable.isEmpty {
                Button(LocalizedStringResource("本项目没有可绑定的任务", table: "Menu")) {}.disabled(true)
            }
        }
        if !using.isEmpty {
            Menu(LocalizedStringResource("解除绑定", table: "Menu"), icon: .unlink) {
                ForEach(using) { item in
                    Button(Dotted(item.parent?.title, item.task.title).visible) {
                        let task = item.task.id
                        workspace.perform { try await $0.unbindSession(from: task) }
                    }
                }
            }
        }
    }
}
