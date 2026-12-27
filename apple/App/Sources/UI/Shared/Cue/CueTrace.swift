import CueStore
import SwiftUI

/// Cue 回你的那一轮经手了哪几处：同动静一样一行一处、挂在轨上（`CueNoteRow`）。
struct CueTrace: View {
    let touches: [CueActivity.Touch]
    var stamp: Date?
    @State private var unfolded = DebugHooks.toolsOpen
    @Environment(Workspace.self) private var workspace

    static let rows = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let stamp { SkyStamp(date: stamp, rail: .below) }
            if touches.count > Self.rows {
                RisingFold(open: $unfolded, press: .row) {
                    CueNoteRow(rail: Rail(above: true)) { DisclosureChevron(open: unfolded) } title: {
                        Group {
                            if unfolded { Text("收起") } else { Text("还有 \(touches.count - Self.rows + 1) 处") }
                        }
                        .font(Typography.secondary)
                    }
                } content: { unfolded in
                    lines(unfolded ? touches : Array(touches.prefix(Self.rows - 1)), more: true)
                }
            } else {
                lines(touches, more: false)
            }
        }
    }

    /// `more`：这几行底下还接着展开、收起的那一行。
    private func lines(_ shown: [CueActivity.Touch], more: Bool) -> some View {
        ForEach(shown.indices, id: \.self) { index in
            line(shown[index], rail: Rail(above: stamp != nil || index > 0, below: more || index < shown.count - 1))
        }
    }

    @ViewBuilder private func line(_ touch: CueActivity.Touch, rail: Rail) -> some View {
        let row = CueNoteRow(rail: rail) { Image(Self.icon(touch.kind)) } title: { NoteName(text: touch.name) } detail: { touch.verb.map(Text.init) }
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
        case .leave: .replied
        case .schedule: .schedule
        case .edit: .write
        case .command, .search, .other, .said, .ask: .tool
        }
    }
}

extension CueActivity.Touch {
    var target: CueWakeHeader.Target? {
        if let session { return .session(session, sessionID: nil) }
        return task.map(CueWakeHeader.Target.task)
    }
}

extension CueActivity.Touch {
    /// Cue 对这一处做了什么，排在名字底下那一行；只有名字的（跑的命令、搜的词）没有这一行。
    var verb: String? {
        switch kind {
        case .read: String(localized: "已查看")
        case .talk: String(localized: "已发消息")
        case .add: String(localized: "已创建任务")
        case .start: String(localized: "已启动")
        case .stop: String(localized: "已停止")
        case .done: String(localized: "已标为完成")
        case .leave: String(localized: "等你")
        case .schedule: String(localized: "已新建定时")
        case .edit: String(localized: "已修改")
        case .command, .search, .other, .said, .ask: nil
        }
    }
}
