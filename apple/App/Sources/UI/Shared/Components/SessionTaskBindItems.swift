import CueStore
import SwiftUI

struct SessionTaskBindItems: View {
    let session: SessionState
    let tasks: [LeafTask]
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Menu(LocalizedStringResource("并入已有任务", table: "Menu"), icon: .link) {
            ForEach(tasks) { item in
                Button(Dotted(item.parent?.title, item.task.title).visible) {
                    let (sessionID, task) = (session.sessionID, item.task.id)
                    workspace.perform { try await $0.bindSession(sessionID, to: task) }
                }
            }
        }
    }
}
