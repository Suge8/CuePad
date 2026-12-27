#if os(iOS)
import CueStore
import SwiftUI

struct SessionListRow: View {
    let item: SessionListItem
    let showsPlace: Bool
    var end: Speech.Trip?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let session = item.state
        Button { workspace.openSession(session.id, sessionID: session.sessionID) } label: {
            SessionRow(session: session, project: showsPlace ? item.project : nil, talk: item.talk, end: end, rename: item.rename, task: item.task, undelivered: item.undelivered(at: services.speech), style: .page).equatable()
                .contentShape(.rect(cornerRadius: Radius.card))
        }
        .buttonStyle(PressStyle(.card))
        .accessibilityHint(session.state == .known(.ended) ? "查看最后一轮、回复" : "查看进展、回复")
    }
}

#endif
