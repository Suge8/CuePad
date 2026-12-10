import CueStore
import SwiftUI

struct CueTrace: View {
    let touches: [CueActivity.Touch]
    @State private var unfolded = DebugHooks.args.layoutOpts.toolsOpen
    @Environment(Workspace.self) private var workspace

    static let rows = 3

    var body: some View {
        if touches.count > Self.rows {
            RisingFold(open: $unfolded, press: .row) {
                CueNoteRow { DisclosureChevron(open: unfolded) } title: {
                    if unfolded { Text("收起") } else { Text("还有 \(touches.count - Self.rows + 1) 处") }
                }
            } content: { unfolded in
                lines(unfolded ? touches : Array(touches.prefix(Self.rows - 1)))
            }
        } else {
            VStack(alignment: .leading, spacing: 0) { lines(touches) }
        }
    }

    private func lines(_ shown: [CueActivity.Touch]) -> some View {
        ForEach(shown.indices, id: \.self) { index in line(shown[index]) }
    }

    @ViewBuilder private func line(_ touch: CueActivity.Touch) -> some View {
        let row = CueNoteRow { Image(Self.icon(touch.kind)) } title: { Text(touch.name) } detail: { touch.verb.map(Text.init) }
        if let target = touch.target {
            Button { workspace.open(target) } label: { row }.buttonStyle(.row)
        } else {
            row
        }
    }

    static func icon(_ kind: ChatMessage.Tools.Kind) -> Icon {
        switch kind {
        case .read: .looked
        case .talk: .handOff
        case .add: .added
        case .start: .started
        case .stop: .endSession
        case .done: .complete
        case .leave: SessionShown(status: .awaitsReply).icon
        case .schedule: .schedule
        case .edit: .write
        case .command, .search, .other, .said, .ask: .tool
        }
    }
}

extension CueActivity.Touch {
    var target: CueWakeHeader.Target? {
        if let task { return .task(task) }
        return session.map { .session($0, sessionID: nil) }
    }
}

extension CueActivity.Touch {
    /// Cue 对这一处做了什么，排在名字底下那一行；只有名字的（跑的命令、搜的词）没有这一行。
    var verb: String? {
        switch kind {
        case .read: String(localized: "看了一眼")
        case .talk: String(localized: "发了一句")
        case .add: String(localized: "建成任务")
        case .start: String(localized: "启动了")
        case .stop: String(localized: "收掉了")
        case .done: String(localized: "标为做完")
        case .leave: String(localized: "留给你")
        case .schedule: String(localized: "新建定时")
        case .edit: String(localized: "改过")
        case .command, .search, .other, .said, .ask: nil
        }
    }
}
